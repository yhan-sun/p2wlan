import contextlib
import errno
import importlib.util
import io
import os
import sys
import tempfile
from unittest import mock
import unittest
from pathlib import Path


script = Path(__file__).resolve().parents[3] / "deploy/fnos/check-volume.py"
spec = importlib.util.spec_from_file_location("fnos_volume", script)
fnos_volume = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fnos_volume)


class FnosVolumeTests(unittest.TestCase):
    def test_mountinfo_decodes_linux_path_escapes(self):
        mountinfo = (
            "35 25 0:33 / /vol1 rw - btrfs /dev/fixture rw\n"
            r"36 25 0:34 / /storage/Some\040Volume\134X rw - zfs fixture rw"
        )
        self.assertEqual(
            fnos_volume.mount_points(mountinfo), {Path("/vol1"): "btrfs", Path("/storage/Some Volume\\X"): "zfs"}
        )

    def test_uses_mounted_storage_without_creating_directory(self):
        with tempfile.TemporaryDirectory() as temp:
            volume = Path(temp).resolve()
            result = fnos_volume.deployment_path(volume, "p2wlan", {volume: "ext4"})
            self.assertEqual(result, volume / "p2wlan")
            self.assertFalse(result.exists())

    def test_rejects_unmounted_volume_and_system_root(self):
        with tempfile.TemporaryDirectory() as temp:
            with self.assertRaisesRegex(ValueError, "not mounted"):
                fnos_volume.deployment_path(Path(temp), "p2wlan", {Path("/"): "ext4"})
        with self.assertRaisesRegex(ValueError, "not mounted"):
            fnos_volume.deployment_path(Path("/"), "p2wlan", {Path("/"): "ext4"})

    def test_rejects_path_escape_and_symlink(self):
        with tempfile.TemporaryDirectory() as temp:
            volume = Path(temp).resolve()
            (volume / "p2wlan").symlink_to("/tmp", target_is_directory=True)
            with self.assertRaisesRegex(ValueError, "symlink"):
                fnos_volume.deployment_path(volume, "p2wlan", {volume: "ext4"})
            for invalid in (".", "..", "../outside", "nested/dir", ""):
                with self.subTest(invalid=invalid), self.assertRaisesRegex(ValueError, "single directory"):
                    fnos_volume.deployment_path(volume, invalid, {volume: "ext4"})

    def test_rejects_temporary_storage_and_a_nested_mount(self):
        with tempfile.TemporaryDirectory() as temp:
            volume = Path(temp).resolve()
            with self.assertRaisesRegex(ValueError, "storage volume"):
                fnos_volume.deployment_path(volume, "p2wlan", {volume: "tmpfs"})
            with self.assertRaisesRegex(ValueError, "separate mount"):
                fnos_volume.deployment_path(
                    volume, "p2wlan", {volume: "ext4", volume / "p2wlan": "btrfs"}
                )

    def test_spaces_and_chinese_volume_paths_are_supported(self):
        mountinfo = r"40 25 0:40 / /storage/我的\040数据\134区 rw - btrfs fixture rw" + "\n"
        self.assertEqual(
            fnos_volume.mount_points(mountinfo),
            {Path("/storage/我的 数据\\区"): "btrfs"},
        )
        with tempfile.TemporaryDirectory(prefix="fnos 卷 中文 ") as temp:
            volume = Path(temp).resolve()
            self.assertIn(" ", str(volume))
            self.assertIn("中文", str(volume))
            result = fnos_volume.deployment_path(volume, "p2wlan", {volume: "btrfs"})
            self.assertEqual(result, volume / "p2wlan")
            self.assertFalse(result.exists())

    def test_rejects_spaces_or_chinese_directory_name(self):
        with tempfile.TemporaryDirectory() as temp:
            volume = Path(temp).resolve()
            for invalid in ("含 空格", "中文目录"):
                with self.subTest(invalid=invalid), self.assertRaisesRegex(ValueError, "single directory"):
                    fnos_volume.deployment_path(volume, invalid, {volume: "ext4"})

    def _main_result(self, argv, read_text):
        stdout, stderr = io.StringIO(), io.StringIO()
        with mock.patch.object(sys, "argv", argv), \
             mock.patch.object(fnos_volume.Path, "read_text", **read_text), \
             contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            code = fnos_volume.main()
        return code, stdout.getvalue(), stderr.getvalue()

    def test_cli_accepts_space_and_chinese_volume_from_mountinfo(self):
        with tempfile.TemporaryDirectory(prefix="fnos 卷 中文 ") as temp:
            volume = Path(temp).resolve()
            escaped = str(volume).replace("\\", r"\134").replace(" ", r"\040")
            line = f"41 25 0:41 / {escaped} rw - btrfs fixture rw\n"
            code, out, err = self._main_result(
                ["check-volume.py", str(volume)], {"return_value": line}
            )
            self.assertEqual((code, out, err), (0, f"{volume / 'p2wlan'}\n", ""))
            self.assertFalse((volume / "p2wlan").exists())

    def test_missing_corrupt_or_permission_mountinfo_fail_cleanly(self):
        errors = (
            FileNotFoundError(errno.ENOENT, "No such file or directory"),
            PermissionError(errno.EACCES, "Permission denied"),
            ValueError("invalid mountinfo"),
        )
        for error in errors:
            with self.subTest(error=type(error).__name__):
                code, out, err = self._main_result(
                    ["check-volume.py", "/vol1"], {"side_effect": error}
                )
                self.assertEqual(code, 1)
                self.assertEqual(out, "")
                self.assertIn("fnOS volume check failed", err)
                self.assertNotIn("Traceback", err)
        code, out, err = self._main_result(
            ["check-volume.py", "/vol1"], {"return_value": "corrupt line without fields\n"}
        )
        self.assertEqual((code, out), (1, ""))
        self.assertIn("fnOS volume check failed", err)
        self.assertNotIn("Traceback", err)

    def test_target_lookup_permission_error_propagates(self):
        with tempfile.TemporaryDirectory() as temp:
            volume = Path(temp).resolve()
            target = volume / "p2wlan"
            original = Path.lstat

            def deny_target(path):
                if path == target:
                    raise PermissionError(errno.EACCES, "Permission denied", str(path))
                return original(path)

            with mock.patch.object(Path, "lstat", deny_target):
                with self.assertRaises(PermissionError):
                    fnos_volume.deployment_path(volume, "p2wlan", {volume: "btrfs"})

    @unittest.skipIf(os.name == "nt", "POSIX directory permission semantics")
    def test_permission_denied_volume_fails_closed(self):
        with tempfile.TemporaryDirectory() as temp:
            volume = Path(temp).resolve()
            volume.chmod(0o000)
            try:
                if os.access(volume, os.X_OK):
                    self.skipTest("process can traverse mode 000 directories")
                with self.assertRaises(PermissionError):
                    fnos_volume.deployment_path(volume, "p2wlan", {volume: "btrfs"})
            finally:
                volume.chmod(0o700)
