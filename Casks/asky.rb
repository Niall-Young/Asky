cask "asky" do
  version "0.4.2"
  sha256 "20eadcb4e6e702c98bc7a2d1a4fc5e182086adea5133bb070f512c2f47b8ed0e"

  url "https://github.com/Niall-Young/Asky/releases/download/v#{version}/Asky-#{version}-macos-arm64.dmg"
  name "Asky"
  desc "Native launcher with local search, clipboard history, and an AI assistant"
  homepage "https://github.com/Niall-Young/Asky"

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Asky.app"
end
