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
    def test_display_session_forwards_file_commands_to_sibling_driver(self):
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
            path = "/tmp/测试 文件.txt"
            for command, args in [
                ("attach-file", ["9", "聊天", path, "0.1", "0.2"]),
                ("open-panel", ["9", path]),
                ("save-panel", ["9", path]),
            ]:
                with self.subTest(command=command):
                    result = subprocess.run([sys.executable, session, command, "test-display", *args],
                                            env={**os.environ, "HOME": tmp}, capture_output=True, text=True)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(result.stdout.splitlines(), [command, *args, "42", "7", "test-display"])

    def test_panels_reject_missing_or_stale_session_before_launching_driver(self):
        for command in ("open-panel", "save-panel"):
            for name, phase in [(None, None), ("different-display", "on"), ("test-display", "off")]:
                with self.subTest(command=command, name=name, phase=phase), tempfile.TemporaryDirectory() as tmp:
                    home = Path(tmp)
                    session = shutil.copy2(ROOT / "display_session", home)
                    driver = home / "window_driver"
                    driver.write_text('#!/bin/sh\n: > "$HOME/driver-called"\n')
                    driver.chmod(0o700)
                    if name is not None:
                        state = home / "Library/Application Support/wechat-cua/display-session.json"
                        state.parent.mkdir(parents=True)
                        state.write_text(json.dumps({"name": name, "phase": phase,
                                                     "displayID": "42", "window": {"id": 7}}))
                    args = [sys.executable, session, command, "test-display", "9", "/tmp/测试 文件.txt"]
                    result = subprocess.run(args, env={**os.environ, "HOME": tmp}, capture_output=True, text=True)
                    self.assertFalse((home / "driver-called").exists())
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("display_start", result.stderr)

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
