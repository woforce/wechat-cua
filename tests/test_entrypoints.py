import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class EntrypointTests(unittest.TestCase):
    def test_display_session_forwards_attachment_to_sibling_driver(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            session = shutil.copy2(ROOT / "display_session", home)
            driver = home / "window_driver"
            driver.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\n')
            driver.chmod(0o700)
            state = home / "Library/Application Support/wechat-cua/display-session.json"
            state.parent.mkdir(parents=True)
            state.write_text(json.dumps({"phase": "on", "name": "test-display",
                                         "displayID": "42", "window": {"id": 7}}))
            args = ["9", "聊天", "/tmp/test file.txt", "0.1", "0.2"]
            result = subprocess.run([sys.executable, session, "attach-file", "test-display", *args],
                                    env={**os.environ, "HOME": tmp}, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.splitlines(), ["attach-file", *args, "42", "7", "test-display"])

    @unittest.skipUnless(sys.platform == "darwin", "Requires macOS and Swift")
    def test_native_usage(self):
        for name, args, code, expected in [
            ("wechat_cua", ["--help"], 0, "window_driver --help"),
            ("window_driver", ["--help"], 0, "context-menu"),
            ("verify_menu_copy.swift", [], 1, "usage: verify_menu_copy.swift"),
        ]:
            with self.subTest(name=name):
                result = subprocess.run([ROOT / name, *args], capture_output=True, text=True)
                self.assertEqual(result.returncode, code, result.stderr)
                self.assertIn(expected, result.stdout + result.stderr)
