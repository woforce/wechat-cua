# Screen-readable windows on this Mac

Some apps decide at runtime whether their windows are shareable. When that flag is off, the window can remain visible on screen, but screenshots and ScreenCaptureKit captures show it as transparent or omit it. This is a small local compatibility layer that restores normal sharing for the main WeChat window on this Mac.

Use this only on your own machine, with the account you are allowed to operate.

## What it does

1. Builds a tiny companion library in the app bundle.
2. Adds one `LC_LOAD_DYLIB` entry to `Contents/Resources/wechat.dylib`.
3. Waits for `NSApplicationDidFinishLaunchingNotification`.
4. When a window asks for `NSWindowSharingNone`, it changes it back to `NSWindowSharingReadWrite`.
5. This makes the main window appear again in screenshots, ScreenCaptureKit captures, OCR, and existing CUA tooling.

## Session compatibility adjustment

WeChat 4.2.0.54 includes a periodic client-check routine that can interfere
with automation workflows. When this routine is triggered, WeChat may
disconnect the current session, requiring a new sign-in on the phone.

The compatibility adjustment keeps two related event builders harmless while
preserving the rest of the app. One covers the periodic client-check routine.
The other covers an activity-status event that can describe automation and
screen-capture state. For each builder, the adjustment removes the routine's
outgoing identity where needed and returns before constructing the associated
event. The rest of WeChat continues to run normally. This avoids sending those
events over either the dedicated request path or the shared key-value
reporting path.

The script for this adjustment is `rpc_compat.py`. It reads and writes only the
arm64 slice of `Contents/Resources/wechat.dylib`.

### How to set it up

Quit WeChat before changing anything.

1. The script saves a copy of `Contents/Resources/wechat.dylib` as
   `wechat.dylib.rpc_clean.bak` when it makes the first adjustment.
2. Preview and apply:
   ```sh
   python3 rpc_compat.py --dry-run
   python3 rpc_compat.py
   ```
3. Re-sign the app bundle with [wechattweak](https://github.com/zengtianli/wechattweak):
   ```sh
   wechattweak patch --app /Applications/WeChat.app --variant keeptip --block-update
   ```
   This tool handles entitlement preservation, nested framework signing,
   and quarantine-attribute cleanup automatically.

### What to verify

- `open -a WeChat` starts normally.
- The session stays connected during extended use and after restarting WeChat.
- `rpc_compat.py --dry-run` reports every adjustment as already applied.
- `window_driver windows` shows `sharingState: 1` for the main window.
- `window_driver observe <window-id>` returns a real image, not a transparent or wallpaper-only frame.
- `window_driver ocr <window-id>` can read chat names.

### How to undo

- Quit WeChat.
- Restore the saved `wechat.dylib.rpc_clean.bak` over `Contents/Resources/wechat.dylib`.
- Re-sign the app bundle with wechattweak.
- Remove the companion dylib.

Keep the original backup in a safe place. Do not ship the modified app.

## Important notes for agents

- **Never use `codesign --remove-signature`** on WeChat. This strips entitlements
  and macOS will kill the process at launch (see wechattweak issue #1038).
- Always use **wechattweak** for re-signing. It preserves entitlements,
  handles 156 nested code objects, and validates with `codesign --verify --deep --strict`.
- If WeChat crashes with `Invalid Page` after any modification, the entitlements
  were lost. Reinstall WeChat from the official DMG and start over.
- The fresh install should come from
  [Rodert/wechat-mac-versions](https://github.com/Rodert/wechat-mac-versions/releases)
  to ensure you get the exact version (4.2.0.54 / build 270390).
- The official `https://dldir1.qq.com/weqq/mac/WeChat.dmg` may serve a
  different build number and require different matching offsets.
