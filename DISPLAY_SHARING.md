# Screen-readable windows on this Mac

Some apps decide at runtime whether their windows are shareable. When that flag is off, the window can remain visible on screen, but screenshots and ScreenCaptureKit captures show it as transparent or omit it. This is a small local compatibility layer that restores normal sharing for the main WeChat window on this Mac.

Use this only on your own machine, with the account you are allowed to operate.

## What it does

1. Builds a tiny companion library in the app bundle.
2. Adds one `LC_LOAD_DYLIB` entry to `Contents/Resources/wechat.dylib`.
3. Waits for `NSApplicationDidFinishLaunchingNotification`.
4. When a window asks for `NSWindowSharingNone`, it changes it back to `NSWindowSharingReadWrite`.
5. This makes the main window appear again in screenshots, ScreenCaptureKit captures, OCR, and existing CUA tooling.

## How to set it up

Quit WeChat before changing anything.

1. Save a copy of `Contents/Resources/wechat.dylib` as `wechat.dylib.bak`.
2. Compile a companion library into the app bundle, for example:
   ```sh
   xcrun clang -dynamiclib -fobjc-arc \
     -framework Foundation -framework AppKit \
     -o /Applications/WeChat.app/Contents/Resources/WeChatSharingHook.dylib \
     WeChatSharingHook.m
   codesign --force --sign - --options runtime \
     /Applications/WeChat.app/Contents/Resources/WeChatSharingHook.dylib
   ```
3. Register the companion library by adding one `LC_LOAD_DYLIB` entry to `wechat.dylib`. There is enough padding before the first section on this build.
4. Re-sign the app bundle with:
   ```sh
   codesign --force --sign - --entitlements WeChatEntitlements.plist /Applications/WeChat.app
   ```
5. Launch WeChat with `open -a WeChat`.

The app is now ad-hoc signed. Finder and Gatekeeper may refuse to open it directly, but `open -a WeChat` should work.

## What the companion should contain

- A small Objective-C constructor that registers an observer for `NSApplicationDidFinishLaunchingNotification`.
- On launch, swizzles `-[NSWindow setSharingType:]`.
- If the new type is `NSWindowSharingNone`, calls the original setter again with `NSWindowSharingReadWrite`.
- Logs each change so you can see whether the helper was installed.

## What to verify

- `open -a WeChat` starts normally.
- `window-driver windows` shows `sharingState: 1` for the main window.
- `window-driver observe <window-id>` returns a real image, not a transparent or wallpaper-only frame.
- `window-driver ocr <window-id>` can read chat names.

## How to undo

- Quit WeChat.
- Restore the saved `wechat.dylib.bak` over `Contents/Resources/wechat.dylib`.
- Re-sign the app bundle.
- Remove the companion dylib.

Keep the original backup in a safe place. Do not ship the modified app.
