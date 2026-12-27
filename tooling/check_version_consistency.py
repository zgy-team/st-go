#!/usr/bin/env python3
"""Check that the app display version and Android Gradle wiring stay in sync.

Exit code 0 means the three checked locations agree; 1 means a mismatch or a
missing expected declaration.
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path


VERSION_RE = re.compile(r"^\d+\.\d+\.\d+\+\d+$")
PUBSPEC_VERSION_RE = re.compile(r"^version:\s*(\S+)\s*$", re.MULTILINE)
CONFIG_VERSION_RE = re.compile(r"const String kAppVersion = '([^']+)';")


def check(root: Path) -> list[str]:
    errors: list[str] = []
    pubspec_path = root / "app/pubspec.yaml"
    config_path = root / "app/lib/core/config.dart"
    gradle_path = root / "app/android/app/build.gradle.kts"

    pubspec_match = PUBSPEC_VERSION_RE.search(pubspec_path.read_text(encoding="utf-8"))
    config_match = CONFIG_VERSION_RE.search(config_path.read_text(encoding="utf-8"))
    if pubspec_match is None:
        errors.append("app/pubspec.yaml: missing top-level version: X.Y.Z+N")
    if config_match is None:
        errors.append("app/lib/core/config.dart: missing kAppVersion declaration")
    if pubspec_match is not None and config_match is not None:
        pubspec_version = pubspec_match.group(1)
        config_version = config_match.group(1)
        if not VERSION_RE.fullmatch(pubspec_version):
            errors.append(f"app/pubspec.yaml: malformed version {pubspec_version!r}")
        if pubspec_version != config_version:
            errors.append(
                "app version mismatch: pubspec.yaml has "
                f"{pubspec_version!r} but config.dart has {config_version!r}"
            )

    gradle = gradle_path.read_text(encoding="utf-8")
    for declaration in ("versionCode = flutter.versionCode", "versionName = flutter.versionName"):
        if declaration not in gradle:
            errors.append(
                f"app/android/app/build.gradle.kts: missing {declaration!r} "
                "(do not hardcode a different Android version)"
            )
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--root",
        type=Path,
        default=Path(__file__).resolve().parents[1],
        help="repository root (defaults to this script's repository)",
    )
    args = parser.parse_args()
    errors = check(args.root)
    if errors:
        for error in errors:
            print(f"FAIL: {error}", file=sys.stderr)
        return 1
    version = PUBSPEC_VERSION_RE.search((args.root / "app/pubspec.yaml").read_text(encoding="utf-8")).group(1)
    print(f"PASS: version {version} matches pubspec.yaml, config.dart and Android Gradle wiring")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
