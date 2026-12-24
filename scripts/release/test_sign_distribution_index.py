import base64
import datetime as dt
import json
from pathlib import Path
import tempfile
import unittest

import sign_distribution_index as s


def keypair():
    private = s.openssl("genpkey", "-algorithm", "ED25519")
    derived = s.openssl("pkey", "-pubout", "-outform", "DER", key=private)
    return base64.b64encode(private).decode("ascii"), base64.b64encode(derived[len(s.PREFIX):]).decode("ascii")


class SigningTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.private, cls.public = keypair()

    def write_index(self, root, stamp=None):
        stamp = stamp or dt.datetime.now(dt.timezone.utc)
        path = root / "distribution-index.json"
        path.write_text(json.dumps(dict(schema=1, repository="owner/repo",
                                       generated_at=stamp.isoformat(timespec="seconds").replace("+00:00", "Z"))) + "\n")
        return path

    def test_exact_signature_and_tamper_detection(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            index = self.write_index(root)
            original = index.read_bytes()
            s.sign(index, "owner/repo", self.private, self.public)
            sidecar = root / "distribution-index.json.sig"
            sig = s.decode(sidecar.read_text())
            self.assertEqual(len(sig), 64)
            self.assertEqual(index.read_bytes(), original)
            pub = root / "pub.der"
            pub.write_bytes(s.PREFIX + s.decode(self.public))
            raw = root / "raw.sig"
            raw.write_bytes(sig)
            args = ("pkeyutl", "-rawin", "-verify", "-pubin", "-keyform", "DER", "-inkey", str(pub),
                    "-in", str(index), "-sigfile", str(raw))
            s.openssl(*args)
            index.write_bytes(original + b" ")
            with self.assertRaisesRegex(ValueError, "operation failed"):
                s.openssl(*args)

    def test_wrong_or_missing_keys_and_identity(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            index = self.write_index(root)
            _, different = keypair()
            for repo, private, public in [("other/repo", self.private, self.public),
                                          ("owner/repo", self.private, different),
                                          ("owner/repo", "", self.public),
                                          ("owner/repo", self.private, "")]:
                with self.assertRaises(ValueError):
                    s.sign(index, repo, private, public)
                self.assertFalse((root / "distribution-index.json.sig").exists())

    def test_expired_and_future_dated(self):
        now = dt.datetime.now(dt.timezone.utc)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for delta in (dt.timedelta(hours=-25), dt.timedelta(minutes=6)):
                index = self.write_index(root, now + delta)
                with self.assertRaisesRegex(ValueError, "expired or future"):
                    s.sign(index, "owner/repo", self.private, self.public)
                self.assertFalse((root / "distribution-index.json.sig").exists())

    def test_existing_sidecar_is_not_overwritten(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            index = self.write_index(root)
            signature = root / "distribution-index.json.sig"
            signature.write_bytes(b"sentinel")
            with self.assertRaisesRegex(ValueError, "already exists"):
                s.sign(index, "owner/repo", self.private, self.public)
            self.assertEqual(signature.read_bytes(), b"sentinel")


if __name__ == "__main__":
    unittest.main()
