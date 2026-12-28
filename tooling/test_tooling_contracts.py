from __future__ import annotations

import tempfile
import unittest
from pathlib import Path

import check_ci_contract
import check_version_consistency


ROOT = Path(__file__).resolve().parents[1]


class VersionConsistencyTests(unittest.TestCase):
    def _write_repo(self, root: Path, pubspec_version: str, config_version: str, gradle: str | None = None) -> None:
        (root / "app/lib/core").mkdir(parents=True)
        (root / "app/android/app").mkdir(parents=True)
        (root / "app/pubspec.yaml").write_text(f"name: st_go\nversion: {pubspec_version}\n", encoding="utf-8")
        (root / "app/lib/core/config.dart").write_text(
            f"const String kAppVersion = '{config_version}';\n", encoding="utf-8"
        )
        (root / "app/android/app/build.gradle.kts").write_text(
            gradle
            if gradle is not None
            else "versionCode = flutter.versionCode\nversionName = flutter.versionName\n",
            encoding="utf-8",
        )

    def test_repository_version_is_consistent(self) -> None:
        self.assertEqual([], check_version_consistency.check(ROOT))

    def test_mismatched_config_version_is_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._write_repo(root, "1.2.3+45", "1.2.3+46")
            errors = check_version_consistency.check(root)
        self.assertTrue(any("mismatch" in error for error in errors), errors)

    def test_malformed_version_is_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._write_repo(root, "1.2", "1.2")
            errors = check_version_consistency.check(root)
        self.assertTrue(any("malformed" in error for error in errors), errors)

    def test_hardcoded_android_version_is_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._write_repo(root, "1.2.3+45", "1.2.3+45", gradle="versionCode = 123\nversionName = '1.2.3'\n")
            errors = check_version_consistency.check(root)
        self.assertEqual(2, len(errors), errors)


class CiContractTests(unittest.TestCase):
    def test_repository_workflow_runs_every_package(self) -> None:
        self.assertEqual([], check_ci_contract.check(ROOT))

    def test_missing_render_test_is_detected(self) -> None:
        text = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        broken = text.replace("(cd packages/st_render_assets && dart test)", "")
        errors = check_ci_contract.check_text(broken)
        self.assertTrue(any("render tests" in error for error in errors), errors)

    def test_missing_render_analyze_is_detected(self) -> None:
        text = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        broken = text.replace("(cd packages/st_render_assets && dart analyze)", "")
        errors = check_ci_contract.check_text(broken)
        self.assertTrue(any("render analyze" in error for error in errors), errors)

    def test_workflow_runs_on_linux_and_windows_with_cross_platform_python(self) -> None:
        text = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        self.assertIn("ubuntu-latest", text)
        self.assertIn("windows-latest", text)
        self.assertIn("runs-on: ${{ matrix.os }}", text)
        self.assertIn("shell: bash", text)
        self.assertIn("actions/setup-python@v5", text)
        self.assertIn("PUB_HOSTED_URL: https://pub.dev", text)
        self.assertIn("if: runner.os == 'Linux'", text)
        self.assertIn("python tooling/check_version_consistency.py", text)

    def test_missing_lockfile_check_is_detected(self) -> None:
        text = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        broken = text.replace("git diff --exit-code -- '*.lock'", "")
        errors = check_ci_contract.check_text(broken)
        self.assertTrue(any("lockfile check" in error for error in errors), errors)

    def test_missing_runner_tests_is_detected(self) -> None:
        text = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        broken = text.replace("npm test --prefix runner", "")
        errors = check_ci_contract.check_text(broken)
        self.assertTrue(any("runner tests" in error for error in errors), errors)


if __name__ == "__main__":
    unittest.main()
