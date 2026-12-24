cask "asky" do
  version "0.4.5"
  sha256 "d0877bbd347bfb42b866f0d219db1f9c8b675caae0ffe6b52f09ae71898f55cf"

  url "https://github.com/Niall-Young/Asky/releases/download/v#{version}/Asky-#{version}-macos-arm64.dmg"
  name "Asky"
  desc "Native launcher with local search, clipboard history, and an AI assistant"
  homepage "https://github.com/Niall-Young/Asky"

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Asky.app"
end
