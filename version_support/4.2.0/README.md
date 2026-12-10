# WeChat 4.2.0 local-data setup

This note records the setup that was verified on the local machine for WeChat 4.2.0.54 (`270390`) on macOS 27.2.1 (`arm64`). It describes the repositories, installation order, and the local authorization flow used by the data-reading tools.

## Components

| Purpose | Repository | Used for |
|---|---|---|
| Active message reader | [`r266-tech/wx-cli`](https://github.com/r266-tech/wx-cli) | Queries local WeChat databases, chats, search results, attachments, and statistics through `wechat-cli`. |
| Reference CLI | [`jackwener/wx-cli-again`](https://github.com/jackwener/wx-cli-again) | Kept as a reference checkout; not the active reader on this machine. |
| Local-data preparation helper | [`r266-tech/wxkey`](https://github.com/r266-tech/wxkey) | Prepares the local database credentials needed by `wx-cli`. |
| Compatibility definitions | [`Rion-Wu-tech/wechat-intelligence-hub`](https://github.com/Rion-Wu-tech/wechat-intelligence-hub) | Provides the pinned compatibility definition used with `wxkey`. |

The relevant compatibility files live in the hub repository under [`providers/wxkey`](https://github.com/Rion-Wu-tech/wechat-intelligence-hub/tree/main/providers/wxkey). The tested `wxkey` baseline is commit [`01e96fa58ce3ff061dce83e4c36f62104ebc6b16`](https://github.com/r266-tech/wxkey/commit/01e96fa58ce3ff061dce83e4c36f62104ebc6b16).

## Install the active message reader

The tested reader is `wechat-cli 2.0.1-rc.5`, source commit [`795071fa0591da5fc2c6ab94a70f22ccd93ef06c`](https://github.com/r266-tech/wx-cli/commit/795071fa0591da5fc2c6ab94a70f22ccd93ef06c). Install its release bundle so that `wechat-cli` and `libWCDB.dylib` remain in the same directory, then link the executable into your PATH:

```sh
mkdir -p "$HOME/.local/bin"
ln -sf "$HOME/.local/share/wechat-cua/wechat-cli-v2.0.1-rc.5-darwin-arm64/wechat-cli" "$HOME/.local/bin/wechat-cli"
wechat-cli --version
```

## Prepare local database access

1. Keep WeChat installed and signed in.
2. Install Go, then prepare the local-data helper from the two repositories above:

   ```sh
   H="$HOME/.codex/skills/wechat-cua/third_party/wechat-intelligence-hub"
   S="$HOME/.codex/skills/wechat-cua/third_party/wxkey"
   O="$TMPDIR/wxkey-prepared"
   python3 "$H/providers/wxkey/prepare_candidate.py" --source "$S" --out "$O"
   cd "$O/source"
   GOTOOLCHAIN=local go test ./cmd/wxkey -count=1
   GOTOOLCHAIN=local go build -trimpath -o "$TMPDIR/wxkey" ./cmd/wxkey
   ```

3. Run the preparation flow once:

   ```sh
   WXKEY_PBKDF_PROBE_TIMEOUT=10m "$TMPDIR/wxkey" bootstrap
   ```

4. When the helper opens its companion WeChat window, continue the normal sign-in flow:
   - click `进入微信`;
   - scan the QR code with WeChat on the phone;
   - if the QR code expires, click `扫码登录` to create a new one;
   - approve the sign-in on the phone.
5. Wait for the helper to finish. It records the local database credentials into `wx-cli`'s local configuration.
6. Verify that message reading works:

   ```sh
   wechat-cli sessions
   wechat-cli search "你好" --limit 20
   ```

In the verified setup, this registered credentials for 20 local database shards. Subsequent searches ran without re-entering the administrator password.

## Safety notes

- The credentials are local-only and must never be committed, exported, or shared.
- Do not copy `all_keys.json`, `config.json`, database files, or WAL files into this repository.
- If permissions change or WeChat signs in as another account, rerun the preparation flow instead of sharing credential files between accounts.
