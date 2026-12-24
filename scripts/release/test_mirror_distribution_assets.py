import hashlib
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from mirror_distribution_assets import Bucket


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
