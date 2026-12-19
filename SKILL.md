---
name: wechat-cua
description: Read WeChat chats and send text or files on this Mac. Always use the dedicated low-resolution display for all interactions.
---

**Always call `display_start` first.** This creates a dedicated virtual display and moves WeChat windows there. All clicks, text, and keys go through this display so your physical screen and cursor are unaffected. Never use `window-driver click`/`text`/`key` directly on the physical display.

For reading local messages, use the active `wechat-cli` reader documented in [`WECHAT_CLI.md`](./WECHAT_CLI.md). Use `wechat-cua` only for actions `wechat-cli` cannot complete (sending text or files). Keep the display active until the task ends.

For voice transcription correction, see [`VOICE.md`](./VOICE.md).

## Sign in

If WeChat asks to sign in, click the button (`进入微信` or `登录`). If it needs a QR scan, capture it and ask the user to scan.

## Open a chat

1. `display_start` → `display_ui` to find `mainWindowID`.
2. `key mainWindowID cmd+f` → `type_text` with the recipient's name → `display_ui` to read results.
3. Click the matching contact or direct chat row. If none matches, report and stop.
4. `display_ui` again to confirm the chat header shows the recipient's name.

## Send a message

1. `context_menu` on the recipient's row → click `独立窗口显示`.
2. Confirm `onDedicatedDisplay: true` and the title matches. Use the returned window `id`.
3. `focus_composer` → `type_text` with the exact message → `key return`.
4. `context_menu` on the outgoing message → `read_message` to verify. Report unverified if it doesn't match.

## Send a file

1. Open the recipient's chat on the dedicated display.
2. `attach_file` with window ID, title, absolute path, and folder icon coordinates.
3. Click Send. `display_ui` to verify the file card appeared.

## Save image or file

1. `context_menu` on the item → click `另存为…`.
2. `save_panel` with the Save panel's `window_id` and destination path.
3. Check `fileCreated` in the result.

## End

Call `display_stop` even if a step failed. This restores original window positions.

## Reference

`display_ui` coordinates are relative to each window. `display_frame` covers the whole display. Pass `revision: {after: N}` to wait for a change. `scroll` with `pageUp`/`pageDown` on a `scrollRegion` to read more.
