import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from mirror_distribution_assets import Bucket, verify_index_objects


class MirrorTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.path = Path(self.tmp.name) / "asset"
        self.path.write_bytes(b"asset")
        self.bucket = Bucket("a" * 32, "bucket-test")
        self.head = {"ContentLength": 5, "Metadata": {"p2wlan-sha256": hashlib.sha256(b"asset").hexdigest()}}

    def test_matching_existing_skipped(self):
        with patch.object(self.bucket, "request", return_value=self.head) as req:
            self.bucket.create("release", self.path)
        req.assert_called_once_with("head-object", "release")

    def test_different_existing_never_overwritten(self):
        with patch.object(self.bucket, "request", return_value={"ContentLength": 5}) as req:
            with self.assertRaisesRegex(ValueError, "refusing overwrite"):
                self.bucket.create("release", self.path)
        req.assert_called_once_with("head-object", "release")

    def test_conditional_create_and_readback(self):
        with patch.object(self.bucket, "request", side_effect=[None, {}, self.head]) as req:
            self.bucket.create("release", self.path)
        args = req.call_args_list[1].args
        self.assertEqual(args[0], "put-object")
        self.assertEqual(args[args.index("--if-none-match") + 1], "*")
        self.assertEqual(args[args.index("--metadata") + 1], "p2wlan-sha256=" + self.head["Metadata"]["p2wlan-sha256"])

    def test_index_rechecks_retained_objects_by_head_only(self):
        directory = self.path.parent
        digest = "sha256:" + self.head["Metadata"]["p2wlan-sha256"]
        bootstrap = "bootstrap/" + "a" * 40 + "/bootstrap-server.sh"
        key = "releases/download/server-v1.2.3/asset"
        (directory / "distribution-index.json").write_text(json.dumps({
            "bootstrap": {"source_sha": "a" * 40, "path": bootstrap, "digest": digest, "size": 5},
            "releases": [{"tag_name": "server-v1.2.3", "assets": [{"name": "asset", "digest": digest, "size": 5}]}],
        }))
        with patch.object(self.bucket, "request", return_value=self.head) as req:
            verify_index_objects(directory, self.bucket)
        self.assertEqual({call.args for call in req.call_args_list}, {("head-object", bootstrap), ("head-object", key)})
        with patch.object(self.bucket, "request", return_value=None):
            with self.assertRaisesRegex(ValueError, "refusing overwrite"):
                verify_index_objects(directory, self.bucket)

    def test_race_or_unsupported_condition_cannot_force_overwrite(self):
        for head in (None, {"ContentLength": 5}):
            with patch.object(self.bucket, "request", side_effect=[None, None, head]) as req:
                with self.assertRaisesRegex(ValueError, "refusing overwrite"):
                    self.bucket.create("release", self.path)
            self.assertEqual(req.call_count, 3)
        with patch.object(self.bucket, "request", side_effect=[None, None, self.head]):
            self.bucket.create("release", self.path)


if __name__ == "__main__":
    unittest.main()
