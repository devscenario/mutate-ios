# Homebrew formula, kept in this repository (a tap of its own):
#   brew tap devscenario/mutate-ios https://github.com/devscenario/mutate-ios
#   brew trust devscenario/mutate-ios  # Homebrew loads a new tap's formulae once it is trusted
#   brew install mutate-ios            # the latest release
#   brew install --HEAD mutate-ios     # main, built from source
# The release workflow fills in url, sha256 and version for each tag.
class MutateIos < Formula
  desc "Fast mutation testing for Swift packages and iOS apps"
  homepage "https://github.com/devscenario/mutate-ios"
  license "Apache-2.0"
  url "https://github.com/devscenario/mutate-ios/releases/download/v0.1.0/mutate-ios-v0.1.0-macos.tar.gz"
  sha256 "5b63acb9a145bda771bc2236129bdc62b0026f17b75d8c14819930c0edde4cb3"
  version "0.1.0"
  head "https://github.com/devscenario/mutate-ios.git", branch: "main"

  depends_on :macos
  depends_on xcode: ["16.0", :build] if build.head?

  def install
    if build.head?
      system "swift", "build", "--disable-sandbox", "-c", "release", "--product", "mutate-ios"
      bin.install ".build/release/mutate-ios"
    else
      bin.install "mutate-ios"
    end
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/mutate-ios --version") unless build.head?
    assert_match "Usage", shell_output("#{bin}/mutate-ios --help")
  end
end
