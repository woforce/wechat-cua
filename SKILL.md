---
name: wechat-cua
description: Read WeChat chats, send messages or files, browse Moments, and save files on this Mac. Always use the dedicated low-resolution display for all interactions.
---

**Always call `display_start` first.** This creates a dedicated virtual display and moves WeChat windows there. All clicks, text, and keys go through this display so your physical screen and cursor are unaffected. Never use `window_driver click`/`text`/`key` directly on the physical display.

For reading local messages, use the active `wechat-cli` reader documented in [`docs/wechat_cli.md`](./docs/wechat_cli.md). Use `wechat-cua` only for actions `wechat-cli` cannot complete. Keep the display active until the task ends.

## Sign in

If WeChat asks to sign in, click the button (`进入微信` or `登录`). If it needs a QR scan, capture it and ask the user to scan.

## Task guides

- 聊天操作（打开聊天 / 发消息 / 发文件 / 另存图片）：[`docs/chat.md`](./docs/chat.md)
- 朋友圈（进入 / 发布 / 仅自己可见）：[`docs/moments.md`](./docs/moments.md)
- 语音转写纠错：[`docs/voice.md`](./docs/voice.md)
- 屏幕共享修复：[`docs/display_sharing.md`](./docs/display_sharing.md)
- wx-cli-again 消息读取：[`docs/wx_cli_again.md`](./docs/wx_cli_again.md)

## End

Call `display_stop` even if a step failed. This restores original window positions.

## Reference

`display_ui` coordinates are relative to each window. `display_frame` covers the whole display. Pass `revision: {after: N}` to wait for a change. `scroll` with `pageUp`/`pageDown` on a `scrollRegion` to read more.
