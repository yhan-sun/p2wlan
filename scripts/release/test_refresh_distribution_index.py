import copy
import datetime as dt
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import prepare_distribution as p
import refresh_distribution_index as r
import sign_distribution_index as s
from test_prepare_distribution import server
from test_sign_distribution_index import keypair


def index(releases, now=None):
    now = now or dt.datetime.now(dt.timezone.utc)
    return {"schema": 1, "repository": "owner/repo", "generated_at": now.isoformat().replace("+00:00", "Z"),
            "bootstrap": {"source_sha": "a" * 40, "path": "bootstrap/" + "a" * 40 + "/bootstrap-server.sh",
                          "size": 100, "digest": "sha256:" + "a" * 64},
            "releases": [p.normalize(release) for release in releases]}


class RefreshTests(unittest.TestCase):
    def test_continuity(self):
        a, _ = server()
        b, _ = server("server-v1.2.4")
        before = index([a])
        after = index([a, b])
        r.check_continuity(before, after)
        r.check_continuity(before, index([b]))  # retired selection does not block forever
        for key in ("digest", "size"):
            changed = copy.deepcopy(after)
            changed["releases"][0]["assets"][0][key] = "bad"
            with self.assertRaisesRegex(ValueError, "changed or disappeared"):
                r.check_continuity(before, changed)
        changed = copy.deepcopy(after)
        changed["releases"][0]["assets"].pop()
        with self.assertRaisesRegex(ValueError, "changed or disappeared"):
            r.check_continuity(before, changed)

    def test_only_manual_seed_allows_missing_prior(self):
        release = {"draft": False, "prerelease": False, "assets": []}
        with patch.object(r, "api", return_value=release):
            with self.assertRaisesRegex(ValueError, "missing"):
                r.prior_index("owner/repo", "unused", initial=False)
            self.assertIsNone(r.prior_index("owner/repo", "unused", initial=True))

    def test_refresh_keeps_bootstrap_and_never_fetches_large_payloads(self):
        a, _ = server()
        previous = index([a])
        b, _ = server("server-v1.2.4")
        fresh = index([a, b])
        fresh.pop("bootstrap")
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "stage"
            with patch.object(r, "prior_index", return_value=previous), patch.object(r, "catalog", return_value=fresh), patch.object(r, "run", side_effect=AssertionError("unexpected asset download")), patch.object(r, "api", side_effect=AssertionError("unexpected exact asset query")):
                r.refresh("owner/repo", out, "key")
            self.assertEqual({p.name for p in out.iterdir()}, {"distribution-index.json"})
            self.assertEqual(json.loads((out / "distribution-index.json").read_bytes())["bootstrap"], previous["bootstrap"])

    def test_envelope_signed_bytes_and_tamper(self):
        private, public = keypair()
        release, _ = server()
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "distribution-index.json"
            data = index([release])
            path.write_text(json.dumps(data) + "\n")
            s.sign(path, "owner/repo", private, public)
            envelope = path.with_name(s.ENVELOPE_NAME).read_bytes()
            self.assertEqual(s.verify_envelope(envelope, "owner/repo", public), data)
            altered = json.loads(envelope)
            altered["payload"] = s.base64.b64encode(path.read_bytes() + b" ").decode("ascii")
            with self.assertRaises(ValueError):
                s.verify_envelope(json.dumps(altered).encode(), "owner/repo", public)
            with self.assertRaises(ValueError):
                s.verify_envelope(envelope, "other/repo", public)

    def test_expired_historic_envelope_allowed_only_for_continuity(self):
        private, public = keypair()
        release, _ = server()
        data = index([release], dt.datetime.now(dt.timezone.utc) - dt.timedelta(hours=25))
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "distribution-index.json"
            path.write_text(json.dumps(data) + "\n")
            key = s.decode(private)
            signature = s.openssl("pkeyutl", "-rawin", "-sign", "-inkey", "/dev/stdin", "-passin", "pass:",
                                  "-in", str(path), key=key)
            envelope = json.dumps({"schema": 1, "payload": s.base64.b64encode(path.read_bytes()).decode("ascii"),
                                  "signature": s.base64.b64encode(signature).decode("ascii")}).encode()
            with self.assertRaisesRegex(ValueError, "expired"):
                s.verify_envelope(envelope, "owner/repo", public)
            self.assertEqual(s.verify_envelope(envelope, "owner/repo", public, historical=True), data)


if __name__ == "__main__":
    unittest.main()
