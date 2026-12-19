import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


def executable(path, body):
    path.write_text("#!/bin/sh\nset -eu\n" + body)
    path.chmod(0o700)


@unittest.skipUnless(Path("/bin/zsh").exists(), "Voice scripts require zsh")
class VoiceTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="voice test ")
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.voice = self.home / "voice"
        self.voice.mkdir()
        for name in ("install", "wechat_cli", "deepseek_asr", "SilkDecoder.c"):
            shutil.copy(Path(__file__).resolve().parents[1] / "voice" / name, self.voice)
        self.bin = self.home / ".local/bin"
        self.bin.mkdir(parents=True)
        self.env = {"HOME": str(self.home), "PATH": f"{self.bin}:/usr/bin:/bin"}

    def test_check_rejects_invalid_key(self):
        (self.home / ".env").write_text("DEEPSEEK_API_KEY=invalid\n")
        result = subprocess.run([self.voice / "deepseek_asr", "--check"], cwd=self.bin,
                                env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 1)
        self.assertIn("DEEPSEEK_API_KEY", result.stderr)

    def test_install_and_forward(self):
        (self.home / ".env").write_text("DEEPSEEK_API_KEY=sk-test\n")
        # Simulate SDK checkout and compilation without network or build tools.
        executable(self.bin / "git", "exit 0")
        executable(self.bin / "make", 'mkdir -p "$3/interface"\ntouch "$3/interface/SKP_Silk_SDK_API.h"')
        executable(self.bin / "xcrun", 'for out do :; done\ntouch "$out"')
        executable(self.bin / "reader", """
test -f "$WECHAT_CLI_SILK_DECODER"
/bin/sh -c "$WECHAT_CLI_VOICE_TRANSCRIBE_CMD --check"
printf '%s\\n' "$@"
""")
        entry = self.bin / "wechat-cli"
        entry.symlink_to(self.bin / "reader")
        subprocess.run([self.voice / "install"], env=self.env, cwd=self.bin, check=True,
                       stdout=subprocess.DEVNULL)
        output = subprocess.check_output([entry, "history", "Team Chat"], cwd=self.bin,
                                         env=self.env, text=True)
        self.assertEqual(output.splitlines(), ["history", "Team Chat"])
