#!/usr/bin/env python3
"""Unit tests for scripts/ci/check_ota_manifest_parity.py."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import check_ota_manifest_parity  # noqa: E402


SCRIPT_PATH = Path(__file__).resolve().parent / "check_ota_manifest_parity.py"


class CheckOtaManifestParityTests(unittest.TestCase):
    """Covers exact match, mismatches, version drift warning, and invalid inputs."""

    def _write_apk(self, directory: Path, content: bytes = b"fake-apk-bytes") -> tuple[Path, int, str]:
        apk = directory / "app-release.apk"
        apk.write_bytes(content)
        return apk, len(content), hashlib.sha256(content).hexdigest().lower()

    def _write_manifest(self, directory: Path, payload: object, name: str = "manifest.json") -> Path:
        manifest = directory / name
        if isinstance(payload, str):
            manifest.write_text(payload, encoding="utf-8")
        else:
            manifest.write_text(json.dumps(payload), encoding="utf-8")
        return manifest

    def _run_cli(self, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, str(SCRIPT_PATH), *args],
            capture_output=True,
            text=True,
            check=False,
        )

    def test_exact_match_passes_with_normalized_tag_and_uppercase_sha256(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            apk, size, sha256 = self._write_apk(tmp_dir, b"release-apk-payload-204")
            manifest = self._write_manifest(
                tmp_dir,
                {
                    "versionName": "2.0.4",
                    "fileSize": size,
                    "sha256": sha256.upper(),
                },
            )

            proc = self._run_cli(
                "--manifest",
                str(manifest),
                "--apk",
                str(apk),
                "--tag",
                "v2.0.4+4025",
            )

            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertIn("PASS: OTA manifest parity verified for version '2.0.4'", proc.stdout)
            self.assertIn(f"fileSize={size} bytes", proc.stdout)
            self.assertIn(f"sha256={sha256}", proc.stdout)

    def test_size_mismatch_fails_and_prints_expected_and_actual(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            apk, size, sha256 = self._write_apk(tmp_dir, b"0123456789")
            manifest = self._write_manifest(
                tmp_dir,
                {
                    "versionName": "2.0.4",
                    "fileSize": size + 100,
                    "sha256": sha256,
                },
            )

            proc = self._run_cli(
                "--manifest",
                str(manifest),
                "--apk",
                str(apk),
                "--tag",
                "v2.0.4",
            )

            self.assertEqual(proc.returncode, 1)
            self.assertIn("fileSize mismatch", proc.stderr)
            self.assertIn(str(size + 100), proc.stderr)
            self.assertIn(str(size), proc.stderr)

    def test_sha256_mismatch_fails_and_prints_expected_and_actual(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            apk, size, sha256 = self._write_apk(tmp_dir, b"actual-apk-content")
            wrong_sha = "0" * 64
            manifest = self._write_manifest(
                tmp_dir,
                {
                    "versionName": "v2.0.4",
                    "fileSize": size,
                    "sha256": wrong_sha,
                },
            )

            proc = self._run_cli(
                "--manifest",
                str(manifest),
                "--apk",
                str(apk),
                "--tag",
                "2.0.4",
            )

            self.assertEqual(proc.returncode, 1)
            self.assertIn("sha256 mismatch", proc.stderr)
            self.assertIn(wrong_sha, proc.stderr)
            self.assertIn(sha256, proc.stderr)

    def test_older_manifest_version_passes_with_warning(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            apk, _, _ = self._write_apk(tmp_dir, b"new-release-bytes")
            manifest = self._write_manifest(
                tmp_dir,
                {
                    "versionName": "2.0.3",
                    "fileSize": 1,
                    "sha256": "a" * 64,
                },
            )

            proc = self._run_cli(
                "--manifest",
                str(manifest),
                "--apk",
                str(apk),
                "--tag",
                "v2.0.4",
            )

            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertIn("WARNING:", proc.stdout)
            self.assertIn("re-sign update/manifest.json", proc.stdout)

    def test_missing_files_fail(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            apk, size, sha256 = self._write_apk(tmp_dir)
            manifest = self._write_manifest(
                tmp_dir,
                {"versionName": "2.0.4", "fileSize": size, "sha256": sha256},
            )

            missing_manifest = self._run_cli(
                "--manifest",
                str(tmp_dir / "missing.json"),
                "--apk",
                str(apk),
                "--tag",
                "v2.0.4",
            )
            missing_apk = self._run_cli(
                "--manifest",
                str(manifest),
                "--apk",
                str(tmp_dir / "missing.apk"),
                "--tag",
                "v2.0.4",
            )

            self.assertEqual(missing_manifest.returncode, 1)
            self.assertIn("Manifest file not found", missing_manifest.stderr)
            self.assertEqual(missing_apk.returncode, 1)
            self.assertIn("APK file not found", missing_apk.stderr)

    def test_invalid_json_and_missing_required_fields_fail(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            apk, size, sha256 = self._write_apk(tmp_dir)
            bad_json = self._write_manifest(tmp_dir, "{not-valid-json", "bad.json")
            missing_field = self._write_manifest(
                tmp_dir,
                {"versionName": "2.0.4", "fileSize": size},
                "missing_sha.json",
            )
            bad_size = self._write_manifest(
                tmp_dir,
                {"versionName": "2.0.4", "fileSize": True, "sha256": sha256},
                "bad_size.json",
            )

            self.assertEqual(
                self._run_cli("--manifest", str(bad_json), "--apk", str(apk), "--tag", "v2.0.4").returncode,
                1,
            )
            self.assertEqual(
                self._run_cli("--manifest", str(missing_field), "--apk", str(apk), "--tag", "v2.0.4").returncode,
                1,
            )
            with self.assertRaises(check_ota_manifest_parity.OtaParityError):
                check_ota_manifest_parity.check_parity(bad_size, apk, "v2.0.4")

    def test_normalize_version_helper(self) -> None:
        self.assertEqual(check_ota_manifest_parity.normalize_version("v2.0.4+4025"), "2.0.4")
        self.assertEqual(check_ota_manifest_parity.normalize_version("V2.0.4"), "2.0.4")
        self.assertEqual(check_ota_manifest_parity.normalize_version(" 2.0.3+24 "), "2.0.3")


if __name__ == "__main__":
    unittest.main()
