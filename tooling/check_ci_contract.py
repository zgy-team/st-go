#!/usr/bin/env python3
"""Guard the CI workflow against silently dropping package checks.

The workflow is intentionally inspected as text so the same check runs on
Windows and Linux without third-party YAML packages.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path


REQUIRED = {
    "format check": "dart format --output=none --set-exit-if-changed packages app/lib app/test",
    "protocol analyze": "(cd packages/st_protocol && dart analyze)",
    "client analyze": "(cd packages/st_client && dart analyze)",
    "render analyze": "(cd packages/st_render_assets && dart analyze)",
    "protocol tests": "(cd packages/st_protocol && dart test)",
    "client tests": "(cd packages/st_client && dart test)",
    "render tests": "(cd packages/st_render_assets && dart test)",
    "app analyze": "(cd app && flutter analyze)",
    "app tests": "(cd app && flutter test)",
    "version check": "python tooling/check_version_consistency.py",
    "CI contract check": "python tooling/check_ci_contract.py",
    "tooling tests": "python -m unittest discover -s tooling -p 'test_*.py'",
    "lockfile check": "git diff --exit-code -- '*.lock'",
    "runner tests": "npm test --prefix runner",
}


def check_text(text: str) -> list[str]:
    normalized = text.replace("\r\n", "\n")
    return [f"missing required CI command for {name}: {command}" for name, command in REQUIRED.items() if command not in normalized]


def check(root: Path) -> list[str]:
    return check_text((root / ".github/workflows/ci.yml").read_text(encoding="utf-8"))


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
    print(f"PASS: CI workflow contains all {len(REQUIRED)} required format/analyze/test/version checks")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
