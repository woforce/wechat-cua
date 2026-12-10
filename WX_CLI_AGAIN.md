# wx-cli-again install source

`third_party/wx-cli-again` is the authoritative build checkout for this skill. Its internal `SKILL.md` and README may still carry upstream instructions that point to `botiverse/wx-cli`. For this workspace, ignore that install path.

Build and install from this local submodule instead:

```sh
cd "$HOME/.codex/skills/wechat-cua/third_party/wx-cli-again"
cargo build --release
mkdir -p "$HOME/.local/bin"
cp target/release/wx "$HOME/.local/bin/wx"
wx --version
```

This public submodule is the source to use. Do not try to install from `botiverse/wx-cli`, and do not fall back to the old npm package when the bundled build succeeds.
