# Template for the formula in the Homebrew tap (github.com/Aakash-Kots/homebrew-tap).
# On release: update `url` to the new tag and `sha256` to `shasum -a 256` of that tarball.
class CaffeinateMeta < Formula
  desc "Keep your Mac awake while any coding agent is working"
  homepage "https://github.com/Aakash-Kots/caffeinate-meta"
  url "https://github.com/Aakash-Kots/caffeinate-meta/archive/refs/tags/v0.1.0.tar.gz"
  sha256 "REPLACE_WITH_TARBALL_SHA256"
  license "MIT"

  depends_on xcode: ["16.0", :build]
  depends_on :macos

  def install
    system "swift", "build", "--disable-sandbox", "-c", "release"
    bin.install ".build/release/caffeinate-meta", ".build/release/caffeinate-metad"
    pkgshare.install "Hooks"
  end

  service do
    run [opt_bin/"caffeinate-metad"]
    keep_alive true
    log_path var/"log/caffeinate-meta.log"
    error_log_path var/"log/caffeinate-meta.log"
  end

  def caveats
    <<~EOS
      Start the service:
        brew services start caffeinate-meta

      Optional Claude Code hooks for exact start/stop detection:
        #{opt_pkgshare}/Hooks/claude-code/settings.json
    EOS
  end

  test do
    assert_match "caffeinate-meta", shell_output("#{bin}/caffeinate-meta --help")
  end
end
