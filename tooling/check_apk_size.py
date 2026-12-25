#!/usr/bin/env python3
"""Check a split release APK against the M0.5 download-size gate.

Usage:
  python tooling/check_apk_size.py path/to/app-arm64-v8a-release.apk

The gate is a 25 MiB APK download budget and requires native libraries to be
compressed in the ZIP (extractNativeLibs=true / useLegacyPackaging=true).
Exit code 0 means pass; 1 means a gate violation or unreadable APK.
"""

from __future__ import annotations

import argparse
import os
import sys
import zipfile


GATE_MIB = 25


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk", help="path to a built split release APK")
    parser.add_argument("--max-mib", type=int, default=GATE_MIB)
    args = parser.parse_args()

    try:
        size = os.path.getsize(args.apk)
        limit = args.max_mib * 1024 * 1024
        with zipfile.ZipFile(args.apk) as archive:
            native = [
                info
                for info in archive.infolist()
                if info.filename.startswith("lib/") and info.filename.endswith(".so")
            ]
        failures: list[str] = []
        if not native:
            failures.append("no native .so entries found")
        stored = [
            info.filename
            for info in native
            if info.compress_type != zipfile.ZIP_DEFLATED
        ]
        if stored:
            failures.append("uncompressed native libraries: " + ", ".join(stored))
        if size > limit:
            failures.append(f"APK {size} bytes exceeds {limit} bytes ({args.max_mib} MiB)")
        print(
            f"apk={args.apk} bytes={size} mib={size / (1024 * 1024):.2f} "
            f"gate_mib={args.max_mib} native_libs={len(native)} compressed={not stored}"
        )
        if failures:
            for failure in failures:
                print(f"FAIL: {failure}", file=sys.stderr)
            return 1
        print("PASS: release APK download-size gate")
        return 0
    except (OSError, zipfile.BadZipFile) as error:
        print(f"FAIL: cannot inspect APK: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
