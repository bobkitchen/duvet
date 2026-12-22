# Install with:
#   brew tap bobkitchen/duvet https://github.com/bobkitchen/duvet
#   brew install --cask duvet
# scripts/release.sh updates version and sha256.
cask "duvet" do
  version "0.1.0"
  sha256 "c720601c4c3d2fa05942720e4b4ec6a83336dd1166f129b9876a1aebf7c3deb4"

  url "https://github.com/bobkitchen/duvet/releases/download/v#{version}/Duvet-#{version}.dmg"
  name "Duvet"
  desc "Record and clean voice messages and voiceovers"
  homepage "https://github.com/bobkitchen/duvet"

  livecheck do
    url "https://github.com/bobkitchen/duvet/releases/latest/download/appcast.xml"
    strategy :sparkle
  end

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: ">= :tahoe"

  app "Duvet.app"

  zap trash: [
    "~/Library/Containers/com.bobkitchen.duvet",
    "~/Library/Application Scripts/com.bobkitchen.duvet",
  ]
end
