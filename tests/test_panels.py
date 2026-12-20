import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


@unittest.skipUnless(sys.platform == "darwin", "Requires macOS and Swift")
class PanelTests(unittest.TestCase):
    def test_native_file_panels(self):
        with tempfile.TemporaryDirectory(prefix="panel tests ") as tmp:
            binary = Path(tmp) / "PanelChecks"
            subprocess.run(["xcrun", "swiftc", "WindowAX.swift", "FilePanels.swift",
                            "tests/PanelChecks.swift", "-o", binary], cwd=ROOT, check=True)
            args = [binary, tmp]
            display = os.environ.get("WECHAT_CUA_PANEL_TEST_DISPLAY")
            if display:
                self.assertTrue(display.isdecimal())
                args.append(display)
            subprocess.run(args, check=True, timeout=90)
