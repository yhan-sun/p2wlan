#!/usr/bin/env python3
"""Check source-size budgets; this is not a proof of runtime correctness."""

from __future__ import annotations

import argparse
import os
import stat
import subprocess
import sys
from pathlib import Path
from typing import Mapping

ROOT = Path(__file__).resolve().parents[2]
RUST_PRODUCTION_MAX_BYTES = 96 * 1024
RUST_TEST_MAX_BYTES = 192 * 1024
# No file is currently above the shared budgets. The mechanism is kept:
# a file that needs a temporary ceiling is listed here, and the entry must
# be deleted as soon as the file falls back to the shared budget.
LEGACY_RUST_BYTE_CEILINGS: dict[str, int] = {}


def source_size(data: bytes) -> int:
    try:
        data.decode("utf-8")
    except UnicodeDecodeError as error:
        raise ValueError(f"invalid UTF-8 in Rust source: {error}") from error
    return len(data.replace(b"\r\n", b"\n"))


def is_rust_test(relative: str) -> bool:
    path = Path(relative)
    return "tests" in path.parts or path.name == "tests.rs" or path.name.startswith("test_")


_JUNCTION_REPARSE_TAGS = (0xA0000003, 0xA000000C)


def _is_link(path: Path) -> bool:
    if path.is_symlink():
        return True
    is_junction = getattr(path, "is_junction", None)
    if is_junction is not None:
        try:
            return bool(is_junction())
        except OSError:
            return False
    if os.name != "nt":
        return False
    try:
        metadata = os.lstat(path)
    except OSError:
        return False
    tag = getattr(metadata, "st_reparse_tag", None)
    if tag is not None:
        return tag in _JUNCTION_REPARSE_TAGS
    attributes = getattr(metadata, "st_file_attributes", 0)
    return bool(attributes & getattr(stat, "FILE_ATTRIBUTE_REPARSE_POINT", 0))


def _checked_source_path(root: Path, relative: str) -> Path:
    relative_path = Path(relative)
    if relative_path.is_absolute() or ".." in relative_path.parts:
        raise ValueError(f"{relative}: Rust source path escapes the repository")
    current = root
    for part in relative_path.parts:
        current = current / part
        if _is_link(current):
            raise ValueError(f"{relative}: Rust source path traverses symlink component {part}")
    return root / relative_path


def tracked_sizes(root: Path) -> dict[str, int]:
    # --stage reports the index mode explicitly. On Windows checkouts with
    # core.symlinks=false, a mode 120000 entry is materialized as a regular
    # file containing the link target, so the working tree alone cannot
    # distinguish it from a real source file.
    result = subprocess.run(
        ["git", "ls-files", "--stage", "-z"], cwd=root, check=True, capture_output=True
    )
    sizes = {}
    for record in result.stdout.split(b"\0"):
        if not record:
            continue
        metadata, raw_path = record.split(b"\t", 1)
        mode, _, stage = metadata.split()
        relative = os.fsdecode(raw_path)
        if Path(relative).suffix != ".rs":
            continue
        if stage != b"0":
            continue
        if mode == b"120000":
            raise ValueError(
                f"{relative}: Rust source path is a symlink in the Git index"
            )
        if mode not in (b"100644", b"100755"):
            continue
        path = _checked_source_path(root, relative)
        if path.is_file():
            try:
                sizes[relative] = source_size(path.read_bytes())
            except ValueError as error:
                raise ValueError(f"{relative}: {error}") from error
    return sizes


def base_sizes(root: Path, ref: str) -> dict[str, int]:
    commit = subprocess.run(
        ["git", "rev-parse", "--verify", "--end-of-options", f"{ref}^{{commit}}"],
        cwd=root, check=True, capture_output=True, text=True,
    ).stdout.strip()
    if not LEGACY_RUST_BYTE_CEILINGS:
        return {}
    result = subprocess.run(
        ["git", "ls-tree", "-r", "-l", "-z", commit, "--", *LEGACY_RUST_BYTE_CEILINGS],
        cwd=root, check=True, capture_output=True,
    )
    sizes = {}
    for record in result.stdout.split(b"\0"):
        if not record:
            continue
        metadata, relative = record.split(b"\t", 1)
        mode, kind, blob, _ = metadata.split()
        if kind != b"blob" or mode not in (b"100644", b"100755"):
            continue
        path = os.fsdecode(relative)
        content = subprocess.run(
            ["git", "cat-file", "blob", blob.decode("ascii")],
            cwd=root, check=True, capture_output=True,
        ).stdout
        try:
            sizes[path] = source_size(content)
        except ValueError as error:
            raise ValueError(f"{path}: {error}") from error
    return sizes


def validate_sizes(
    sizes: Mapping[str, int],
    legacy: Mapping[str, int],
    baseline: Mapping[str, int] | None = None,
) -> list[str]:
    errors = []
    for relative, size in sorted(sizes.items()):
        budget = RUST_TEST_MAX_BYTES if is_rust_test(relative) else RUST_PRODUCTION_MAX_BYTES
        ceiling = legacy.get(relative, budget)
        if relative in legacy:
            if size <= budget:
                errors.append(f"{relative}: remove the obsolete legacy exception (now within {budget} bytes)")
            if baseline is not None:
                if relative not in baseline:
                    errors.append(f"{relative}: a new legacy exception has no file in the base revision")
                else:
                    ceiling = min(ceiling, baseline[relative])
        if size > ceiling:
            errors.append(f"{relative}: {size} bytes exceeds {ceiling}; split responsibilities instead of raising the budget")
    for relative in sorted(legacy.keys() - sizes.keys()):
        errors.append(f"{relative}: legacy file is missing; remove the obsolete exception")
    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-ref", default=os.environ.get("P2WLAN_QUALITY_BASE") or None)
    args = parser.parse_args(argv)
    ref = args.base_ref
    if ref == "0" * 40:
        ref = None
    try:
        sizes = tracked_sizes(ROOT)
        baseline = base_sizes(ROOT, ref) if ref else None
        errors = validate_sizes(sizes, LEGACY_RUST_BYTE_CEILINGS, baseline)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"FAIL code health policy: cannot inspect the repository: {error}", file=sys.stderr)
        return 1
    if errors:
        print("FAIL code health policy")
        for error in errors:
            print(f"- {error}")
        return 1
    comparison = "base-relative ratchet" if baseline is not None else "static ceilings"
    print(f"PASS code health policy ({len(sizes)} Rust files; {len(LEGACY_RUST_BYTE_CEILINGS)} legacy exceptions; {comparison})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
