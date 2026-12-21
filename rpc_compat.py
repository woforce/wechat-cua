#!/usr/bin/env python3
"""
Apply a small local compatibility adjustment to WeChat 4.2.0.54 (build 270390).

The adjustment keeps the affected routine's normal control flow harmless:
it removes the routine's outgoing identity, prevents one character from being
reassembled, and returns before constructing the associated event. No network
request is dispatched for that event.

Usage:
  python3 rpc_compat.py            # apply
  python3 rpc_compat.py --dry-run  # preview
  python3 rpc_compat.py --restore  # revert
"""
import sys, shutil, os, struct

DYLIB = "/Applications/WeChat.app/Contents/Resources/wechat.dylib"
BAK   = DYLIB + ".rpc_clean.bak"

ARM64_SLICE = 175816704

# Four targeted adjustments within the arm64 slice
ADJUSTMENTS = [
    # (slice_offset, size, expected_old, new_bytes, description)
    (0x8244640, 16,
     bytes.fromhex('bd3c2f37a0bfe87cf50cddbe04b8df81'),
     b"\x00" * 16,
     "Remove the routine identity prefix"),
    (0x8244650, 16,
     bytes.fromhex('4ccfccad3cfe230c78bd3c2f37a0bfe8'),
     b"\x00" * 16,
     "Remove the routine identity suffix"),
    (0x3450170, 4,
     struct.pack('<I', 0x52800D6A),
     struct.pack('<I', 0x5280000A),
     "Prevent suffix-character assembly"),
    (0x3452290, 4,
     struct.pack('<I', 0xA9BD57F6),
     struct.pack('<I', 0xD65F03C0),
     "Return before the client-check event"),
    (0x345185c, 4,
     struct.pack('<I', 0xA9BD57F6),
     struct.pack('<I', 0xD65F03C0),
     "Return before the activity-status event"),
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
                print(f"  ✓ {desc} — already adjusted")
                continue
            if current != expected:
                print(f"  ✗ {desc} — expected {expected!r}, got {current!r}")
                all_ok = False
                continue

            print(f"  {desc}")
            print(f"    @0x{uni_off:X}: {current!r} → {replacement!r}")
            if not dry_run:
                f.seek(uni_off)
                f.write(replacement)

        if all_ok and not dry_run:
            print("\nDone. Re-sign:")
            print("  codesign --force --sign - /Applications/WeChat.app")
        elif not all_ok:
            print("\nSome adjustments failed verification — NOT writing.")
            sys.exit(1)
        else:
            print("\nDry run — no changes written.")


if __name__ == "__main__":
    main()
