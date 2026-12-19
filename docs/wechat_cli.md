# Active message reader: wechat-cli

Use `wechat-cli` as the active reader for local WeChat messages, chat history, search, timelines, and exports. The verified binary is:

- command: `wechat-cli`
- expected path: `$HOME/.local/bin/wechat-cli`
- version: `2.0.1-rc.5`
- source commit: [`795071fa0591da5fc2c6ab94a70f22ccd93ef06c`](https://github.com/r266-tech/wx-cli/commit/795071fa0591da5fc2c6ab94a70f22ccd93ef06c)
- source repository: [`r266-tech/wx-cli`](https://github.com/r266-tech/wx-cli)

The source is bundled as `third_party/wx_cli`. Do not substitute the old `wx` command unless you first confirm that it points to this same reader.

Check the active reader:

```sh
wechat-cli --version
wechat-cli status
```

`wechat-cli status` should report `schema2_ready: true` and `live_read_ok: true`. If it is missing, install the release bundle or rebuild from `third_party/wx_cli`, then place the executable and `libWCDB.dylib` together in a directory and link the executable into `$HOME/.local/bin`.

## DeepSeek voice transcription

During ordinary reads, `wechat-cli` decodes uncached voice messages locally to 24 kHz mono WAV and sends the audio to [DeepSeek ASR](https://api-docs.deepseek.com/zh-cn/guides/asr/). DeepSeek bills by audio duration. The reader caches audio and transcripts locally. Use `--strict-read-only` to reuse cached transcripts without sending new audio.

1. Save `DEEPSEEK_API_KEY` as a single unquoted `KEY=value` line in the ignored `.env` at the repository root. Restrict access with `chmod 600 .env`.
2. With Git and Xcode Command Line Tools installed, run `./voice/install`. It builds the [pinned SILK SDK](https://github.com/kn007/silk-v3-decoder/tree/507be6bca8ce1fb977a061481f1d79e8c610e309/silk) and links the transcriber to this checkout. Keep the checkout in place. Rerun the installer after moving it, replacing the CLI symlink, or upgrading from a checkout that used the old `voice/deepseek-asr` filename.
3. Check `wechat-cli asr status` for `wechat_voice_ready: true` and a `custom_transcriber` ending in `deepseek-asr`. To verify a live request, run `./voice/deepseek_asr sample.wav` with a test recording.

Use `wechat-cli timeline "$CHAT" --type voice --limit 3` for recent voice messages. The CLI labels the engine `custom`. Report `voice.transcript.text` when `voice.transcript.status` is `ok`.

The installer points `~/.local/bin/wechat-cli` at a launcher. This produces `path_binary_differs_from_current_executable` in `wechat-cli doctor`. To disable the integration, point the CLI symlink back to the target of `~/.local/share/wechat-cua/voice/upstream`.
