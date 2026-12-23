# Homebrew formula. This repository is its own tap:
#   brew tap ezefranca/xcode-tests https://github.com/ezefranca/xcode-tests
#   brew trust ezefranca/xcode-tests   # Homebrew asks this once for a tap that is not its own
#   brew install xcode-tests
class XcodeTests < Formula
  desc "See and change which tests an Xcode project runs, and check its coverage"
  homepage "https://github.com/ezefranca/xcode-tests"
  url "https://github.com/ezefranca/xcode-tests.git", tag: "0.1.0"
  license "MIT"
  head "https://github.com/ezefranca/xcode-tests.git", branch: "main"

  depends_on xcode: ["15.3", :build]
  depends_on :macos

  def install
    system "swift", "build", "--disable-sandbox", "-c", "release"
    bin.install ".build/release/xcode-tests"
    # The agent skill; `xcode-tests skill` prints it.
    pkgshare.install "skills"
  end

  test do
    assert_equal version.to_s, shell_output("#{bin}/xcode-tests --version").strip
    assert_match "No schemes", shell_output("#{bin}/xcode-tests schemes #{testpath}")
  end
end
