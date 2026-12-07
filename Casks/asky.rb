cask "asky" do
  version "0.3.20"
  sha256 "262aba774db49084de3c21cbb7a735ad20a15bbf9c3249b2ec4a6e62d6ab3c86"

  url "https://github.com/Niall-Young/Asky/releases/download/v#{version}/Asky-#{version}-macos-arm64.dmg"
  name "Asky"
  desc "Native launcher with local search, clipboard history, and an AI assistant"
  homepage "https://github.com/Niall-Young/Asky"

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Asky.app"
end
