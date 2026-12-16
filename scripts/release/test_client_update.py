#!/usr/bin/env python3
"""Signed update integration tests using disposable OpenSSL keys and synthetic packages."""

from __future__ import annotations

import base64
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from client_update import INDEX, PRIVATE_KEY, PUBLIC_KEY, SIDECARS, SIGNATURE, TARGETS, update_index
from release_assets import CHECKSUMS
from test_release_set import PRIMARY, ROOT, SOURCE_SHA, VERIFY
from verify_published_release import MANIFEST_NAME, verify
from verify_release_identity import flutter_version

TAG = "v" + flutter_version()


def keys() -> tuple[str, str]:
    pem = subprocess.check_output(["openssl", "genpkey", "-algorithm", "Ed25519"])
    der = subprocess.check_output(["openssl", "pkey", "-pubout", "-outform", "DER"], input=pem)
    return base64.b64encode(pem).decode(), base64.b64encode(der[-32:]).decode()


class SignedUpdateTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name)
        self.private, self.public = keys()
        self.candidates(TAG)

    def candidates(self, tag):
        for name, (platform, arch, identity) in PRIMARY.items():
            data = name.encode()
            (self.directory / name).write_bytes(data)
            metadata = {
                "schema_version": 1, "tag": tag, "source_sha": SOURCE_SHA, "artifact": name,
                "platform": platform, "arch": arch, "identity": identity, "bytes": len(data),
                "sha256": hashlib.sha256(data).hexdigest(),
            }
            (self.directory / (name + ".metadata.json")).write_text(json.dumps(metadata))
        for name in CHECKSUMS:
            target = name.removesuffix(".sha256")
            (self.directory / name).write_text(f"{hashlib.sha256(target.encode()).hexdigest()}  {target}\n")

    def build(self, *, fail=False, tag=TAG, **env):
        result = subprocess.run(
            [sys.executable, str(VERIFY), "--sign-client-update-if-configured", "--directory",
             str(self.directory), "--tag", tag, "--source-sha", SOURCE_SHA],
            env={"PATH": os.environ["PATH"], PRIVATE_KEY: self.private, PUBLIC_KEY: self.public, **env},
            capture_output=True, text=True,
        )
        output = result.stdout + result.stderr
        self.assertNotIn(self.private, output)
        self.assertNotIn("BEGIN PRIVATE KEY", output)
        self.assertEqual(result.returncode != 0, fail, output)
        if not fail:
            self.manifest = json.loads((self.directory / MANIFEST_NAME).read_bytes())

    def audit(self, public=None):
        manifest = self.directory / MANIFEST_NAME
        manifest.write_text(json.dumps(self.manifest))
        files = dict(self.manifest["files"])
        files[manifest.name] = {
            "bytes": manifest.stat().st_size, "sha256": hashlib.sha256(manifest.read_bytes()).hexdigest(),
        }
        release = {
            "draft": False, "prerelease": False, "published_at": "published", "immutable": True,
            "tag_name": TAG, "assets": [
                {"name": name, "state": "uploaded", "size": item["bytes"],
                 "digest": "sha256:" + item["sha256"]} for name, item in files.items()
            ],
        }
        with patch.dict(os.environ, {PUBLIC_KEY: self.public if public is None else public}):
            return verify(release, self.manifest, manifest, TAG, SOURCE_SHA)

    def test_complete_signed_release_and_post_publish_audit(self):
        self.build()
        data = (self.directory / INDEX).read_bytes()
        signature = (self.directory / SIGNATURE).read_bytes()
        self.assertEqual(len(base64.b64decode(signature, validate=True)), 64)
        index = json.loads(data)
        self.assertEqual(set(index), {"schema", "channel", "version", "artifacts"})
        self.assertEqual((index["schema"], index["channel"], index["version"]), (1, "stable", TAG[1:]))
        self.assertEqual(len(index["artifacts"]), 5)
        for item in index["artifacts"]:
            name = TARGETS[item["id"]]
            package = (self.directory / name).read_bytes()
            self.assertEqual(item, {"id": item["id"], "name": name,
                                    "size": len(package), "sha256": hashlib.sha256(package).hexdigest()})
        errors, _, report = self.audit()
        self.assertEqual(errors, [])
        self.assertTrue(report["client_update_verified"])
        self.assertTrue(self.audit(public="")[0])
        self.assertTrue(self.audit(public=keys()[1])[0])

    def test_tampered_bytes_rejected_even_if_api_and_unsigned_manifest_match(self):
        self.build()
        for name in SIDECARS:
            path = self.directory / name
            original = path.read_bytes()
            tampered = original + b" " if name == INDEX else base64.b64encode(bytes(64))
            path.write_bytes(tampered)
            meta = self.manifest["files"][name]
            old = dict(meta)
            meta.update(bytes=len(tampered), sha256=hashlib.sha256(tampered).hexdigest())
            self.assertTrue(self.audit()[0])
            path.write_bytes(original)
            meta.update(old)
        self.manifest["files"][TARGETS["linux-x64-tar"]]["sha256"] = "a" * 64
        self.assertTrue(self.audit()[0])

    def test_partial_and_missing_download_rejected(self):
        self.build()
        (self.directory / SIGNATURE).unlink()
        self.assertTrue(self.audit()[0])
        self.manifest["files"].pop(SIGNATURE)
        self.assertTrue(self.audit()[0])

    def test_unsigned_legacy_flow_has_no_sidecars(self):
        self.build(**{PRIVATE_KEY: "", PUBLIC_KEY: ""})
        for name in SIDECARS:
            self.assertNotIn(name, self.manifest["files"])
            self.assertFalse((self.directory / name).exists())
        self.assertEqual(self.audit()[0], [])

    def test_malformed_or_mismatched_key_never_silently_downgrades(self):
        for env in ({PRIVATE_KEY: "invalid"}, {PRIVATE_KEY: ""}, {PUBLIC_KEY: ""}, {PUBLIC_KEY: keys()[1]},
                    {PUBLIC_KEY: "bad"}, {PRIVATE_KEY: base64.b64encode(b"not a key").decode()}):
            self.build(fail=True, **env)
            self.assertFalse(any((self.directory / name).exists() for name in SIDECARS))

    def test_no_signing_unverified_or_stale_candidates(self):
        for artifact in ("p2wlan-windows-x64-setup.exe", "p2wlan-linux-arm64-cli.tar.gz"):
            path = self.directory / artifact
            path.write_bytes(b"tampered")
            self.build(fail=True)
            self.assertFalse((self.directory / SIGNATURE).exists())
            path.write_bytes(artifact.encode())
        (self.directory / INDEX).write_bytes(b"stale")
        self.build(fail=True)
        self.assertFalse((self.directory / SIGNATURE).exists())

    def test_no_signing_other_app_version_or_unsafe_fields(self):
        tag = TAG + "0"
        self.candidates(tag)
        self.build(fail=True, tag=tag)
        self.candidates(TAG)
        self.build()
        files = self.manifest["files"]
        for tag in ("v1.0.2-rc.1", "v01.2.3", "v1.0.2\n", "v1.2.3/other"):
            with self.assertRaises(ValueError):
                update_index(tag, files)
        for field, bad in (("bytes", True), ("bytes", 0), ("bytes", 512 * 1024 * 1024 + 1),
                           ("sha256", "F" * 64), ("identity", "untrusted"), ("arch", "arm64")):
            with self.assertRaises(ValueError), patch.dict(files["p2wlan-linux-x64.tar.gz"], {field: bad}):
                update_index(TAG, files)

    def test_release_builder_only_receives_public_key(self):
        fake = self.directory / "flutter"
        fake.write_text("#!/bin/sh\nprintf '%s\\n' \"$@\"\n")
        fake.chmod(0o700)
        runner = ROOT / "scripts/release/build_flutter_client.sh"
        for value in ("", self.public, "invalid\n--dart-define=bad"):
            result = subprocess.run(
                ["bash", str(runner), "macos", "--release"], capture_output=True, text=True,
                env={"PATH": f"{self.directory}:{os.environ['PATH']}", PUBLIC_KEY: value,
                     "HOME": str(self.directory)},
            )
            self.assertEqual(result.returncode == 0, value in ("", self.public), result.stderr)
            self.assertEqual(f"--dart-define={PUBLIC_KEY}={self.public}" in result.stdout.splitlines(),
                             value == self.public)
        workflow = (ROOT / ".github/workflows/release.yml").read_text()
        builders, publish = workflow.split("\n  publish:\n")
        self.assertNotIn(PRIVATE_KEY, builders)
        self.assertEqual(builders.count("vars." + PUBLIC_KEY), 4)
        self.assertIn("environment: client-update-signing", publish)
        self.assertLess(publish.index("secrets." + PRIVATE_KEY), publish.index("gh release create"))


if __name__ == "__main__":
    unittest.main()
