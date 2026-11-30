# Homebrew cask for MaxTerm. The release workflow (.github/workflows/release.yml) rewrites
# `version`, `sha256` and the repository URLs on every tagged release.
cask "maxterm" do
  version "0.1.0"
  sha256 :no_check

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
