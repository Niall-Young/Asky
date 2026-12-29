cask "asky" do
  version "0.4.9"
  sha256 "119e0e7b0481ab032ca16cbe3c49320e6df9a06b1347a449fac4dae02fa5a7f4"

  url "https://github.com/Niall-Young/Asky/releases/download/v#{version}/Asky-#{version}-macos-arm64.dmg"
  name "Asky"
  desc "Native launcher with local search, clipboard history, and an AI assistant"
  homepage "https://github.com/Niall-Young/Asky"

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Asky.app"
end
