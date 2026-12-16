"""Bind the small updater index to the exact, fully verified release payloads."""

from __future__ import annotations

import base64
import hashlib
import json
import os
import re
import subprocess
import tempfile
from pathlib import Path
from typing import Any

from release_assets import PRIMARY

INDEX = "CLIENT-UPDATE-v1.json"
SIGNATURE = INDEX + ".sig"
SIDECARS = (INDEX, SIGNATURE)
PUBLIC_KEY = "P2WLAN_CLIENT_UPDATE_PUBLIC_KEY"
PRIVATE_KEY = "P2WLAN_CLIENT_UPDATE_PRIVATE_KEY"
ED25519_SPKI = bytes.fromhex("302a300506032b6570032100")
TARGETS = {
    "android-arm64-apk": "p2wlan-android-arm64-release.apk",
    "linux-x64-tar": "p2wlan-linux-x64.tar.gz",
    "macos-arm64-dmg": "p2wlan-macos-arm64.dmg",
    "macos-x64-dmg": "p2wlan-macos-x64.dmg",
    "windows-x64-setup": "p2wlan-windows-x64-setup.exe",
}


def update_index(tag: str, files: dict[str, Any]) -> dict[str, Any]:
    if not re.fullmatch(r"v(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", tag):
        raise ValueError("client updates require a stable vX.Y.Z tag")
    artifacts = []
    for target, name in TARGETS.items():
        meta = files.get(name)
        identity = "client-stamped" if target == "android-arm64-apk" else "client-stamped-daemon-verified"
        if (
            not isinstance(meta, dict)
            or (meta.get("platform"), meta.get("arch")) != PRIMARY[name]
            or meta.get("identity") != identity
            or type(meta.get("bytes")) is not int
            or not 0 < meta["bytes"] <= 512 * 1024 * 1024
            or not isinstance(meta.get("sha256"), str)
            or not re.fullmatch(r"[0-9a-f]{64}", meta["sha256"])
        ):
            raise ValueError(f"invalid client update metadata for {name}")
        artifacts.append({"id": target, "name": name, "sha256": meta["sha256"], "size": meta["bytes"]})
    return {"schema": 1, "channel": "stable", "version": tag[1:], "artifacts": artifacts}


def _decode(value: str, field: str) -> bytes:
    try:
        data = base64.b64decode(value, validate=True)
    except ValueError:
        raise ValueError(f"invalid base64 in {field}") from None
    if base64.b64encode(data).decode("ascii") != value:
        raise ValueError(f"non-canonical base64 in {field}")
    return data


def _openssl(*args: str, private: bytes = b"") -> bytes:
    # Never pass a private key via command-line arguments, a file, or subprocess logs.
    try:
        return subprocess.run(
            ["openssl", "pkeyutl", "-rawin", *args], input=private, capture_output=True,
            env={"PATH": os.environ["PATH"]}, check=True, timeout=15,
        ).stdout
    except (OSError, subprocess.SubprocessError):
        raise ValueError("client update Ed25519 operation failed; check OpenSSL 3+ and keys") from None


def _verify(data: Path, signature: bytes, public: str) -> None:
    raw = _decode(public, PUBLIC_KEY)
    if len(raw) != 32 or not any(raw) or len(signature) != 64:
        raise ValueError("invalid Ed25519 public key or signature")
    with tempfile.TemporaryDirectory() as temp:
        pub, sig = Path(temp) / "key.der", Path(temp) / "signature"
        pub.write_bytes(ED25519_SPKI + raw)
        sig.write_bytes(signature)
        _openssl("-verify", "-pubin", "-keyform", "DER", "-inkey", str(pub),
                 "-in", str(data), "-sigfile", str(sig))


def sign_verified_set(directory: Path, tag: str, files: dict[str, Any], app_version: str) -> None:
    """Only invoked after candidate verification. No external index or download URLs accepted."""
    private = os.environ.pop(PRIVATE_KEY, "")
    if any((directory / name).exists() or (directory / name).is_symlink() for name in SIDECARS):
        raise ValueError("candidate provided reserved client update sidecars")
    public = os.environ.get(PUBLIC_KEY, "")
    if bool(private) != bool(public):
        raise ValueError("configure both client update keys, or leave both unset")
    if not private:
        print("Client update signing not configured; omitting both sidecars")
        return
    if tag != "v" + app_version:
        raise ValueError("client update tag does not match the Flutter app version")
    payload = update_index(tag, files)
    data = (json.dumps(payload, separators=(",", ":")) + "\n").encode("utf-8")
    key = _decode(private, PRIVATE_KEY)
    if not key.startswith(b"-----BEGIN PRIVATE KEY-----"):
        raise ValueError("client update key must be unencrypted PKCS#8 PEM")
    with tempfile.TemporaryDirectory() as temp:
        index = Path(temp) / INDEX
        index.write_bytes(data)
        # Match the actual public key derived from the PKCS#8 key, rather than
        # relying only on a signature verification to establish key identity.
        try:
            derived = subprocess.run(
                ["openssl", "pkey", "-pubout", "-outform", "DER", "-passin", "pass:"],
                input=key, capture_output=True, env={"PATH": os.environ["PATH"]},
                check=True, timeout=15,
            ).stdout
        except (OSError, subprocess.SubprocessError):
            raise ValueError("cannot derive a client update public key") from None
        raw_public = _decode(public, PUBLIC_KEY)
        if len(raw_public) != 32 or derived != ED25519_SPKI + raw_public:
            raise ValueError("client update private and public keys do not match")
        sig = _openssl("-sign", "-inkey", "/dev/stdin", "-passin", "pass:", "-in", str(index), private=key)
        _verify(index, sig, public)
    for name, content in ((INDEX, data), (SIGNATURE, base64.b64encode(sig))):
        with (directory / name).open("xb") as stream:
            stream.write(content)
        files[name] = {"bytes": len(content), "sha256": hashlib.sha256(content).hexdigest()}


def audit_sidecars(directory: Path, tag: str, files: dict[str, Any], public: str) -> None:
    """Verify downloaded bytes, then compare signed instructions with the audited release."""
    for name, limit in ((INDEX, 32 * 1024), (SIGNATURE, 128)):
        path = directory / name
        meta = files.get(name)
        if (not isinstance(meta, dict) or not path.is_file() or path.is_symlink()
                or path.stat().st_size > limit or path.stat().st_size != meta.get("bytes")
                or hashlib.sha256(path.read_bytes()).hexdigest() != meta.get("sha256")):
            raise ValueError(f"missing or inconsistent downloaded sidecar: {name}")
    index = directory / INDEX
    signature = _decode((directory / SIGNATURE).read_text(encoding="ascii").strip(), SIGNATURE)
    _verify(index, signature, public)
    if json.loads(index.read_bytes()) != update_index(tag, files):
        raise ValueError("signed client update does not match the release manifest")
