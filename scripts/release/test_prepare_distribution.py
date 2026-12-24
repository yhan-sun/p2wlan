import copy
import hashlib
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import prepare_distribution as d


def server(tag="server-v1.2.3", published="2026-12-01T00:00:00Z"):
    bodies = {}
    for name in (*d.NATIVE, d.SOURCE):
        bodies[name] = b"example archive"
        bodies[name + ".sha256"] = (hashlib.sha256(bodies[name]).hexdigest() + "  " + name + "\n").encode()
    release = dict(tag_name=tag, draft=False, prerelease=False, published_at=published,
                   assets=[dict(name=n, state="uploaded", digest="sha256:" + hashlib.sha256(data).hexdigest(),
                                size=len(data)) for n, data in bodies.items()])
    return release, bodies


class DistributionTests(unittest.TestCase):
    def test_complete_origin_and_unpublished_metadata(self):
        release, _ = server()
        normalized = d.normalize(release)
        self.assertEqual(set(a["name"] for a in normalized["assets"]), d.SERVER_REQUIRED)
        for key in ("draft", "prerelease"):
            changed = copy.deepcopy(release)
            changed[key] = True
            self.assertIsNone(d.normalize(changed))
        release["assets"][0]["digest"] = None
        normalized = d.normalize(release)
        self.assertIsNotNone(normalized)
        self.assertNotIn(release["assets"][0]["name"], [a["name"] for a in normalized["assets"]])

    def test_duplicate_and_unsafe_names(self):
        release, _ = server()
        release["assets"].append(release["assets"][0])
        with self.assertRaisesRegex(ValueError, "duplicate"):
            d.normalize(release)
        release["assets"][-1] = {**release["assets"][0], "name": "../outside"}
        with self.assertRaisesRegex(ValueError, "unsafe"):
            d.normalize(release)

    def test_partial_image_not_advertised(self):
        release, _ = server()
        release["assets"].append({**release["assets"][0], "name": "SERVER-IMAGE.json"})
        self.assertNotIn("SERVER-IMAGE.json", [a["name"] for a in d.normalize(release)["assets"]])

    def test_catalog_dedup_and_publication_order(self):
        older, _ = server("server-v9.9.99", "2026-11-30T00:00:00Z")
        newer, _ = server()
        with patch.object(d, "api", side_effect=[[older] * 20, [newer, older]]) as api:
            result = d.catalog("owner/repo")
        self.assertEqual([x["tag_name"] for x in result["releases"]], [newer["tag_name"], older["tag_name"]])
        self.assertEqual(api.call_count, 2)

    def test_wrong_bytes_fail_even_same_size(self):
        release, bodies = server()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name, data in bodies.items():
                (root / name).write_bytes(data)
            asset = release["assets"][0]
            d.verify_asset(root, asset)
            d.verify_pairs(root, release)
            (root / asset["name"]).write_bytes(b"x" * asset["size"])
            with self.assertRaisesRegex(ValueError, "digest mismatch"):
                d.verify_asset(root, asset)
            (root / (asset["name"] + ".sha256")).write_text("0" * 64 + "  " + asset["name"])
            with self.assertRaisesRegex(ValueError, "checksum mismatch"):
                d.verify_pairs(root, release)

    def test_stage_checks_before_index_and_revalidates_origin(self):
        release, bodies = server()
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "stage"

            def download(*args):
                directory = Path(args[args.index("--dir") + 1])
                for name, data in bodies.items():
                    (directory / name).write_bytes(data)
                return ""

            changed = copy.deepcopy(release)
            changed["published_at"] = "2026-12-02T00:00:00Z"
            with patch.object(d, "api", side_effect=[release, changed]), patch.object(d, "run", download):
                with self.assertRaisesRegex(ValueError, "changed"):
                    d.stage("owner/repo", release["tag_name"], out)
            self.assertFalse((out / "distribution-index.json").exists())
            with patch.object(d, "api", side_effect=[release, release, [release]]), patch.object(d, "run", download):
                out = out.with_name("success")
                d.stage("owner/repo", release["tag_name"], out)
            self.assertTrue((out / "distribution-index.json").is_file())

    def test_versioned_bootstrap_matches_checkout_bytes(self):
        release, bodies = server()
        commit = "a" * 40
        content = b"#!/bin/bash\n# test only\n"
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "stage"

            def command(*args):
                if args[0] == "git":
                    return commit + "\n"
                directory = Path(args[args.index("--dir") + 1])
                for name, data in bodies.items():
                    (directory / name).write_bytes(data)
                return ""
            with patch.object(d, "api", side_effect=[release, release, [release]]), patch.object(d, "run", command), patch.object(d.subprocess, "check_output", return_value=content):
                d.stage("owner/repo", release["tag_name"], out, commit)
            index = d.json.loads((out / "distribution-index.json").read_text())
            bootstrap = index["bootstrap"]
            self.assertEqual(bootstrap["source_sha"], commit)
            self.assertEqual((out / bootstrap["path"]).read_bytes(), content)
            self.assertEqual(bootstrap["digest"], "sha256:" + hashlib.sha256(content).hexdigest())


if __name__ == "__main__":
    unittest.main()
