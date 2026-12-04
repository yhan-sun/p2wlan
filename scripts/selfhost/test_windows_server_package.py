import hashlib
from pathlib import Path
import tempfile
import unittest
from zipfile import ZipFile

from scripts.selfhost import package_windows_server as bundle


class WindowsServerPackageTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.bins = self.root / "binaries"
        self.bins.mkdir()
        self.sha = "a" * 40
        self.version = "server-dev-" + self.sha
        self.pe = b"MZ" + bytes(58) + (64).to_bytes(4, "little") + b"PE\0\0\x64\x86"
        for binary in bundle.BINARIES:
            (self.bins / binary).write_bytes(self.pe)

    def test_archive_has_only_expected_payload_and_verifiable_hashes(self):
        archive = bundle.package(self.bins, self.root / "first", self.sha, self.version)
        again = bundle.package(self.bins, self.root / "second", self.sha, self.version)
        self.assertEqual(archive.read_bytes(), again.read_bytes())
        checksum = archive.with_suffix(".zip.sha256").read_text("ascii").split()[0]
        self.assertEqual(checksum, hashlib.sha256(archive.read_bytes()).hexdigest())
        with ZipFile(archive) as zipped:
            self.assertIsNone(zipped.testzip())
            names = set(zipped.namelist())
            self.assertEqual(names, set(bundle.BINARIES) | {
                "run-native.ps1", "README.md", "LICENSE", "BUILD-METADATA.txt", "SHA256SUMS",
            })
            self.assertIn(f"commit={self.sha}\n", zipped.read("BUILD-METADATA.txt").decode("ascii"))
            covered = set()
            for line in zipped.read("SHA256SUMS").decode("ascii").splitlines():
                expected, name = line.split("  ")
                self.assertEqual(expected, hashlib.sha256(zipped.read(name)).hexdigest())
                covered.add(name)
            self.assertEqual(covered, names - {"SHA256SUMS"})
        with self.assertRaises(FileExistsError):
            bundle.package(self.bins, self.root / "first", self.sha, self.version)

    def test_wrong_machine_and_wrong_source_identity_are_rejected(self):
        with self.assertRaisesRegex(ValueError, "version"):
            bundle.package(self.bins, self.root / "out", self.sha, "server-dev-wrong")
        (self.bins / "p2wlan-relay.exe").write_bytes(self.pe[:-2] + b"\x64\xaa")
        with self.assertRaisesRegex(ValueError, "expected an AMD64"):
            bundle.package(self.bins, self.root / "out", self.sha, self.version)
        self.assertFalse((self.root / "out").exists())


if __name__ == "__main__":
    unittest.main()
