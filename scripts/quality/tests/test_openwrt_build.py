from contextlib import redirect_stdout
import hashlib
import importlib.util
import io
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[2] / "openwrt" / "build.py"
SPEC = importlib.util.spec_from_file_location("openwrt_build", SCRIPT)
OPENWRT_BUILD = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(OPENWRT_BUILD)


def sha256_bytes(payload: bytes) -> str:
    return hashlib.sha256(payload).hexdigest()


class OpenWrtDownloadTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.target = self.root / "openwrt-sdk.tar.zst"
        self.part = self.target.with_suffix(".zst.part")
        self.url = "https://downloads.openwrt.org/releases/25.12.5/targets/x86/64/sdk.tar.zst"

    def test_existing_verified_file_skips_curl(self) -> None:
        payload = b"cached-openwrt-sdk"
        self.target.write_bytes(payload)
        with patch.object(OPENWRT_BUILD.subprocess, "run") as run_mock:
            OPENWRT_BUILD.download(self.url, self.target, sha256_bytes(payload))
        run_mock.assert_not_called()

    def test_resumes_partial_download_after_http2_or_speed_abort(self) -> None:
        first_half = b"first-half-"
        second_half = b"second-half"
        payload = first_half + second_half
        commands: list[tuple[list[str], int | None]] = []

        def fake_run(args, **_kwargs):
            cmd = list(args)
            commands.append((cmd, _kwargs.get("timeout")))
            if len(commands) == 1:
                self.part.write_bytes(first_half)
                raise subprocess.CalledProcessError(92, cmd)
            self.part.write_bytes(self.part.read_bytes() + second_half)

        with (
            patch.object(OPENWRT_BUILD.subprocess, "run", side_effect=fake_run),
            patch.object(OPENWRT_BUILD.time, "sleep"),
            redirect_stdout(io.StringIO()),
        ):
            OPENWRT_BUILD.download(self.url, self.target, sha256_bytes(payload))

        self.assertEqual(len(commands), 2)
        self.assertIn("--http1.1", commands[0][0])
        self.assertIn("--speed-time", commands[0][0])
        self.assertIn("--speed-limit", commands[0][0])
        self.assertNotIn("-C", commands[0][0])
        self.assertIn("-C", commands[1][0])
        self.assertEqual(commands[0][1], OPENWRT_BUILD.DOWNLOAD_ATTEMPT_TIMEOUT_SECS + 15)
        self.assertEqual(self.target.read_bytes(), payload)
        self.assertFalse(self.part.exists())

    def test_range_error_exit_33_resets_partial_file(self) -> None:
        payload = b"fresh-sdk-payload"
        calls: list[list[str]] = []

        def fake_run(args, **_kwargs):
            cmd = list(args)
            calls.append(cmd)
            if len(calls) == 1:
                self.part.write_bytes(b"stale-prefix")
                raise subprocess.CalledProcessError(28, cmd)
            if len(calls) == 2:
                raise subprocess.CalledProcessError(33, cmd)
            self.part.write_bytes(payload)

        with (
            patch.object(OPENWRT_BUILD.subprocess, "run", side_effect=fake_run),
            patch.object(OPENWRT_BUILD.time, "sleep"),
            redirect_stdout(io.StringIO()),
        ):
            OPENWRT_BUILD.download(self.url, self.target, sha256_bytes(payload))

        self.assertEqual(len(calls), 3)
        self.assertIn("-C", calls[1])
        self.assertNotIn("-C", calls[2])
        self.assertEqual(self.target.read_bytes(), payload)
        self.assertFalse(self.part.exists())

    def test_checksum_mismatch_retries_then_raises_value_error(self) -> None:
        attempts = 0

        def fake_run(_args, **_kwargs):
            nonlocal attempts
            attempts += 1
            self.part.write_bytes(b"corrupt")

        with (
            patch.object(OPENWRT_BUILD.subprocess, "run", side_effect=fake_run),
            patch.object(OPENWRT_BUILD.time, "sleep"),
            redirect_stdout(io.StringIO()),
        ):
            with self.assertRaisesRegex(ValueError, "checksum mismatch"):
                OPENWRT_BUILD.download(self.url, self.target, sha256_bytes(b"expected"))

        self.assertEqual(attempts, OPENWRT_BUILD.DOWNLOAD_MAX_ATTEMPTS)
        self.assertFalse(self.target.exists())
        self.assertFalse(self.part.exists())

    def test_deadline_exhausted_raises_timeout_and_cleans_partial(self) -> None:
        clock = iter([0.0, 0.0, 0.0, OPENWRT_BUILD.DOWNLOAD_TOTAL_DEADLINE_SECS + 1.0])

        def fake_run(args, **_kwargs):
            self.part.write_bytes(b"partial")
            raise subprocess.TimeoutExpired(args, timeout=255)

        with (
            patch.object(OPENWRT_BUILD.subprocess, "run", side_effect=fake_run),
            patch.object(OPENWRT_BUILD.time, "monotonic", side_effect=lambda: next(clock)),
            patch.object(OPENWRT_BUILD.time, "sleep"),
            redirect_stdout(io.StringIO()),
        ):
            with self.assertRaisesRegex(TimeoutError, "budget exhausted"):
                OPENWRT_BUILD.download(self.url, self.target, sha256_bytes(b"expected"))

        self.assertFalse(self.part.exists())
        self.assertFalse(self.target.exists())

    def test_exhausted_attempts_raises_runtime_error_and_cleans_partial(self) -> None:
        attempts = 0

        def fake_run(args, **_kwargs):
            nonlocal attempts
            attempts += 1
            self.part.write_bytes(b"partial")
            raise subprocess.CalledProcessError(92, list(args))

        with (
            patch.object(OPENWRT_BUILD.subprocess, "run", side_effect=fake_run),
            patch.object(OPENWRT_BUILD.time, "sleep"),
            redirect_stdout(io.StringIO()),
        ):
            with self.assertRaisesRegex(RuntimeError, "curl exit 92"):
                OPENWRT_BUILD.download(self.url, self.target, sha256_bytes(b"expected"))

        self.assertEqual(attempts, OPENWRT_BUILD.DOWNLOAD_MAX_ATTEMPTS)
        self.assertFalse(self.part.exists())
        self.assertFalse(self.target.exists())


if __name__ == "__main__":
    unittest.main()
