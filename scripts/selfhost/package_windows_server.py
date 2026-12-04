"""Create a Windows x64 foreground server bundle from the four compiled PE files."""

import argparse
import hashlib
from pathlib import Path
import re
import struct
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

BINARIES = tuple(f"p2wlan-{name}.exe" for name in ("control", "relay", "config", "db"))
ARCHIVE_NAME = "p2wlan-server-windows-amd64.zip"
REPO_ROOT = Path(__file__).resolve().parents[2]


def read_amd64_pe(path):
    data = path.read_bytes()
    if len(data) < 64 or data[:2] != b"MZ":
        raise ValueError(f"{path.name}: expected a Windows PE binary")
    offset = struct.unpack_from("<I", data, 60)[0]
    signature = b"PE\x00\x00\x64\x86"
    if offset < 64 or data[offset:offset + len(signature)] != signature:
        raise ValueError(f"{path.name}: expected an AMD64 Windows PE binary")
    return data


def package(bin_dir, output_dir, source_sha, version):
    if re.fullmatch(r"[0-9a-f]{40}", source_sha) is None:
        raise ValueError("source SHA must be a full lowercase Git commit ID")
    if version != f"server-dev-{source_sha}":
        raise ValueError("Windows candidate version must match the source SHA")

    payload = {name: read_amd64_pe(bin_dir / name) for name in BINARIES}
    payload["run-native.ps1"] = (REPO_ROOT / "scripts/selfhost/run-native.ps1").read_bytes()
    payload["README.md"] = (REPO_ROOT / "docs/guides/windows-server.md").read_bytes()
    payload["LICENSE"] = (REPO_ROOT / "LICENSE").read_bytes()
    metadata = f"version={version}\ncommit={source_sha}\nos=windows\narch=amd64\n"
    payload["BUILD-METADATA.txt"] = metadata.encode("ascii")
    payload["SHA256SUMS"] = "".join(
        f"{hashlib.sha256(data).hexdigest()}  {name}\n" for name, data in payload.items()
    ).encode("ascii")

    output_dir.mkdir(parents=True, exist_ok=True)
    archive = output_dir / ARCHIVE_NAME
    with ZipFile(archive, "x", compression=ZIP_DEFLATED) as bundle:
        for name, data in payload.items():
            entry = ZipInfo(name)
            entry.compress_type = ZIP_DEFLATED
            entry.external_attr = (0o100755 if name.endswith(".exe") else 0o100644) << 16
            bundle.writestr(entry, data)
    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    archive.with_suffix(".zip.sha256").write_text(f"{digest}  {ARCHIVE_NAME}\n", encoding="ascii", newline="\n")
    return archive


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bin-dir", required=True, type=Path)
    parser.add_argument("--output-dir", required=True, type=Path)
    parser.add_argument("--source-sha", required=True)
    parser.add_argument("--version", required=True)
    args = parser.parse_args()
    try:
        print(package(args.bin_dir, args.output_dir, args.source_sha, args.version))
    except (OSError, ValueError) as err:
        parser.error(str(err))


if __name__ == "__main__":
    main()
