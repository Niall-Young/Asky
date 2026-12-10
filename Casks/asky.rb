cask "asky" do
  version "0.3.23"
  sha256 "0fb2a4b0f80630c4ca5ae38414c3816fa928fe14efb18e6b5c898e15508094b3"

  url "https://github.com/Niall-Young/Asky/releases/download/v#{version}/Asky-#{version}-macos-arm64.dmg"
  name "Asky"
  desc "Native launcher with local search, clipboard history, and an AI assistant"
  homepage "https://github.com/Niall-Young/Asky"

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Asky.app"
end
