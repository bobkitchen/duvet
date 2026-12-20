#!/bin/zsh
# Builds, signs, notarises and packages a Voiceover release.
#
#   scripts/release.sh setup            once per Mac: Sparkle key (+ optional notary login)
#   scripts/release.sh build 0.2.0      signed app and DMG, not notarised (a check)
#   scripts/release.sh release 0.2.0    the above, notarised and stapled, plus the
#                                       appcast, the cask and a draft GitHub release
#
# Needs: Xcode, xcodegen, gh (signed in), a "Developer ID Application"
# certificate in the keychain, and DEVELOPMENT_TEAM in
# Config/Signing.local.xcconfig.
#
# Notarising uses the notarytool profile "voiceover" if there is one (that
# notarises the DMG as well as the app). Without it, the app is notarised
# through the Apple account Xcode is signed in to, and the DMG is signed but
# not notarised: Gatekeeper checks the stapled app inside it.
set -euo pipefail

ROOT=${0:A:h:h}
cd "$ROOT"
PROFILE=voiceover                # notarytool keychain profile
REPO=bobkitchen/voiceover
OUT="$ROOT/build/release"
DERIVED="$ROOT/build/DerivedData"

die() { print -u2 "release: $*"; exit 1 }

team() {
  local t
  t=$(sed -n 's/^ *DEVELOPMENT_TEAM *= *\([A-Z0-9]*\).*/\1/p' Config/Signing.local.xcconfig 2>/dev/null | tail -1)
  [[ -n $t ]] || die "set DEVELOPMENT_TEAM in Config/Signing.local.xcconfig"
  print $t
}

sparkle_bin() {
  local bin="$DERIVED/SourcePackages/artifacts/sparkle/Sparkle/bin"
  if [[ ! -x $bin/generate_keys ]]; then
    xcodegen -q
    xcodebuild -resolvePackageDependencies -project Voiceover.xcodeproj -scheme Voiceover -derivedDataPath "$DERIVED" >/dev/null
  fi
  [[ -x $bin/generate_keys ]] || die "Sparkle's tools weren't found in $bin"
  print $bin
}

public_key() {
  "$(sparkle_bin)/generate_keys" -p 2>/dev/null || true
}

setup() {
  local bin=$(sparkle_bin)
  if [[ -z $(public_key) ]]; then
    print "Creating Sparkle's update signing key (kept in your login keychain)…"
    "$bin/generate_keys"
  fi
  print "Sparkle public key: $(public_key)"
  if has_profile; then
    print "Notary profile '$PROFILE' is ready."
  else
    print "No notary profile: releases notarise through Xcode's signed-in account."
    print "To notarise the DMG too, run: xcrun notarytool store-credentials $PROFILE --team-id $(team)"
  fi
}

has_profile() { xcrun notarytool history --keychain-profile $PROFILE >/dev/null 2>&1 }

# Uploads the archive to Apple's notary service with Xcode's signed-in account,
# waits, then replaces the exported app with the notarised, stapled one.
notarise_with_xcode() {
  print "Notarising Voiceover.app through Xcode's account (a few minutes)…"
  cat > "$OUT/ExportUpload.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>$(team)</string>
  <key>signingStyle</key><string>automatic</string>
</dict></plist>
PLIST
  xcodebuild -exportArchive -archivePath "$OUT/Voiceover.xcarchive" -exportPath "$OUT/upload" \
    -exportOptionsPlist "$OUT/ExportUpload.plist" -allowProvisioningUpdates \
    > "$OUT/upload.log" 2>&1 || { tail -30 "$OUT/upload.log"; die "upload for notarisation failed (build/release/upload.log)"; }
  local i
  for i in {1..60}; do
    sleep 30
    if xcodebuild -exportNotarizedApp -archivePath "$OUT/Voiceover.xcarchive" -exportPath "$OUT/notarised" \
        > "$OUT/notarised.log" 2>&1; then
      rm -rf "$OUT/export/Voiceover.app"
      ditto "$OUT/notarised/Voiceover.app" "$OUT/export/Voiceover.app"
      xcrun stapler validate "$OUT/export/Voiceover.app" || die "the notarised app isn't stapled"
      return
    fi
    grep -qi "invalid\|rejected" "$OUT/notarised.log" && { tail -20 "$OUT/notarised.log"; die "notarisation was rejected"; }
  done
  tail -20 "$OUT/notarised.log"; die "notarisation didn't finish in 30 minutes"
}

build_app() {
  local version=$1 key=$2
  local number=$(git rev-list --count HEAD)
  rm -rf "$OUT" && mkdir -p "$OUT"
  xcodegen -q
  print "Archiving Voiceover $version ($number)…"
  xcodebuild archive -project Voiceover.xcodeproj -scheme Voiceover -configuration Release \
    -derivedDataPath "$DERIVED" -archivePath "$OUT/Voiceover.xcarchive" -allowProvisioningUpdates \
    MARKETING_VERSION=$version CURRENT_PROJECT_VERSION=$number SPARKLE_PUBLIC_KEY="$key" \
    > "$OUT/archive.log" 2>&1 || { tail -30 "$OUT/archive.log"; die "archive failed (build/release/archive.log)"; }
  cat > "$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>teamID</key><string>$(team)</string>
  <key>signingStyle</key><string>automatic</string>
</dict></plist>
PLIST
  xcodebuild -exportArchive -archivePath "$OUT/Voiceover.xcarchive" -exportPath "$OUT/export" \
    -exportOptionsPlist "$OUT/ExportOptions.plist" -allowProvisioningUpdates \
    > "$OUT/export.log" 2>&1 || { tail -30 "$OUT/export.log"; die "export failed (build/release/export.log)"; }
  codesign --verify --deep --strict "$OUT/export/Voiceover.app"
  local details=$(codesign -dvv "$OUT/export/Voiceover.app" 2>&1)
  [[ $details == *"Authority=Developer ID Application"* ]] || die "not signed with Developer ID"
  print "Signed: $OUT/export/Voiceover.app"
}

make_dmg() {
  local version=$1
  local stage="$OUT/dmg" dmg="$OUT/Voiceover-$version.dmg"
  rm -rf "$stage" && mkdir -p "$stage"
  ditto "$OUT/export/Voiceover.app" "$stage/Voiceover.app"
  ln -s /Applications "$stage/Applications"
  local identity=$(security find-identity -v -p codesigning | sed -n "s/.*\"\(Developer ID Application: .*($(team))\)\"/\1/p" | head -1)
  [[ -n $identity ]] || die "no Developer ID Application certificate for team $(team)"
  local try
  for try in 1 2 3; do
    rm -f "$dmg"
    hdiutil create -quiet -volname "Voiceover" -srcfolder "$stage" -fs HFS+ -format UDZO "$dmg"
    codesign --sign "$identity" --timestamp "$dmg"
    hdiutil verify -quiet "$dmg" 2>/dev/null && break
    print -u2 "release: the DMG didn't verify; making it again"
    [[ $try == 3 ]] && die "couldn't make a valid DMG"
  done
  print "DMG: $dmg"
}

notarise() {
  print "Notarising $1:t (a few minutes)…"
  xcrun notarytool submit "$1" --keychain-profile $PROFILE --wait | tee "$OUT/notary-$1:t.log"
  grep "status: Accepted" "$OUT/notary-$1:t.log" >/dev/null || die "notarisation of $1:t wasn't accepted; see: xcrun notarytool log <id> --keychain-profile $PROFILE"
  xcrun stapler staple "$1"
}

cmd=${1:-}
case $cmd in
  setup) setup ;;
  build|release)
    version=${2:-}
    [[ $version =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || die "give a version, e.g. $cmd 0.2.0"
    if [[ $cmd == release ]]; then
      [[ -z $(git status --porcelain --untracked-files=no) ]] || die "commit your changes first"
      key=$(public_key); [[ -n $key ]] || die "run: scripts/release.sh setup"
    else
      key=""   # a check build: updates stay off
    fi
    build_app $version "$key"
    if [[ $cmd == release ]]; then
      if has_profile; then
        ditto -c -k --keepParent "$OUT/export/Voiceover.app" "$OUT/Voiceover-app.zip"
        notarise "$OUT/Voiceover-app.zip"
        xcrun stapler staple "$OUT/export/Voiceover.app"
      else
        notarise_with_xcode
      fi
      spctl -a -t exec -vv "$OUT/export/Voiceover.app"
    fi
    make_dmg $version
    dmg="$OUT/Voiceover-$version.dmg"
    if [[ $cmd == build ]]; then
      print "\nCheck build done (not notarised, updates off)."
      exit 0
    fi
    if has_profile; then
      notarise "$dmg"
      spctl -a -t open --context context:primary-signature -v "$dmg"
    fi

    # Appcast: the existing one plus this version, signed with the Sparkle key.
    feed="$OUT/feed" && mkdir -p "$feed"
    gh release download --repo $REPO --pattern appcast.xml --dir "$feed" 2>/dev/null || true
    cp "$dmg" "$feed/"
    "$(sparkle_bin)/generate_appcast" --download-url-prefix "https://github.com/$REPO/releases/download/v$version/" \
      --link "https://github.com/$REPO" "$feed"

    # Homebrew cask
    sha=$(shasum -a 256 "$dmg" | cut -d' ' -f1)
    sed -i '' -e "s/^  version \".*\"/  version \"$version\"/" -e "s/^  sha256 \".*\"/  sha256 \"$sha\"/" Casks/voiceover.rb

    git push -q origin HEAD 2>/dev/null || true
    gh release create "v$version" --repo $REPO --target "$(git rev-parse HEAD)" --draft --title "Voiceover $version" \
      --notes "Download Voiceover-$version.dmg, open it and drag Voiceover to Applications. Needs macOS 26 on Apple silicon." \
      "$dmg" "$feed/appcast.xml"
    print "\nDraft release v$version created. Check it on GitHub, then publish it."
    print "Then commit Casks/voiceover.rb (version $version, sha256 $sha) and push."
    ;;
  *) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
