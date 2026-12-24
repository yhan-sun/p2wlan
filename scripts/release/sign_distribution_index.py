#!/usr/bin/env python3
"""Sign exact staged distribution index bytes using a separate Ed25519 identity."""
import argparse
import base64
import datetime as dt
import json
import os
from pathlib import Path
import subprocess
import tempfile

PRIVATE = "P2WLAN_DISTRIBUTION_SIGNING_PRIVATE_KEY"
PUBLIC = "P2WLAN_DISTRIBUTION_PUBLIC_KEY"
PREFIX = bytes.fromhex("302a300506032b6570032100")
MAX_INDEX = 256 * 1024


def decode(value):
    try:
        raw = base64.b64decode(value, validate=True)
    except ValueError:
        raise ValueError("invalid distribution key base64") from None
    if base64.b64encode(raw).decode("ascii") != value:
        raise ValueError("noncanonical distribution key base64")
    return raw


def openssl(*args, key=b""):
    # Do not put private material in arguments, on disk, in inherited env or logs.
    try:
        return subprocess.run(["openssl", *args], input=key, capture_output=True,
                              env={"PATH": os.environ["PATH"]}, check=True, timeout=15).stdout
    except (OSError, subprocess.SubprocessError):
        raise ValueError("distribution Ed25519 operation failed; check OpenSSL 3+ and keys") from None


def check_index(path, repo, now=None):
    if not path.is_file() or path.is_symlink() or not 0 < path.stat().st_size <= MAX_INDEX:
        raise ValueError("invalid staged distribution index")
    data = json.loads(path.read_bytes())
    if data.get("schema") != 1 or data.get("repository") != repo:
        raise ValueError("invalid distribution index identity")
    generated = data.get("generated_at", "")
    if not isinstance(generated, str) or not generated.endswith("Z"):
        raise ValueError("distribution index requires a UTC generation timestamp")
    stamp = dt.datetime.fromisoformat(generated.replace("Z", "+00:00"))
    now = now or dt.datetime.now(dt.timezone.utc)
    age = now - stamp
    if not -dt.timedelta(minutes=5) <= age <= dt.timedelta(hours=24):
        raise ValueError("staged distribution index is expired or future-dated")


def sign(path, repo, private, public):
    check_index(path, repo)
    signature_path = path.with_name(path.name + ".sig")
    if signature_path.exists() or signature_path.is_symlink():
        raise ValueError("staged signature already exists")
    if not private or not public:
        raise ValueError("explicit mirror signing requires both distribution keys")
    key, raw = decode(private), decode(public)
    if not key.startswith(b"-----BEGIN PRIVATE KEY-----") or len(raw) != 32 or not any(raw):
        raise ValueError("distribution signing requires unencrypted Ed25519 PKCS#8 and nonzero raw public key")
    derived = openssl("pkey", "-pubout", "-outform", "DER", "-passin", "pass:", key=key)
    if derived != PREFIX + raw:
        raise ValueError("distribution keys do not match or are not Ed25519")
    signature = openssl("pkeyutl", "-rawin", "-sign", "-inkey", "/dev/stdin", "-passin", "pass:",
                        "-in", str(path), key=key)
    if len(signature) != 64:
        raise ValueError("invalid Ed25519 signature length")
    with tempfile.TemporaryDirectory() as tmp:
        pub, sig = Path(tmp) / "key.der", Path(tmp) / "signature"
        pub.write_bytes(PREFIX + raw)
        sig.write_bytes(signature)
        openssl("pkeyutl", "-rawin", "-verify", "-pubin", "-keyform", "DER", "-inkey", str(pub),
                "-in", str(path), "-sigfile", str(sig))
    with signature_path.open("xb") as stream:
        stream.write(base64.b64encode(signature))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--index", type=Path, required=True)
    parser.add_argument("--repo", required=True)
    args = parser.parse_args()
    private = os.environ.pop(PRIVATE, "")
    sign(args.index, args.repo, private, os.environ.get(PUBLIC, ""))


if __name__ == "__main__":
    main()
