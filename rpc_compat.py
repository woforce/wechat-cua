#!/usr/bin/env python3
"""
Patch WeChat 4.2.0.54 (build 270390) to prevent the
security_managerReportClientCheck RPC from ever being sent.

Method: Zero the __const string data used to assemble the RPC name,
and patch the immediate in the instruction that appends the last
character. The constructor still runs normally (object properly
initialized, no undefined behavior), but the assembled RPC name
is an empty string. Mars framework cannot route an empty URI,
so no network request is ever dispatched.

Usage:
  python3 patch_clean_rpc.py            # apply
  python3 patch_clean_rpc.py --dry-run  # preview
  python3 patch_clean_rpc.py --restore  # revert
"""
import sys, shutil, os, struct

DYLIB = "/Applications/WeChat.app/Contents/Resources/wechat.dylib"
BAK   = DYLIB + ".rpc_clean.bak"

ARM64_SLICE = 175816704

# Three patch points within the arm64 slice
PATCHES = [
    # (slice_offset, size, expected_old, new_bytes, description)
    (0x8244640, 16,
     b"security_manager",
     b"\x00" * 16,
     "Clear 'security_manager' source data"),
    (0x8244650, 16,
     b"ReportClientChec",
     b"\x00" * 16,
     "Clear 'ReportClientChec' source data"),
    (0x3450170, 4,
     struct.pack('<I', 0x52800D6A),   # mov w10, #0x6B
     struct.pack('<I', 0x5280000A),   # mov w10, #0x00
     "Patch 'k' append to store zero"),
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
        for slice_off, size, expected, replacement, desc in PATCHES:
            uni_off = ARM64_SLICE + slice_off
            f.seek(uni_off)
            current = f.read(size)

            if current == replacement:
                print(f"  ✓ {desc} — already patched")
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
            print("\nSome patches failed verification — NOT writing.")
            sys.exit(1)
        else:
            print("\nDry run — no changes written.")


if __name__ == "__main__":
    main()
