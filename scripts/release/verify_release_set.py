#!/usr/bin/env python3
"""Validate the complete client release set and write its identity manifest."""

from __future__ import annotations

import argparse
import hashlib
import json
import re
from pathlib import Path
from typing import Any

from client_update import sign_verified_set
from release_assets import PAYLOADS, PRIMARY
from verify_release_identity import flutter_version

EXPECTED = PAYLOADS


def digest(path: Path) -> str:
    hasher = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            hasher.update(chunk)
    return hasher.hexdigest()


def reject_duplicate_json_keys(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    value: dict[str, Any] = {}
    for key, item in pairs:
        if key in value:
            raise ValueError(f"duplicate JSON key: {key}")
        value[key] = item
    return value


def read_metadata(path: Path, errors: list[str]) -> dict[str, Any] | None:
    try:
        raw = path.read_bytes()
        text = raw.decode("utf-8")
    except (OSError, UnicodeError):
        errors.append(f"invalid artifact metadata {path.name}")
        return None
    try:
        value = json.loads(text, object_pairs_hook=reject_duplicate_json_keys)
    except (json.JSONDecodeError, ValueError) as exc:
        errors.append(f"invalid artifact metadata {path.name}: {exc}")
        return None
    if not isinstance(value, dict):
        errors.append(f"artifact metadata root must be an object: {path.name}")
        return None
    return value


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--directory", type=Path, required=True)
    parser.add_argument("--source-sha", required=True)
    parser.add_argument("--tag", required=True)
    parser.add_argument("--sign-client-update-if-configured", action="store_true")
    args = parser.parse_args()

    errors: list[str] = []
    if not re.fullmatch(r"[0-9a-f]{40}", args.source_sha):
        errors.append("source SHA must be a full lowercase Git commit")
    if not re.fullmatch(r"v[A-Za-z0-9._-]+", args.tag):
        errors.append("tag must be a client release tag")

    files: dict[str, dict[str, int | str]] = {}
    for name in EXPECTED:
        path = args.directory / name
        if path.is_symlink() or not path.is_file():
            errors.append(f"missing release asset: {name}")
            continue
        files[name] = {"bytes": path.stat().st_size, "sha256": digest(path)}

    for checksum_name in (
        "p2wlan-linux-arm64-cli.tar.gz.sha256",
        "p2wlan-linux-x64-cli.tar.gz.sha256",
    ):
        checksum = args.directory / checksum_name
        if checksum_name not in files:
            continue
        target = checksum_name.removesuffix(".sha256")
        try:
            raw = checksum.read_bytes()
            text = raw.decode("utf-8")
        except (OSError, UnicodeError):
            errors.append(f"invalid checksum record: {checksum_name}")
            continue
        lines = text.splitlines()
        if len(lines) != 1:
            errors.append(f"invalid checksum record: {checksum_name}")
            continue
        match = re.fullmatch(r"([0-9a-f]{64}) [ *]" + re.escape(target), lines[0])
        if match is None:
            errors.append(f"invalid checksum record: {checksum_name}")
        elif target not in files:
            errors.append(f"checksum target is missing: {target}")
        elif match.group(1) != digest(args.directory / target):
            errors.append(f"checksum mismatch: {checksum_name}")

    for name, (platform, arch) in PRIMARY.items():
        artifact = args.directory / name
        metadata_path = args.directory / f"{name}.metadata.json"
        if name not in files:
            continue
        if metadata_path.is_symlink() or not metadata_path.is_file():
            errors.append(f"missing artifact metadata: {metadata_path.name}")
            continue
        metadata = read_metadata(metadata_path, errors)
        if metadata is None:
            continue
        expected_values = {
            "schema_version": 1,
            "artifact": name,
            "source_sha": args.source_sha,
            "tag": args.tag,
            "platform": platform,
            "arch": arch,
            "bytes": artifact.stat().st_size,
            "sha256": digest(artifact),
        }
        for key, expected in expected_values.items():
            if metadata.get(key) != expected:
                errors.append(
                    f"artifact metadata mismatch {metadata_path.name}: {key}={metadata.get(key)!r} expected={expected!r}"
                )
        identity = metadata.get("identity")
        if not isinstance(identity, str) or not identity or not re.fullmatch(r"[A-Za-z0-9._-]+", identity):
            errors.append(f"artifact metadata has invalid identity: {metadata_path.name}")
        if name in files and isinstance(identity, str) and identity:
            files[name].update({"platform": platform, "arch": arch, "identity": identity})

    if errors:
        print("FAIL release set")
        for error in errors:
            print(f"- {error}")
        return 1

    output = args.directory / "RELEASE-MANIFEST.json"
    if output.is_symlink():
        print("FAIL release set: manifest output must not be a symlink")
        return 1
    if args.sign_client_update_if_configured:
        try:
            sign_verified_set(args.directory, args.tag, files, flutter_version())
        except (OSError, ValueError) as exc:
            print(f"FAIL release set: {exc}")
            return 1

    manifest = {
        "schema_version": 3,
        "tag": args.tag,
        "source_sha": args.source_sha,
        "files": files,
    }
    output.write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(f"PASS release set ({len(files)} public assets); manifest={output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
