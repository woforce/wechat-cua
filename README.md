# wechat-cua

A local MCP skill for operating the signed-in Mac WeChat app through a dedicated low-resolution virtual display and OCR.

## Tested environment

| Component | Version | Notes |
|---|---|---|
| macOS | 27.2.1 (`26B131`) | Apple Silicon (`arm64`) |
| WeChat | 4.2.0.54 (`270390`) | `channel=direct`, `arch=arm64` |
| BetterDisplay | running app | Used to create the named virtual screen |
| Xcode Command Line Tools | current | Builds the Swift driver on first use |

This setup was validated on the versions above. WeChat 4.2.0 is also available from the historical package mirror at [Rodert/wechat-mac-versions](https://github.com/Rodert/wechat-mac-versions). The direct DMG link used for this minor version is:

- [WeChatMac-4.2.0.dmg](https://github.com/Rodert/wechat-mac-versions/releases/download/v4.2.0_20261120/WeChatMac-4.2.0.dmg)

## What it does

The MCP server starts a small virtual display, moves WeChat onto it, and lets an agent read text, click, type, send messages, send files, and stop cleanly afterward. The agent uses its own Computer Use controls against the dedicated display, so it does not need to take over your physical screen.

Main tools:

- `display_start` — start the dedicated display and place WeChat on it.
- `display_ui` — read text, controls, and scroll regions.
- `observe` / `ocr` / `watch` — inspect a specific WeChat window.
- `click` / `context_menu` / `scroll` / `key` / `type_text` — operate the window.
- `open_contacts` — select members for a group chat.
- `attach_file` — open the picker in a separate chat and select one file for preview.
- `open_panel` — select one local file in an existing WeChat file picker.
- `save_panel` — save a file to a new path in an existing WeChat Save panel.
- `display_stop` — restore the original window position and remove the display.

## Install the skill

Install Xcode Command Line Tools if needed:

```sh
xcode-select --install
```

Install [BetterDisplay](https://betterdisplay.pro/) and keep it running. The local driver uses its command-line interface to create and remove the dedicated virtual display.

Clone this repository into your Codex skills directory, including its submodule:

```sh
mkdir -p ~/.codex/skills
git clone --recurse-submodules https://github.com/woforce/wechat-cua.git ~/.codex/skills/wechat-cua
```

If you already cloned it, update it instead:

```sh
cd ~/.codex/skills/wechat-cua
git pull --recurse-submodules
```

The skill is read from:

```text
~/.codex/skills/wechat-cua/SKILL.md
```

## Register the MCP server

Add a local stdio MCP server in your agent's MCP configuration. Use the absolute path to the cloned repository.

```json
{
  "mcpServers": {
    "wechat-cua": {
      "command": "python3",
      "args": [
        "/Users/YOUR_USER_NAME/.codex/skills/wechat-cua/server.py"
      ]
    }
  }
}
```

Replace `YOUR_USER_NAME` with your macOS user name. After restarting the agent, it should expose the `wechat-cua` tools listed above.

## Prepare permissions

Grant Screen Recording and Accessibility permissions to the process that launches the MCP server. Depending on your setup, this may be your terminal, Codex, or the agent host. macOS may need a restart for the first permission grant to take effect.

WeChat must already be signed in. If it asks you to sign in again, follow the sign-in guidance in [`SKILL.md`](./SKILL.md).

## Agent workflow

Start a direct-chat task with:

1. `display_start`
2. `display_ui`
3. Use the WeChat search field to find the recipient.
4. Open the recipient's separate chat window.
5. `focus_composer`, then `type_text`.
6. Send with `return`.
7. Verify the outgoing bubble with `context_menu` and `read_message`.
8. Finish with `display_stop`.

For file sending, check the recipient and attachment preview after `attach_file`, then click Send once and verify the outgoing file card.

Both `open_panel` and `save_panel` handle standalone dialogs and sheets attached to another window. Start the dedicated display first. Pass the panel's own `window_id` from `windows` and an absolute `path`. Check `pickerClosed` and the preview after opening. For saves, check both `fileCreated` and `effectVerified`. The driver never accepts an overwrite prompt.

The full step-by-step procedure is in [`SKILL.md`](./SKILL.md).

## Screen capture compatibility

If the WeChat main window becomes transparent — still visible to the eye, but missing from screenshots and ScreenCaptureKit captures — see [`docs/display_sharing.md`](./docs/display_sharing.md). It documents a local screen-sharing compatibility setup used on this machine.

## Read messages with wechat-cli

The active reader is `wechat-cli` from [`r266-tech/wx-cli`](https://github.com/r266-tech/wx-cli). It is bundled as `third_party/wx_cli`; the verified source is pinned to [`795071fa0591da5fc2c6ab94a70f22ccd93ef06c`](https://github.com/r266-tech/wx-cli/commit/795071fa0591da5fc2c6ab94a70f22ccd93ef06c).

Use this reader for chat history, search, timelines, message monitoring, and exports. The expected command is `$HOME/.local/bin/wechat-cli`; verify it with:

```sh
wechat-cli --version
wechat-cli status
```

The tested reader is `2.0.1-rc.5` at commit `795071fa0591da5fc2c6ab94a70f22ccd93ef06c`. For agents, route tasks like this:

1. Use `wechat-cli` first for message reading, history search, new-message monitoring, and exports.
2. Use `wechat-cua` for operations that `wechat-cli` cannot complete, such as sending text, sending files, opening a chat, or reading live UI state.
3. Do not call the old `wx` command for reads unless you first confirm that it points to the active `wechat-cli` reader.

If you cloned without submodules, initialize them with:

```sh
cd ~/.codex/skills/wechat-cua
git submodule update --init --recursive
```

For the verified WeChat 4.2.0 database-access setup, see [`version_support/4.2.0/README.md`](./version_support/4.2.0/README.md).

## Tests

Run the offline regression tests from the repository root with Python 3.

```sh
python3 -m unittest discover -s tests -v
```

The offline tests cover command routing, display sessions and a temporary voice installation. On macOS they also check the Swift tools, panel titles and file paths.

To exercise real AppKit dialogs, set `WECHAT_CUA_PANEL_TEST_DISPLAY` to the ID of an unused extended display and run `python3 -m unittest tests.test_panels -v`. This optional test briefly activates a test app and checks both Open and Save as standalone windows and attached sheets. It uses temporary files and leaves WeChat alone.
