class Deskqa < Formula
  desc "Click, type and check in real macOS apps, from a script or a coding agent"
  homepage "https://github.com/tdi/deskqa"
  url "https://github.com/tdi/deskqa.git", tag: "v0.2.1"
  license "MIT"
  head "https://github.com/tdi/deskqa.git", branch: "main"

  depends_on macos: :sequoia

  def install
    system "swift", "build", "--disable-sandbox", "-c", "release", "--product", "deskqa"
    bin.install ".build/release/deskqa", "deskqa-model"
    pkgshare.install "skills", "scenarios"
  end

  def caveats
    <<~EOS
      Run `deskqa --doctor` to see which permissions are missing.
      The skill for coding agents, for example for Claude Code:
        ln -s #{opt_pkgshare}/skills/deskqa ~/.claude/skills/deskqa
    EOS
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/deskqa --version")
    assert_match "self-check ok", shell_output("#{bin}/deskqa --self-check")
  end
end
