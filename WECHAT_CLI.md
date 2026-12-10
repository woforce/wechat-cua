# Active message reader: wechat-cli

Use `wechat-cli` as the active reader for local WeChat messages, chat history, search, timelines, and exports. The verified binary is:

- command: `wechat-cli`
- expected path: `$HOME/.local/bin/wechat-cli`
- version: `2.0.1-rc.5`
- source commit: [`795071fa0591da5fc2c6ab94a70f22ccd93ef06c`](https://github.com/r266-tech/wx-cli/commit/795071fa0591da5fc2c6ab94a70f22ccd93ef06c)
- source repository: [`r266-tech/wx-cli`](https://github.com/r266-tech/wx-cli)

The source is bundled as `third_party/wx-cli`. Do not substitute the old `wx` command unless you first confirm that it points to this same reader.

Check the active reader:

```sh
wechat-cli --version
wechat-cli status
```

`wechat-cli status` should report `schema2_ready: true` and `live_read_ok: true`. If it is missing, install the release bundle or rebuild from `third_party/wx-cli`, then place the executable and `libWCDB.dylib` together in a directory and link the executable into `$HOME/.local/bin`.
