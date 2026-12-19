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

1. 在虚拟屏上打开对方聊天窗口。
2. `attach_file` 传入窗口 ID、标题、文件绝对路径和文件夹图标坐标。
3. 点击发送。`display_ui` 确认文件卡片出现。

## 另存图片或文件

1. 在图片或文件上右键 → 点击「另存为…」。
2. `save_panel` 传入保存面板 `window_id` 和目标路径。
3. 检查返回结果中的 `fileCreated`。

## 语音转写纠错

见 [voice.md](./voice.md)。
