# Install with:
#   brew tap bobkitchen/voiceover https://github.com/bobkitchen/voiceover
#   brew install --cask voiceover
# scripts/release.sh updates version and sha256.
cask "voiceover" do
  version "0.1.0"
  sha256 "c720601c4c3d2fa05942720e4b4ec6a83336dd1166f129b9876a1aebf7c3deb4"

  url "https://github.com/bobkitchen/voiceover/releases/download/v#{version}/Voiceover-#{version}.dmg"
  name "Voiceover"
  desc "Record and clean voice messages and voiceovers"
  homepage "https://github.com/bobkitchen/voiceover"

  livecheck do
    url "https://github.com/bobkitchen/voiceover/releases/latest/download/appcast.xml"
    strategy :sparkle
  end

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: ">= :tahoe"

  app "Voiceover.app"

  zap trash: [
    "~/Library/Containers/com.bobkitchen.voiceover",
    "~/Library/Application Scripts/com.bobkitchen.voiceover",
  ]
end
