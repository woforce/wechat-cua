---
name: wechat-cua
description: Read WeChat chats and send direct messages on this Mac. Start with the dedicated low-resolution display and OCR.
---

# WeChat direct chats

Use only the `wechat-cua` MCP tools for this procedure.

## Open a direct chat

1. Call `display_start` first. Call `display_ui` to read `texts` for `mainWindowID`.
2. Call `key` with `cmd+f` on `mainWindowID`. This activates the top-left search field (`搜索`). Use `cmd+a` to select existing search text. Call `type_text` with the recipient's name.
3. Call `display_ui` to read the search results. If the results use a separate window, call `windows` to get its ID. Call `ocr` on that window.
4. Check the result category. Click the contact or direct chat with the exact name. Use the result's window ID and coordinates. If no single contact or direct chat matches, report the search result and end the task.
5. Call `display_ui`. Check the recipient's name in the chat header. Read the chat text from `texts`.

Use `open_contacts` only to select members for a group chat.

## Send and check a message

1. Use `context_menu` on the recipient's row in the chat list. Click `独立窗口显示` in that menu.
2. Check `detachedWindow` in the click result. Check the recipient's full name in `title` and that `onDedicatedDisplay` is true. Use its `id` for the next steps. If placement fails, report `placementError` and end the task.
3. Use `focus_composer` in that window. Call `type_text` with the exact message. Use `verify_draft` if you need to compare the selected draft.
4. Call `key` with `return` once in that same window to send the message.
5. Use `context_menu` on the new outgoing message. Call `read_message` with the chat window ID and menu window ID. Report success if the text matches. If the check fails, report the send action as submitted and the message as unverified.

## End the task

Call `display_stop` before you finish, also when a step fails. This returns the windows moved by this session to their saved positions.

`display_ui` returns coordinates relative to each window. `display_frame` returns a frame of the whole display. Pass `revision` as `after` to wait for a change.

## Read the next page

1. Choose the area in `scrollRegions`.
2. Pass its `pageUp` or `pageDown` arguments to `scroll`.
3. Call `display_ui` again. Compare `texts` in the same area. Use the overlap to check for missing rows.
4. Repeat until you read the requested range or the area stops moving.
