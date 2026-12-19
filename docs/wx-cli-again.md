# wx-cli-again reference checkout

`third_party/wx-cli-again` is kept as a reference checkout. The active reader on this setup is now `wechat-cli`; see [`WECHAT_CLI.md`](./WECHAT_CLI.md). Its internal docs may still carry upstream instructions that point to `botiverse/wx-cli`; do not use those as the active install path.

Build and install from this local submodule instead:

```sh
cd "$HOME/.codex/skills/wechat-cua/third_party/wx-cli-again"
cargo build --release
mkdir -p "$HOME/.local/bin"
cp target/release/wx "$HOME/.local/bin/wx"
wx --version
```

This public submodule is the source to use. Do not try to install from `botiverse/wx-cli`, and do not fall back to the old npm package when the bundled build succeeds.
