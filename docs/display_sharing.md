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

WeChat 4.2.0.54 has a small set of session-compatibility routines that can
end a working session and ask for a new sign-in on the phone. The adjustment
makes each of these routines return as soon as it is entered, so the routine
never starts its work. Everything else in WeChat runs as before.

The points fall into three groups.

1. **Outgoing session summary and its replies.** One point returns before the
   summary is sent. Two more return before the app handles the replies to it.
2. **Incoming session notices.** Three points return before the app handles a
   notice that asks for this kind of work, a notice that carries settings for
   it, and a notice that starts the verification prompt.
3. **Verification prompt.** Three points return before the prompt entry,
   before the verification window is created, and before the sign-out step
   that the prompt can trigger.

Two further entries keep the matching log labels quiet.

With these in place, no summary leaves the app through this path, incoming
notices of this kind are left alone, and the verification prompt does not
appear. One trade-off follows from the last point. If WeChat ever needs to
show that prompt during a sign-in, it will not appear, and the points have to
be restored first.

`rpc_compat.py` is the only tool needed. It reads and writes only the arm64
slice of `Contents/Resources/wechat.dylib`. Its `ADJUSTMENTS` table lists
every point with the offset, the bytes it expects to find, and the bytes it
writes. The table is the source of truth for this build. The descriptions
above explain what each group is for and are not enough to find the points
again in another build.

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

- `rpc_compat.py --dry-run` reports all twelve adjustments as already applied.
- `open -a WeChat` starts normally and the main window shows the chat list.
- The session stays connected during extended use and after restarting WeChat.
- `window_driver windows` shows `sharingState: 1` for the main window.
- `window_driver observe <window-id>` returns a real image, not a transparent or wallpaper-only frame.
- `window_driver ocr <window-id>` can read chat names.

### How to undo

- Quit WeChat.
- Restore the saved `wechat.dylib.rpc_clean.bak` over `Contents/Resources/wechat.dylib`.
- Re-sign the app bundle with wechattweak.
- Remove the companion dylib.
- With the original file back in place, the session routines above and the
  verification prompt work as they did before the adjustment.

Keep the original backup in a safe place. Do not ship the modified app.

## Important notes for agents

- **Never use `codesign --remove-signature`** on WeChat. This strips entitlements
  and macOS will kill the process at launch (see wechattweak issue #1038).
- Always use **wechattweak** for re-signing. It preserves entitlements,
  handles 156 nested code objects, and validates with `codesign --verify --deep --strict`.
- Never reuse the offsets from `ADJUSTMENTS` on another build. Stop when the
  version or build differs.
- If WeChat crashes with `Invalid Page` after any modification, the entitlements
  were lost. Reinstall WeChat from the official DMG and start over.
- The fresh install should come from
  [Rodert/wechat-mac-versions](https://github.com/Rodert/wechat-mac-versions/releases)
  to ensure you get the exact version (4.2.0.54 / build 270390).
- The official `https://dldir1.qq.com/weqq/mac/WeChat.dmg` may serve a
  different build number and require different matching offsets.
