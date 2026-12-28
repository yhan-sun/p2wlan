#!/usr/bin/env python3
"""Find a persistent fnOS deployment directory without writing to the NAS."""

import argparse
import re
import stat
import sys
from pathlib import Path


_MOUNT_ESCAPES = re.compile(r"\\(040|011|012|134)")
_MOUNT_CHARS = {"040": " ", "011": "\t", "012": "\n", "134": "\\"}
_DATA_FILESYSTEMS = {"ext4", "btrfs", "zfs"}
_DIRECTORY_NAME = re.compile(r"[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}")


def mount_points(mountinfo: str) -> dict[Path, str]:
    result = {}
    for line in mountinfo.splitlines():
        mount, sep, filesystem = line.partition(" - ")
        fields, fs_fields = mount.split(), filesystem.split()
        if sep and len(fields) >= 6 and fs_fields:
            path = Path(_MOUNT_ESCAPES.sub(lambda m: _MOUNT_CHARS[m[1]], fields[4]))
            result[path] = fs_fields[0]
    return result


def deployment_path(volume: Path, name: str, mounts: dict[Path, str]) -> Path:
    if not volume.is_absolute():
        raise ValueError("pass an absolute storage-volume mount path")
    if not _DIRECTORY_NAME.fullmatch(name):
        raise ValueError("choose a single directory name (letters, numbers, dot, underscore or hyphen)")
    root = volume.resolve(strict=True)
    if root == Path("/") or root not in mounts or not root.is_dir():
        raise ValueError("storage volume is not mounted; do not deploy onto the system disk")
    if mounts[root] not in _DATA_FILESYSTEMS:
        raise ValueError("choose a fnOS ext4, Btrfs or ZFS storage volume")
    target = root / name
    if target in mounts:
        raise ValueError("deployment directory is a separate mount; use its mount point explicitly")
    # Only a missing target is safe to create. Path predicates can suppress
    # permission errors, so inspect the entry directly without following links.
    try:
        mode = target.lstat().st_mode
    except FileNotFoundError:
        return target
    if not stat.S_ISDIR(mode):
        raise ValueError("deployment directory must not be a symlink or regular file")
    return target


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("volume", type=Path, help="existing fnOS storage-volume mount point")
    parser.add_argument("--name", default="p2wlan", help="directory name inside the volume")
    options = parser.parse_args()
    try:
        mounts = mount_points(Path("/proc/self/mountinfo").read_text(encoding="utf-8"))
        print(deployment_path(options.volume, options.name, mounts))
    except (OSError, ValueError, RuntimeError) as error:
        print(f"fnOS volume check failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
