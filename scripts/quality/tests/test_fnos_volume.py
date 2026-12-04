import importlib.util
import tempfile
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
