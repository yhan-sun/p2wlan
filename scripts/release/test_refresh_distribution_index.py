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
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "stage"
            with patch.object(r, "prior_index", return_value=previous), patch.object(r, "run", side_effect=AssertionError("unexpected asset download")), patch.object(r, "api", return_value=a) as api:
                r.refresh("owner/repo", out, "key")
            api.assert_called_once_with("owner/repo", "/tags/" + a["tag_name"])
            self.assertEqual({p.name for p in out.iterdir()}, {"distribution-index.json"})
            self.assertEqual(json.loads((out / "distribution-index.json").read_bytes())["bootstrap"], previous["bootstrap"])

    def test_unsynced_release_and_variant_are_not_advertised(self):
        old, _ = server()
        previous = index([old])
        upstream = copy.deepcopy(old)
        for name in p.SERVER_IMAGE:
            upstream["assets"].append({**old["assets"][0], "name": name})
        newer, _ = server("server-v1.2.4")
        with patch.object(r, "api", return_value=upstream) as api:
            refreshed = r.mirrored_catalog("owner/repo", previous, None)
        api.assert_called_once_with("owner/repo", "/tags/" + old["tag_name"])
        self.assertEqual(refreshed["releases"], previous["releases"])
        self.assertNotIn(newer["tag_name"], [x["tag_name"] for x in refreshed["releases"]])
        # Later explicitly staged/verified sync adds the variant, even on same tag.
        with patch.object(r, "api", side_effect=AssertionError("selected already verified")):
            updated = r.mirrored_catalog("owner/repo", previous, p.normalize(upstream))
        self.assertTrue(p.SERVER_IMAGE <= set(r.identity_map(updated["releases"][0])))

    def test_first_seed_and_incremental_manual_merge(self):
        a, _ = server()
        b, _ = server("server-v1.2.4")
        with patch.object(r, "api", side_effect=AssertionError("first seed must not consult broad catalog")):
            seed = r.mirrored_catalog("owner/repo", None, p.normalize(a))
        self.assertEqual([x["tag_name"] for x in seed["releases"]], [a["tag_name"]])
        with patch.object(r, "api", return_value=a):
            merged = r.mirrored_catalog("owner/repo", seed, p.normalize(b))
        self.assertEqual({x["tag_name"] for x in merged["releases"]}, {a["tag_name"], b["tag_name"]})

    def test_manual_refresh_revalidates_selected_archives_before_merge(self):
        old, _ = server()
        selected, bodies = server("server-v1.2.4")
        prior = index([old])
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "stage"
            archive_dir = out / "releases" / "download" / selected["tag_name"]
            archive_dir.mkdir(parents=True)
            for name, body in bodies.items():
                (archive_dir / name).write_bytes(body)
            bootstrap = out / prior["bootstrap"]["path"]
            bootstrap.parent.mkdir(parents=True)
            bootstrap.write_bytes(b"bootstrap fixture")
            metadata = copy.deepcopy(prior["bootstrap"])
            import hashlib
            metadata.update(size=bootstrap.stat().st_size,
                            digest="sha256:" + hashlib.sha256(bootstrap.read_bytes()).hexdigest())
            (out / "distribution-index.json").write_text(json.dumps({"bootstrap": metadata}))
            with patch.object(r, "prior_index", return_value=prior), patch.object(r, "api", side_effect=[selected, old]) as api:
                r.refresh("owner/repo", out, "key", selected["tag_name"])
            self.assertEqual([call.args[1] for call in api.call_args_list],
                             ["/tags/" + selected["tag_name"], "/tags/" + old["tag_name"]])
            merged = json.loads((out / "distribution-index.json").read_bytes())
            self.assertEqual({x["tag_name"] for x in merged["releases"]}, {old["tag_name"], selected["tag_name"]})
            self.assertEqual(merged["bootstrap"], metadata)

    def test_scheduled_missing_or_changed_prior_fails_closed(self):
        old, _ = server()
        prior = index([old])
        changed = copy.deepcopy(old)
        changed["assets"][0]["digest"] = "sha256:" + "b" * 64
        for upstream in (changed, {**old, "draft": True}):
            with patch.object(r, "api", return_value=upstream):
                with self.assertRaises(ValueError):
                    r.mirrored_catalog("owner/repo", prior, None)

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
