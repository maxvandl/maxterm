# Homebrew cask for MaxTerm. The release workflow (.github/workflows/release.yml) rewrites
# `version`, `sha256` and the repository URLs on every tagged release.
cask "maxterm" do
  version "0.1.1"
  sha256 "49a32a2bdd1010fc91f19ecd689f7fe88c0b651cb0027923d403dc35a2eb4328"

  url "https://github.com/maxvandl/maxterm/releases/download/v#{version}/MaxTerm-universal.dmg"
  name "MaxTerm"
  desc "Terminal and SSH client with SCP and host monitor tabs"
  homepage "https://github.com/maxvandl/maxterm"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :ventura

  app "MaxTerm.app"

  zap trash: "~/.maxterm"
end
