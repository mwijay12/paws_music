#!/usr/bin/env python3
"""Verify OTA manifest parity against the built release APK when versions match."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import sys
from typing import Sequence

_HASH_CHUNK_SIZE = 1024 * 1024


class OtaParityError(ValueError):
    """Raised when manifest/APK inputs are missing, malformed, or invalid."""


def normalize_version(raw: str) -> str:
    """Normalize a tag or version string by stripping leading 'v' and '+build' suffix."""
    value = raw.strip()
    if value.startswith(("v", "V")):
        value = value[1:]
    if "+" in value:
        value = value.split("+", 1)[0]
    return value.strip()


def compute_sha256(file_path: Path) -> str:
    """Compute the lowercase hexadecimal SHA-256 digest of a file."""
    digest = hashlib.sha256()
    with file_path.open("rb") as handle:
        while True:
            chunk = handle.read(_HASH_CHUNK_SIZE)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest().lower()


def load_manifest(manifest_path: Path) -> dict[str, object]:
    """Read, parse, and validate required fields from an OTA manifest JSON file."""
    if not manifest_path.exists() or not manifest_path.is_file():
        raise OtaParityError(f"Manifest file not found: {manifest_path}")

    try:
        raw_text = manifest_path.read_text(encoding="utf-8")
    except OSError as exc:
        raise OtaParityError(f"Failed to read manifest file {manifest_path}: {exc}") from exc

    try:
        payload = json.loads(raw_text)
    except json.JSONDecodeError as exc:
        raise OtaParityError(f"Invalid JSON in manifest {manifest_path}: {exc}") from exc

    if not isinstance(payload, dict):
        raise OtaParityError(f"Manifest root must be a JSON object: {manifest_path}")

    version_name = payload.get("versionName")
    if not isinstance(version_name, str) or not normalize_version(version_name):
        raise OtaParityError("Manifest missing valid non-empty string field 'versionName'")

    sha256_value = payload.get("sha256")
    if not isinstance(sha256_value, str):
        raise OtaParityError("Manifest missing valid string field 'sha256'")
    sha256_clean = sha256_value.strip().lower()
    if len(sha256_clean) != 64 or any(ch not in "0123456789abcdef" for ch in sha256_clean):
        raise OtaParityError(
            f"Manifest field 'sha256' must be a 64-character hex digest, got {sha256_value!r}"
        )

    file_size = payload.get("fileSize")
    if isinstance(file_size, bool) or not isinstance(file_size, int) or file_size < 0:
        raise OtaParityError(
            f"Manifest missing valid non-negative integer field 'fileSize', got {file_size!r}"
        )

    return {
        "versionName": version_name.strip(),
        "sha256": sha256_clean,
        "fileSize": file_size,
    }


def check_parity(
    manifest_path: Path,
    apk_path: Path,
    tag: str,
) -> tuple[bool, str, str]:
    """Compare manifest metadata against APK when manifest version matches tag.

    Returns (passed, stream, message) where stream is 'stdout' or 'stderr'.
    """
    normalized_tag = normalize_version(tag)
    if not normalized_tag:
        raise OtaParityError(f"Invalid empty --tag value: {tag!r}")

    if not apk_path.exists() or not apk_path.is_file():
        raise OtaParityError(f"APK file not found: {apk_path}")

    manifest = load_manifest(manifest_path)
    manifest_version = str(manifest["versionName"])
    normalized_manifest = normalize_version(manifest_version)

    if normalized_manifest != normalized_tag:
        return (
            True,
            "stdout",
            (
                f"WARNING: OTA manifest targets version '{manifest_version}' "
                f"(normalized '{normalized_manifest}'), which differs from built tag "
                f"'{tag}' (normalized '{normalized_tag}'). Skipping strict hash/size "
                "parity check. Remember to re-sign update/manifest.json offline from "
                "the CI release APK after publishing this release."
            ),
        )

    expected_size = int(manifest["fileSize"])
    expected_sha256 = str(manifest["sha256"])

    actual_size = apk_path.stat().st_size
    actual_sha256 = compute_sha256(apk_path)

    mismatches: list[str] = []
    if actual_size != expected_size:
        mismatches.append(
            f"fileSize mismatch: expected {expected_size} bytes, actual {actual_size} bytes"
        )
    if actual_sha256 != expected_sha256:
        mismatches.append(
            f"sha256 mismatch: expected {expected_sha256}, actual {actual_sha256}"
        )

    if mismatches:
        details = "\n  - ".join(mismatches)
        return (
            False,
            "stderr",
            (
                f"FAIL: OTA manifest parity check failed for version '{normalized_tag}' "
                f"({apk_path}):\n  - {details}"
            ),
        )

    return (
        True,
        "stdout",
        (
            f"PASS: OTA manifest parity verified for version '{normalized_tag}' "
            f"(fileSize={actual_size} bytes, sha256={actual_sha256})."
        ),
    )


def build_parser() -> argparse.ArgumentParser:
    """Build the CLI argument parser."""
    parser = argparse.ArgumentParser(
        description=(
            "Check byte-size and SHA-256 parity between update/manifest.json and "
            "the built release APK when manifest versionName matches --tag."
        )
    )
    parser.add_argument(
        "--manifest",
        required=True,
        help="Path to the OTA manifest JSON file (e.g. update/manifest.json).",
    )
    parser.add_argument(
        "--apk",
        required=True,
        help="Path to the built universal release APK.",
    )
    parser.add_argument(
        "--tag",
        required=True,
        help="Release tag or version being built (e.g. v2.0.4 or 2.0.4+4025).",
    )
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    """CLI entrypoint returning 0 on pass/warning and 1 on error/mismatch."""
    args = build_parser().parse_args(argv)
    try:
        passed, stream_name, message = check_parity(
            manifest_path=Path(args.manifest),
            apk_path=Path(args.apk),
            tag=args.tag,
        )
    except (OtaParityError, OSError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    target_stream = sys.stdout if stream_name == "stdout" else sys.stderr
    print(message, file=target_stream)
    return 0 if passed else 1


if __name__ == "__main__":
    raise SystemExit(main())
