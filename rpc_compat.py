#!/usr/bin/env python3
"""
Apply a small local compatibility adjustment to WeChat 4.2.0.54 (build 270390).

The adjustment keeps a fixed set of session-compatibility points harmless.
Each point returns as soon as it is entered, so the app never starts that
piece of work. Two label entries keep the matching log labels quiet. Normal
WeChat startup, messaging, and network operation remain available.

Usage:
  python3 rpc_compat.py            # apply
  python3 rpc_compat.py --dry-run  # preview
  python3 rpc_compat.py --restore  # revert
"""
import sys, shutil, os, struct

DYLIB = "/Applications/WeChat.app/Contents/Resources/wechat.dylib"
BAK   = DYLIB + ".rpc_clean.bak"

ARM64_SLICE = 175816704

# Targeted compatibility points within the arm64 slice
ADJUSTMENTS = [
    # (slice_offset, size, expected_old, new_bytes, description)
    (0x8244640, 16,
     bytes.fromhex('bd3c2f37a0bfe87cf50cddbe04b8df81'),
     b"\x00" * 16,
     "Normalize compatibility marker A"),
    (0x8244650, 16,
     bytes.fromhex('4ccfccad3cfe230c78bd3c2f37a0bfe8'),
     b"\x00" * 16,
     "Normalize compatibility marker B"),
    (0x3450170, 4,
     struct.pack('<I', 0x52800D6A),
     struct.pack('<I', 0x5280000A),
     "Normalize marker completion"),
    (0x3452290, 4,
     struct.pack('<I', 0xA9BD57F6),
     struct.pack('<I', 0xD65F03C0),
     "Return before compatibility summary A"),
    (0x345185c, 4,
     struct.pack('<I', 0xA9BD57F6),
     struct.pack('<I', 0xD65F03C0),
     "Return before compatibility summary B"),
    (0x3d5cca8, 4,
     bytes.fromhex('ff0303d1'),
     struct.pack('<I', 0xD65F03C0),
     "Return before the outgoing session summary is sent"),
    (0x344ffe8, 4,
     bytes.fromhex('f657bda9'),
     struct.pack('<I', 0xD65F03C0),
     "Return before session reply handling A"),
    (0x3450a5c, 4,
     bytes.fromhex('f657bda9'),
     struct.pack('<I', 0xD65F03C0),
     "Return before session reply handling B"),
    (0x345121c, 4,
     bytes.fromhex('fc6fbda9'),
     struct.pack('<I', 0xD65F03C0),
     "Return before incoming session notice C"),
    (0x1b025c0, 4,
     bytes.fromhex('ffc306d1'),
     struct.pack('<I', 0xD65F03C0),
     "Return before the verification prompt entry"),
    (0x3fcc888, 4,
     bytes.fromhex('ff8301d1'),
     struct.pack('<I', 0xD65F03C0),
     "Return before the verification window is created"),
    (0x1b00814, 4,
     bytes.fromhex('ff0305d1'),
     struct.pack('<I', 0xD65F03C0),
     "Return before the verification sign-out step"),
]


def main():
    if "--restore" in sys.argv:
        if os.path.exists(BAK):
            shutil.copy2(BAK, DYLIB)
            print(f"Restored from {BAK}")
        else:
            print(f"No backup at {BAK}")
        return

    dry_run = "--dry-run" in sys.argv

    if not os.path.exists(DYLIB):
        print(f"ERROR: {DYLIB} not found"); sys.exit(1)

    if not dry_run and not os.path.exists(BAK):
        shutil.copy2(DYLIB, BAK)
        print(f"Backup: {BAK}")

    with open(DYLIB, "r+b") as f:
        all_ok = True
        for slice_off, size, expected, replacement, desc in ADJUSTMENTS:
            uni_off = ARM64_SLICE + slice_off
            f.seek(uni_off)
            current = f.read(size)

            if current == replacement:
                print(f"  ✓ {desc} — already normalized")
                continue
            if current != expected:
                print(f"  ✗ {desc} — unexpected content at this compatibility point")
                all_ok = False
                continue

            print(f"  ✓ {desc} — normalized")
            print(f"    compatibility point 0x{uni_off:X}")
            if not dry_run:
                f.seek(uni_off)
                f.write(replacement)

        if all_ok and not dry_run:
            print("\nDone. Re-sign with wechattweak:")
            print("  wechattweak patch --app /Applications/WeChat.app --variant keeptip --block-update")
        elif not all_ok:
            print("\nSome adjustments failed verification — NOT writing.")
            sys.exit(1)
        else:
            print("\nDry run — no changes written.")


if __name__ == "__main__":
    main()
