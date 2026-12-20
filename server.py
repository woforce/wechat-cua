#!/usr/bin/env python3
"""Local stdio MCP server for the sibling macOS WeChat window driver."""

import base64
import json
import re
import subprocess
import sys
from pathlib import Path


DRIVER = Path(__file__).resolve().with_name("window_driver")
DISPLAY_SESSION = DRIVER.with_name("display_session")
DISPLAY_COMMANDS = {
    "display_frame": ["frame"],
    "display_ui": ["ui"],
    "display_status": ["status"],
    "display_stop": ["stop"],
    "attach_file": ["attach-file"],
    "open_panel": ["open-panel"],
    "save_panel": ["save-panel"],
}
FILE_TOOLS = {"attach_file", "open_panel", "save_panel"}
READ_ONLY = {"windows", "observe", "ocr", "watch", "display_frame", "display_status", "display_ui"}
VERSIONS = ("2025-11-25", "2025-06-18")
INSTRUCTIONS = (
    "For a direct chat, call display_start first. Call display_ui to read the main window. "
    "Use the top-left WeChat search field (搜索) to find the recipient. Use this server for text and keys. "
    "Use open_contacts only to select members for a group chat. Use save_panel for an open 另存为 panel. Call display_stop after the task."
)
WINDOW = {"type": "integer", "minimum": 1, "maximum": 4294967295,
          "description": "WeChat window ID from display_ui, windows, or context_menu."}
COORD = {"type": "number", "minimum": 0, "maximum": 1}
TEXT = {"type": "string", "minLength": 1}
# Argument order here also defines the native driver's argv order.
TOOLS = {
    "display_start": ("Call this tool first for a direct chat. Start the dedicated low-resolution display. "
                      "Move the WeChat main window to that display. Repeat calls reuse the active display.", {}),
    "display_frame": ("Return a PNG of the whole dedicated display. "
                      "The result also includes the main window's bounds and mainWindowCaptureStatus.", {}),
    "display_ui": ("Read WeChat text and controls after display_start. Find the main window by mainWindowID. "
                   "AVFoundation reports display video. ScreenCaptureKit.window reports a window capture. "
                   "The accessibility backend reports text and controls from macOS accessibility. "
                   "Box coordinates range from 0 to 1 from each window's top-left corner. "
                   "Use scrollRegions to find the visible areas and arguments for a page scroll. "
                   "Pass the last revision to wait for a change.",
                   {"after": {"type": "string", "pattern": "^[0-9a-f]{64}$",
                              "description": "Optional revision returned by an earlier display_ui call."}}),
    "display_status": ("Check whether the dedicated virtual display is on or needs cleanup.", {}),
    "display_stop": ("Return the WeChat windows moved by this session to their saved positions. "
                     "Remove the dedicated display.", {}),
    "windows": ("List windows belonging to the current WeChat process.", {}),
    "observe": ("Capture the specified WeChat window. Returns a PNG when available.",
                {"window_id": WINDOW}),
    "ocr": ("Read Chinese and English text from the specified window with on-device Vision. "
            "Each line has text, confidence, and a normalized top-left bounding box.",
            {"window_id": WINDOW}),
    "watch": ("Compare captures of the specified window for up to 15 seconds. Return the first changed "
              "frame as a PNG, or changed=false when the sampled images match the initial frame.",
              {"window_id": WINDOW, "seconds": {"type": "integer", "minimum": 1, "maximum": 15}}),
    "open_contacts": ("Open the WeChat group chat selector (微信发起群聊). Use this tool only for group chats. "
                      "For direct chats, use the search field in the top-left corner of the main window.", {}),
    "click": ("Click a point in the specified WeChat window. Use the most recent observation. "
              "Coordinates are fractions of the window, measured from its top-left corner. "
              "Use context_menu on the main window's chat row. Click 独立窗口显示 in the returned menu "
              "to open the chat on the dedicated display. Check detachedWindow for the chat ID and placement.",
              {"window_id": WINDOW, "x": COORD, "y": COORD}),
    "context_menu": ("Open a WeChat window’s context menu at normalized top-left coordinates x and y. "
                     "Returns the verified popup’s window_id and recognized item labels with their centers "
                     "in that popup’s own normalized coordinate system. Does not choose an item.",
                     {"window_id": WINDOW, "x": COORD, "y": COORD}),
    "scroll": ("Scroll the specified WeChat window at coordinates x and y. "
               "Coordinates range from 0 to 1 from the window's top-left corner. "
               "Use pageUp or pageDown from display_ui for a page scroll. "
               "Specify delta in pixels. A negative delta scrolls toward the top. A positive delta scrolls toward the bottom.",
               {"window_id": WINDOW, "x": COORD, "y": COORD,
                "delta": {"type": "integer", "minimum": -1200, "maximum": 1200, "not": {"const": 0}}}),
    "type_text": ("Type one line of text in the focused field of the specified WeChat window.",
                  {"window_id": WINDOW, "text": TEXT}),
    "key": ("Send a named key to the specified WeChat window. "
            "Use cmd+f on the dedicated display to activate WeChat and select the top-left search field.",
            {"window_id": WINDOW, "key": TEXT}),
    "focus_composer": ("Inspect an editor candidate in a separately titled chat using its WeChat menu. "
                       "If the menu identifies the editor, dismiss it and click that same point. "
                       "Pass normalized chat coordinates. Verify the draft after typing.",
                       {"window_id": WINDOW, "title": TEXT, "x": COORD, "y": COORD}),
    "attach_file": ("Select one local file for a named separate chat on the dedicated display. "
                    "Pass the coordinates of the chat's folder icon and the file's absolute path. "
                    "When pickerClosed is true, call display_ui to check the composer before clicking Send.",
                    {"window_id": WINDOW, "title": TEXT, "path": TEXT, "x": COORD, "y": COORD}),
    "open_panel": ("Choose one local file in an already open WeChat Open panel or sheet on the dedicated display. "
                   "Use the picker's own window_id from windows and an absolute file path. Check pickerClosed and the preview.",
                   {"window_id": WINDOW, "path": TEXT}),
    "save_panel": ("Complete a WeChat Save panel or sheet (另存为) on the dedicated display. "
                   "Pass the Save panel's window_id and the absolute destination path. "
                   "The destination file must not already exist. Check fileCreated and effectVerified.",
                   {"window_id": WINDOW, "path": TEXT}),
    "verify_draft": ("Compare the editor's already selected text with the expected draft in a named chat. "
                     "Temporarily uses the system clipboard only if it starts empty.",
                     {"window_id": WINDOW, "title": TEXT, "expected": TEXT}),
    "verify_outgoing": ("Verify an outgoing bubble against expected text using its open Copy/Recall menu. "
                        "Temporarily uses the system clipboard only if it starts empty.",
                        {"window_id": WINDOW, "menu_id": WINDOW, "expected": TEXT}),
    "read_message": ("Use the current message's 放大阅读 menu action to open WeChat's message reader. "
                     "First use context_menu on the intended bubble. Returns the reader_window_id and "
                     "locally recognized lines, leaving the reader available for observe or key cmd+w.",
                     {"window_id": WINDOW, "menu_id": WINDOW}),
}


class ProtocolError(Exception):
    def __init__(self, code, message):
        self.code = code
        super().__init__(message)


def list_tools():
    return [
        {"name": name, "description": description,
         "inputSchema": {"type": "object", "properties": fields, "required": [] if name == "display_ui" else list(fields),
                         "additionalProperties": False},
         "annotations": {"readOnlyHint": name in READ_ONLY}}
        for name, (description, fields) in TOOLS.items()
    ]


def text_block(value):
    return {"type": "text", "text": value if isinstance(value, str)
            else json.dumps(value, ensure_ascii=False)}


def hold_display():
    # This process has its own session. Its stdin closes even if the MCP server is killed
    # during startup, so it can finish the switch and then return the original window.
    run = subprocess.run([str(DISPLAY_SESSION), "start", "--extend-desktop"],
                         stdin=subprocess.DEVNULL, capture_output=True, text=True)
    if run.returncode:
        state = {"error": run.stderr.strip() or "Could not start the display."}
    else:
        state = json.loads(run.stdout)
    try:
        print(json.dumps(state), flush=True)
        if state.get("created"):
            sys.stdin.buffer.read(1)
    except BrokenPipeError:
        pass
    finally:
        if state.get("created"):
            subprocess.run([str(DISPLAY_SESSION), "stop", "--if-name", state["name"]],
                           stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, check=True)


def release_display(session):
    lease = session.pop("display_lease", None)
    foreground = session.pop("display_foreground", None)
    session.pop("display_target", None)
    try:
        if lease:
            lease.stdin.close()
            lease.wait()
    finally:
        if foreground:
            subprocess.run(["/usr/bin/swift", str(DRIVER.with_name("DisplayPlacement.swift")),
                            "restore-focus", str(foreground)],
                           stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def start_display(session):
    lease = subprocess.Popen([sys.executable, "-u", __file__, "--hold-display"], stdin=subprocess.PIPE,
                             stdout=subprocess.PIPE, start_new_session=True)
    try:
        state = json.loads(lease.stdout.readline())
        if state.get("error"):
            raise ValueError(state["error"])
        if state["created"]:
            release_display(session)
            session["display_lease"] = lease
        return state
    finally:
        lease.stdout.close()
        if session.get("display_lease") is not lease:
            lease.stdin.close()
            lease.wait()


def tool_call(params, session):
    name = params.get("name")
    if not isinstance(name, str) or name not in TOOLS:
        raise ProtocolError(-32602, "Unknown WeChat tool")
    fields = TOOLS[name][1]
    args = params.get("arguments", {})
    try:
        if not isinstance(args, dict) or not args.keys() <= fields.keys() or (name != "display_ui" and args.keys() != fields.keys()):
            raise ValueError(f"Expected arguments: {', '.join(fields) or '(none)'}")
        for key, value in args.items():
            spec = fields[key]
            if spec["type"] == "string":
                if not isinstance(value, str) or not value or "\0" in value:
                    raise ValueError(f"{key} must be a nonempty string without NUL")
                if "pattern" in spec and not re.fullmatch(spec["pattern"], value):
                    raise ValueError(f"{key} must be a revision returned by display_ui")
            else:
                types = (int,) if spec["type"] == "integer" else (int, float)
                if type(value) not in types or not spec["minimum"] <= value <= spec["maximum"]:
                    raise ValueError(f"{key} must be a {spec['type']} in [{spec['minimum']}, {spec['maximum']}]")
        if name == "scroll" and args["delta"] == 0:
            raise ValueError("scroll delta must be nonzero")
        if name in ("read_message", "verify_outgoing") and session.get("menu") != (args["window_id"], args["menu_id"]):
            raise ValueError("Use context_menu on the intended message in this chat before reading its text.")
        detach_menu = session.get("detach_menu")
        detaching = False
        if name == "click" and detach_menu and args["window_id"] == detach_menu[0]:
            box = detach_menu[1]
            detaching = (box["x"] <= args["x"] <= box["x"] + box["width"]
                         and box["y"] <= args["y"] <= box["y"] + box["height"])
        if name not in READ_ONLY:
            session.pop("menu", None)
            session.pop("detach_menu", None)
        if name == "display_start":
            state = start_display(session)
            session.setdefault("display_foreground", state.pop("foregroundBefore", None))
            session["display_target"] = (state["windowID"], state["displayID"], state["name"])
            return {"content": [text_block(state)]}
        command = {"type_text": "text", "open_contacts": "open-contacts", "context_menu": "context-menu",
                   "focus_composer": "focus-composer",
                   "read_message": "read-message"}.get(name, name)
        display_target = session.get("display_target")
        if name == "key" and args["key"].lower() == "cmd+f" and display_target and args["window_id"] == display_target[0]:
            command = "focus-search"
        prefix = [str(DRIVER), command]
        if name in DISPLAY_COMMANDS:
            prefix = [str(DISPLAY_SESSION), *DISPLAY_COMMANDS[name]]
            if name in FILE_TOOLS:
                if not display_target:
                    raise ValueError(f"Call display_start before {name}.")
                prefix.append(display_target[2])
        elif name in ("verify_draft", "verify_outgoing"):
            prefix = [str(DRIVER.with_name("verify_menu_copy.swift"))]
            if name == "verify_draft":
                prefix.append("--draft")
        # Allow the native watch interval plus process startup and JSON serialization.
        timeout = args["seconds"] + 2 if name == "watch" else 40
        # Let the display manager own the timeout of operations that hold its lock.
        if name == "display_stop" or name in FILE_TOOLS:
            timeout = None
        if name == "display_ui":
            timeout = 60
        command_args = [*prefix, *(str(args[k]) for k in fields if k in args)]
        if command == "focus-search":
            command_args.append(display_target[1])
        if detaching:
            command_args = [str(DISPLAY_SESSION), "detach-chat", display_target[2], str(args["window_id"])]
        run = subprocess.run(command_args, stdin=subprocess.DEVNULL, capture_output=True, timeout=timeout)
        if run.returncode:
            error = run.stderr.decode("utf-8", errors="replace").strip()
            if not error and run.stdout:
                try:
                    reply = json.loads(run.stdout)
                    if isinstance(reply, dict):
                        error = str(reply.get("error") or reply.get("message") or "")
                except ValueError:
                    pass
            raise ValueError(error or f"window_driver exited with status {run.returncode}")
        reply = json.loads(run.stdout)
        if isinstance(reply, dict) and (reply.get("ok") is False or reply.get("error")):
            raise ValueError(str(reply.get("error") or reply.get("message") or "Window operation failed"))
        if name == "display_stop":
            release_display(session)
        if name == "context_menu" and reply.get("effectVerified") and "window_id" in reply:
            session["menu"] = (args["window_id"], reply["window_id"])
            if display_target and args["window_id"] == display_target[0]:
                boxes = [item["box"] for item in reply["items"] if item["text"] == "独立窗口显示"]
                if len(boxes) == 1:
                    session["detach_menu"] = (reply["window_id"], boxes[0])
        if name == "watch" and (not isinstance(reply, dict) or type(reply.get("changed")) is not bool):
            raise ValueError("window_driver returned no watch result")
        if name in ("observe", "display_frame") or (name == "watch" and reply["changed"]):
            if not isinstance(reply, dict) or not isinstance(reply.get("png"), str):
                raise ValueError("window_driver returned no PNG")
            png = reply.pop("png")
            if not base64.b64decode(png, validate=True).startswith(b"\x89PNG\r\n\x1a\n"):
                raise ValueError("window_driver returned an invalid PNG")
            content = [text_block(reply)] if reply else []
            content.append({"type": "image", "mimeType": "image/png", "data": png})
        else:
            content = [text_block(reply)]
        return {"content": content}
    except subprocess.TimeoutExpired:
        message = "window_driver timed out."
        if name not in READ_ONLY:
            message += " Observe the window before retrying an input action."
    except (OSError, ValueError) as exc:
        message = str(exc)
    return {"isError": True, "content": [text_block(message)]}


def serve(session):
    initialized = False
    for frame in sys.stdin.buffer:
        request_id = None
        try:
            try:
                req = json.loads(frame)
            except (ValueError, RecursionError):
                raise ProtocolError(-32700, "Invalid JSON")
            if not isinstance(req, dict) or req.get("jsonrpc") != "2.0" or not isinstance(req.get("method"), str):
                raise ProtocolError(-32600, "Invalid JSON-RPC request")
            if "id" not in req:
                continue  # Notifications, including notifications/initialized, have no response.
            if type(req["id"]) not in (int, str):
                raise ProtocolError(-32600, "Invalid request ID")
            request_id = req["id"]
            params = req.get("params", {})
            if not isinstance(params, dict):
                raise ProtocolError(-32602, "params must be an object")
            method = req["method"]
            if method == "initialize":
                requested = params.get("protocolVersion")
                if not isinstance(requested, str):
                    raise ProtocolError(-32602, "protocolVersion is required")
                initialized = True
                session.pop("menu", None)
                session.pop("detach_menu", None)
                result = {"protocolVersion": requested if requested in VERSIONS else VERSIONS[0],
                          "serverInfo": {"name": "wechat-cua", "version": "1.2.0"},
                          "capabilities": {"tools": {}},
                          "instructions": INSTRUCTIONS}
            elif method == "ping":
                result = {}
            elif not initialized:
                raise ProtocolError(-32002, "Initialize the MCP connection first")
            elif method == "tools/list":
                result = {"tools": list_tools()}
            elif method == "tools/call":
                result = tool_call(params, session)
            else:
                raise ProtocolError(-32601, "Method not found")
            response = {"result": result}
        except ProtocolError as exc:
            response = {"error": {"code": exc.code, "message": str(exc)}}
        response.update(jsonrpc="2.0", id=request_id)
        print(json.dumps(response, separators=(",", ":")), flush=True)


if __name__ == "__main__":
    if sys.argv[1:] == ["--hold-display"]:
        hold_display()
    else:
        session = {}
        try:
            serve(session)
        finally:
            release_display(session)
