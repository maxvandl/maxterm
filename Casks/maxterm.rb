# Homebrew cask for MaxTerm. The release workflow (.github/workflows/release.yml) rewrites
# `version`, `sha256` and the repository URLs on every tagged release.
cask "maxterm" do
  version "0.1.3"
  sha256 "5b04dcec14563740a70ec033a263e9c94e8b423ea4453ea53a955e2bfa9c5c44"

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
  postflight_steps do
    run "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", "{{appdir}}/MaxTerm.app"],
                          writable_paths: ["MaxTerm.app"], writable_base: :appdir
  end

  zap trash: "~/.maxterm"
end
