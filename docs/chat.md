# 聊天操作

## 打开聊天

1. `display_start` → `display_ui` 找到 `mainWindowID`。
2. `key mainWindowID cmd+f` → `type_text` 输入联系人名 → `display_ui` 读取搜索结果。
3. 点击匹配的联系人或聊天行。若没有匹配项，报告并停止。
4. 再次 `display_ui` 确认聊天标题栏显示对方名字。

## 发送消息

1. 在聊天列表中右键对方行 → 点击「独立窗口显示」。
2. 确认返回结果中 `onDedicatedDisplay: true` 且 `title` 匹配。使用返回的窗口 `id`。
3. `focus_composer` → `type_text` 输入消息原文 → `key return`。
4. 在新发送的消息上右键 → `read_message` 校验。若不匹配则报告为已提交未验证。

## 发送文件

1. 打开独立聊天窗口，核对 `title` 和 `onDedicatedDisplay`。列表可能重新排序，标题不符就重新定位。
2. 用 `attach_file` 传入聊天窗口 ID、标题、文件绝对路径和文件夹图标坐标。若系统选文件面板已经打开，用 `windows` 取面板自己的 ID，直接调用 `open_panel(window_id, path)`。
3. 等 `pickerClosed` 为真，用 `display_ui` 核对收件人和附件预览。只在用户已要求发送时点一次发送，检查新文件卡片。

## 另存图片或文件

1. 在图片或文件上右键 → 点击「另存为…」。
2. 用 `windows` 查找「另存为」面板。即使面板附在聊天窗口下，也要用面板自己的 ID 调用 `save_panel(window_id, path)`。路径须为现有目录中的新文件绝对路径。
3. `fileCreated` 和 `effectVerified` 都为真表示面板已关闭且文件已生成。结果不明时先检查目标路径和当前窗口，避免重复提交。

## 语音转写纠错

见 [voice.md](./voice.md)。
