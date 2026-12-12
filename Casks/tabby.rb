cask "tabby" do
  # Scripts/release.sh rewrites the version and checksum on every release.
  version "1.0.6"
  sha256 "0fde407ee595e7e461b80abde835534f35bdbc8d6b113e6d959feb125fb3d433"

  url "https://github.com/aimen08/tabby/releases/download/v#{version}/Tabby.dmg"
  name "Tabby"
  desc "Minimal Option-Tab app switcher with window previews"
  homepage "https://aimen08.github.io/tabby/"

  livecheck do
    url :url
    strategy :github_latest
  end

  auto_updates true
  depends_on macos: ">= :sonoma"

  app "Tabby.app"

  caveats <<~EOS
    Upgrading from 1.0.4 or earlier: Tabby is signed with a new certificate, so
    allow Accessibility and Screen Recording again in System Settings.
  EOS

  zap trash: [
    "~/Library/Caches/com.aimen.tabby",
    "~/Library/HTTPStorages/com.aimen.tabby",
    "~/Library/Preferences/com.aimen.tabby.plist",
  ]
end
