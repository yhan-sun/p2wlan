import errno
import hashlib
import os
from pathlib import Path
import tempfile
from unittest import mock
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

    def test_spaces_and_chinese_paths_are_supported(self):
        root = self.root / "含 空格 中文目录"
        bins = root / "二进制 目录"
        bins.mkdir(parents=True)
        for binary in bundle.BINARIES:
            (bins / binary).write_bytes(self.pe)
        output = root / "输出 目录"
        archive = bundle.package(bins, output, self.sha, self.version)
        self.assertEqual(archive, output / bundle.ARCHIVE_NAME)
        self.assertTrue(archive.is_file())
        self.assertTrue(archive.with_suffix(".zip.sha256").is_file())
        with ZipFile(archive) as zipped:
            self.assertIsNone(zipped.testzip())

    def test_corrupt_or_missing_binary_fails_closed(self):
        cases = (
            ("truncated", lambda path: path.write_bytes(b"MZ"), "expected a Windows PE binary"),
            ("not-pe", lambda path: path.write_bytes(b"not a PE binary"), "expected a Windows PE binary"),
            ("missing", lambda path: path.unlink(), "No such file"),
        )
        for label, mutate, pattern in cases:
            with self.subTest(label=label):
                bins = self.root / f"bins-{label}"
                bins.mkdir()
                for binary in bundle.BINARIES:
                    (bins / binary).write_bytes(self.pe)
                mutate(bins / "p2wlan-relay.exe")
                output = self.root / f"out-{label}"
                with self.assertRaisesRegex((ValueError, FileNotFoundError), pattern):
                    bundle.package(bins, output, self.sha, self.version)
                self.assertFalse(output.exists())

    def test_permission_denied_output_fails_closed_without_archive(self):
        output = self.root / "readonly"
        output.mkdir()
        if os.name != "nt":
            output.chmod(0o555)
            try:
                with self.assertRaises(OSError):
                    bundle.package(self.bins, output, self.sha, self.version)
            finally:
                output.chmod(0o755)
        else:
            with mock.patch.object(bundle, "ZipFile", side_effect=PermissionError(errno.EACCES, "Permission denied")):
                with self.assertRaises(PermissionError):
                    bundle.package(self.bins, output, self.sha, self.version)
        self.assertFalse((output / bundle.ARCHIVE_NAME).exists())

    def test_documentation_matches_archive_name_and_entrypoints(self):
        doc = (bundle.REPO_ROOT / "docs/guides/windows-server.md").read_text(encoding="utf-8")
        self.assertIn(bundle.ARCHIVE_NAME, doc)
        self.assertIn("Windows x64", doc)
        self.assertIn("不是 Windows 服务安装器", doc)
        for expected in ("p2wlan-control.exe", "p2wlan-relay.exe", "p2wlan-config.exe", "run-native.ps1", "BUILD-METADATA.txt"):
            self.assertIn(expected, doc)


if __name__ == "__main__":
    unittest.main()
