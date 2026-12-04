# Homebrew cask for MaxTerm. The release workflow (.github/workflows/release.yml) rewrites
# `version`, `sha256` and the repository URLs on every tagged release.
cask "maxterm" do
  version "0.1.2"
  sha256 "59c211644bc78233be8b90afc0384ff346f7cb3dd29c3b8570c6c7ea4567990e"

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

  # The build is signed ad-hoc and not notarized, so Gatekeeper refuses a quarantined copy outright.
  postflight do
    system_command "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", "#{appdir}/MaxTerm.app"]
  end

  zap trash: "~/.maxterm"
end
