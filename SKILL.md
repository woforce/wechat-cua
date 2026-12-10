---
name: wechat-cua
description: Read WeChat chats and send text or files on this Mac. Start with the dedicated low-resolution display and OCR.
---

# WeChat direct chats

For reading local messages, prefer the bundled `wx-cli-again` skill. If it is not installed, install it from the local submodule using [`WX_CLI_AGAIN.md`](./WX_CLI_AGAIN.md); do not follow upstream instructions that point to `botiverse/wx-cli`. For WeChat 4.2.0 database-access setup, follow [`version_support/4.2.0/README.md`](./version_support/4.2.0/README.md). Use `wechat-cua` for actions that skill cannot complete, such as sending text or files. Keep the dedicated display active until a `wechat-cua` task ends.

## Sign in again

1. If WeChat asks you to sign in again, click the sign-in button (`进入微信` or `登录`) when it is visible.
2. If WeChat requires a QR scan, capture the current QR code and attach the image to this chat. Ask the user to scan it with WeChat on their phone.
3. Wait for the user to finish signing in. Check that the main WeChat window is open before you resume.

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

## Send and check a file

1. Open the recipient's separate chat window on the dedicated display. Check the exact title and `onDedicatedDisplay`.
2. Call `display_ui` to find the chat. Use `observe` on that window if you need to locate the folder icon.
3. Call `attach_file` with the chat ID, exact title, absolute file path, and folder icon coordinates.
4. Check that `pickerClosed` is true. Call `display_ui` to check the file name and size in the composer. If the file is missing, report the result and end the task.
5. Click Send once. Call `display_ui` again. Check the file name and size in the new outgoing file card.

## End the task

Call `display_stop` before you finish, also when a step fails. This returns the windows moved by this session to their saved positions.

`display_ui` returns coordinates relative to each window. `display_frame` returns a frame of the whole display. Pass `revision` as `after` to wait for a change.

## Read the next page

1. Choose the area in `scrollRegions`.
2. Pass its `pageUp` or `pageDown` arguments to `scroll`.
3. Call `display_ui` again. Compare `texts` in the same area. Use the overlap to check for missing rows.
4. Repeat until you read the requested range or the area stops moving.
