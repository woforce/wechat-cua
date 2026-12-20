import json
import os
import subprocess
import unittest
from pathlib import Path
from unittest.mock import patch

import server


ROOT = Path(__file__).resolve().parents[1]


class ServerDispatchTests(unittest.TestCase):
    @patch("server.subprocess.run")
    def test_tool_commands(self, run):
        run.return_value = subprocess.CompletedProcess([], 0, stdout=b'{"ok":true}')
        revision = "a" * 64
        path = "/tmp/测试 报告.pdf"
        cases = [
            ("display_ui", {"after": revision}, "display_session", ["ui", revision]),
            ("context_menu", {"x": 0.2, "y": 0.5, "window_id": 7},
             "window_driver", ["context-menu", "7", "0.2", "0.5"]),
            ("verify_draft", {"window_id": 7, "title": "聊天", "expected": "a-b"},
             "verify_menu_copy.swift", ["--draft", "7", "聊天", "a-b"]),
            ("attach_file", {"window_id": 7, "title": "聊天", "path": path, "x": 0.2, "y": 0.5},
             "display_session", ["attach-file", "test-display", "7", "聊天", path, "0.2", "0.5"]),
            ("open_panel", {"path": path, "window_id": 9},
             "display_session", ["open-panel", "test-display", "9", path]),
            ("save_panel", {"path": path, "window_id": 9},
             "display_session", ["save-panel", "test-display", "9", path]),
        ]
        for name, args, script, argv in cases:
            with self.subTest(tool=name):
                run.reset_mock()
                session = {"display_target": (1, "2", "test-display")}
                result = server.tool_call({"name": name, "arguments": args}, session)
                run.assert_called_once()
                self.assertEqual(run.call_args.args[0], [str(ROOT / script), *argv])
                self.assertTrue(os.access(ROOT / script, os.X_OK), script)
                self.assertEqual(json.loads(result["content"][0]["text"]), {"ok": True})

    @patch("server.subprocess.run")
    def test_file_commands_require_display(self, run):
        panel = {"window_id": 7, "path": "/tmp/file"}
        for name, args in [
            ("attach_file", {**panel, "title": "聊天", "x": 0.2, "y": 0.5}),
            ("open_panel", panel),
            ("save_panel", panel),
        ]:
            with self.subTest(tool=name):
                result = server.tool_call({"name": name, "arguments": args}, {})
                self.assertTrue(result["isError"])
                self.assertIn("display_start", result["content"][0]["text"])
                run.assert_not_called()
