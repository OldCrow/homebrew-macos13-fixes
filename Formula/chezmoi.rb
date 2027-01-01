# Patched for macOS 13 (Ventura) SDK compatibility.
#
# chezmoi 2.75.1 depends on github.com/kbinani/screenshot, whose darwin.go
# selects ScreenCaptureKit when
#   __ENVIRONMENT_MAC_OS_X_VERSION_MIN_REQUIRED__ > MAC_OS_VERSION_14_4
# The macOS 13 SDK does not define MAC_OS_VERSION_14_4, so the preprocessor
# reads it as 0, the test is always true, and the build stops at
# "use of undeclared identifier 'SCScreenshotManager'" (macOS 14 API).
#
# Fix: build with gopass's `noscreenshot` tag. chezmoi links the module only
# through gopass's pkg/otp, which uses it to read OTP QR codes off the screen;
# chezmoi never calls that. gopass added the tag in gopasspw/gopass#3442, and
# the gopass version chezmoi pins (1.18.3) has it. No source patch.
#
# Remove this formula once chezmoi builds with the tag or drops the module, or
# kbinani/screenshot compares against a literal (proposed in its PR 38, closed
# unmerged 2026-09-22) and chezmoi picks that version up.
class Chezmoi < Formula
  desc "Manage your dotfiles across multiple diverse machines, securely"
  homepage "https://chezmoi.io/"
  url "https://github.com/twpayne/chezmoi/releases/download/v2.75.1/chezmoi-2.75.1.tar.gz"
  sha256 "9a7143f0ee47c2d2b5456e0d27de4a8d2d58a66dae6f06732667c3873b5cfb6a"
  license "MIT"
  head "https://github.com/twpayne/chezmoi.git", branch: "master"

  # Upstream uses GitHub releases to indicate that a version is released,
  # so the `GithubLatest` strategy is necessary.
  livecheck do
    url :stable
    strategy :github_latest
  end

  depends_on "go" => :build

  deny_network_access!

  def fetch
    system "go", "mod", "download"
  end

  def install
    # noscreenshot: leave out kbinani/screenshot, which needs the macOS 14 SDK.
    system "go", "build", *std_go_args(ldflags: :goreleaser, tags: "noscreenshot")

    bash_completion.install "completions/chezmoi-completion.bash" => "chezmoi"
    fish_completion.install "completions/chezmoi.fish"
    zsh_completion.install "completions/chezmoi.zsh" => "_chezmoi"
  end

  test do
    # test version to ensure that version number is embedded in binary
    output = shell_output("#{bin}/chezmoi --version")
    assert_match "version v#{version}", output
    assert_match "built by #{tap.user}", output

    system bin/"chezmoi", "init"
    assert_path_exists testpath/".local/share/chezmoi"
  end
end
