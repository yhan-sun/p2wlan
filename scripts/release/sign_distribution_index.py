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
MAX_ENVELOPE = 384 * 1024
ENVELOPE_NAME = "distribution-index.signed.json"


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


def strict_json(raw):
    def unique(pairs):
        result = {}
        for name, value in pairs:
            if name in result:
                raise ValueError("duplicate distribution JSON field")
            result[name] = value
        return result
    return json.loads(raw, object_pairs_hook=unique)


def check_index_data(raw, repo, now=None, historical=False):
    if not 0 < len(raw) <= MAX_INDEX:
        raise ValueError("invalid distribution index size")
    data = strict_json(raw)
    if data.get("schema") != 1 or data.get("repository") != repo:
        raise ValueError("invalid distribution index identity")
    generated = data.get("generated_at", "")
    if not isinstance(generated, str) or not generated.endswith("Z"):
        raise ValueError("distribution index requires a UTC generation timestamp")
    stamp = dt.datetime.fromisoformat(generated.replace("Z", "+00:00"))
    now = now or dt.datetime.now(dt.timezone.utc)
    age = now - stamp
    if age < -dt.timedelta(minutes=5) or (not historical and age > dt.timedelta(hours=24)):
        raise ValueError("staged distribution index is expired or future-dated")
    return data


def check_index(path, repo, now=None):
    if not path.is_file() or path.is_symlink() or not 0 < path.stat().st_size <= MAX_INDEX:
        raise ValueError("invalid staged distribution index")
    return check_index_data(path.read_bytes(), repo, now)


def verify_bytes(payload, signature, public):
    raw = decode(public)
    if len(raw) != 32 or not any(raw) or len(signature) != 64:
        raise ValueError("invalid distribution public key or signature")
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        pub, sig, index = root / "key.der", root / "signature", root / "index"
        pub.write_bytes(PREFIX + raw)
        sig.write_bytes(signature)
        index.write_bytes(payload)
        openssl("pkeyutl", "-rawin", "-verify", "-pubin", "-keyform", "DER", "-inkey", str(pub),
                "-in", str(index), "-sigfile", str(sig))


def verify_envelope(raw, repo, public, historical=False):
    if not 0 < len(raw) <= MAX_ENVELOPE:
        raise ValueError("invalid signed distribution envelope size")
    env = strict_json(raw)
    if set(env) != {"schema", "payload", "signature"} or type(env["schema"]) is not int or env["schema"] != 1:
        raise ValueError("invalid signed distribution envelope schema")
    payload = decode(env["payload"])
    signature = decode(env["signature"])
    data = check_index_data(payload, repo, historical=historical)
    verify_bytes(payload, signature, public)
    return data


def sign(path, repo, private, public):
    check_index(path, repo)
    signature_path = path.with_name(path.name + ".sig")
    envelope_path = path.with_name(ENVELOPE_NAME)
    if any(p.exists() or p.is_symlink() for p in (signature_path, envelope_path)):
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
    payload = path.read_bytes()
    verify_bytes(payload, signature, public)
    encoded_signature = base64.b64encode(signature)
    envelope = json.dumps({"schema": 1, "payload": base64.b64encode(payload).decode("ascii"),
                           "signature": encoded_signature.decode("ascii")}, separators=(",", ":")).encode("utf-8") + b"\n"
    verify_envelope(envelope, repo, public)
    with signature_path.open("xb") as stream:
        stream.write(encoded_signature)
    with envelope_path.open("xb") as stream:
        stream.write(envelope)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--index", type=Path, required=True)
    parser.add_argument("--repo", required=True)
    args = parser.parse_args()
    private = os.environ.pop(PRIVATE, "")
    sign(args.index, args.repo, private, os.environ.get(PUBLIC, ""))


if __name__ == "__main__":
    main()
