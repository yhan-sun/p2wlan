#!/usr/bin/env python3
"""Create version-scoped R2 objects conditionally, never overwrite existing payloads."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess

from prepare_distribution import MAX_ASSET, NAME, TAG


def hashes(path):
    sha = hashlib.sha256()
    md5 = hashlib.md5(usedforsecurity=False)  # S3 transfer integrity only; never a trust root.
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            sha.update(chunk)
            md5.update(chunk)
    return sha.hexdigest(), base64.b64encode(md5.digest()).decode("ascii")


class Bucket:
    def __init__(self, account, bucket):
        if not re.fullmatch(r"[a-f0-9]{32}", account) or not re.fullmatch(r"[a-z0-9][a-z0-9-]{1,61}[a-z0-9]", bucket):
            raise ValueError("valid R2 account and bucket required")
        self.command = ["aws", "s3api", "--endpoint-url", f"https://{account}.r2.cloudflarestorage.com",
                        "--no-cli-pager", "--output", "json"]
        self.bucket = bucket

    def request(self, operation, key, *args):
        env = dict(os.environ, AWS_REQUEST_CHECKSUM_CALCULATION="when_required",
                   AWS_RESPONSE_CHECKSUM_VALIDATION="when_required")
        result = subprocess.run([*self.command, operation, "--bucket", self.bucket, "--key", key, *args],
                                capture_output=True, check=False, timeout=900, env=env)
        return json.loads(result.stdout or b"{}") if result.returncode == 0 else None

    @staticmethod
    def check(head, size, digest):
        if (head is None or head.get("ContentLength") != size
                or head.get("Metadata", {}).get("p2wlan-sha256") != digest):
            raise ValueError("existing R2 object identity is different or unverified; refusing overwrite")

    def create(self, key, path):
        size = path.stat().st_size
        if path.is_symlink() or not path.is_file() or not 0 < size <= MAX_ASSET:
            raise ValueError("invalid staged asset")
        digest, checksum = hashes(path)
        head = self.request("head-object", key)
        if head is not None:
            self.check(head, size, digest)
            return
        # Atomic condition applies even if HEAD failed, the provider was slow,
        # or a concurrent writer created the object in between.
        self.request("put-object", key, "--body", str(path), "--if-none-match", "*",
                     "--content-type", "application/octet-stream", "--content-md5", checksum,
                     "--metadata", "p2wlan-sha256=" + digest)
        # A lost response or rejected condition is safe only when the actual
        # object now has precisely the expected identity; otherwise fail closed.
        self.check(self.request("head-object", key), size, digest)


def upload(directory, account, bucket):
    target = Bucket(account, bucket)
    for subdir in ("bootstrap", "releases"):
        root = directory / subdir
        if not root.is_dir() or root.is_symlink():
            raise ValueError("missing staged mirror directory")
        files = []
        for path in root.rglob("*"):
            if path.is_symlink():
                raise ValueError("unsafe symlink in staged mirror")
            if path.is_dir():
                continue
            key = path.relative_to(directory).as_posix()
            parts = key.split("/")
            valid = bool(len(parts) == 3 and subdir == "bootstrap" and re.fullmatch(r"[a-f0-9]{40}", parts[1]) and parts[2] == "bootstrap-server.sh")
            valid |= bool(len(parts) == 4 and subdir == "releases" and parts[1] == "download" and TAG.fullmatch(parts[2]) and NAME.fullmatch(parts[3]))
            if not valid:
                raise ValueError("unexpected staged mirror object path")
            files.append((key, path))
        if not files:
            raise ValueError("empty staged mirror directory")
        for key, path in sorted(files):
            target.create(key, path)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", type=Path, required=True)
    args = parser.parse_args()
    upload(args.directory, os.environ.get("R2_ACCOUNT", ""), os.environ.get("R2_BUCKET", ""))


if __name__ == "__main__":
    main()
