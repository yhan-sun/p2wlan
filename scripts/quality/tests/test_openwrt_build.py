from contextlib import redirect_stdout
from functools import partial
import hashlib
import http.client
from http.server import HTTPServer
import importlib.util
import io
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch
from urllib.error import HTTPError
from urllib.parse import urlsplit
from urllib.request import urlopen


SCRIPT = Path(__file__).resolve().parents[2] / "openwrt" / "build.py"
SPEC = importlib.util.spec_from_file_location("openwrt_build", SCRIPT)
OPENWRT_BUILD = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(OPENWRT_BUILD)

OPENWRT_DIR = SCRIPT.parent
sys.path.insert(0, str(OPENWRT_DIR))
try:
    VERIFY_SPEC = importlib.util.spec_from_file_location(
        "openwrt_verify_vm", OPENWRT_DIR / "verify_vm.py"
    )
    OPENWRT_VERIFY = importlib.util.module_from_spec(VERIFY_SPEC)
    VERIFY_SPEC.loader.exec_module(OPENWRT_VERIFY)
finally:
    sys.path.remove(str(OPENWRT_DIR))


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

    def patch_single_mirror(self):
        return patch.object(OPENWRT_BUILD, "mirror_candidates", return_value=[self.url])

    def test_existing_verified_file_skips_curl(self) -> None:
        payload = b"cached-openwrt-sdk"
        self.target.write_bytes(payload)
        with (
            patch.object(OPENWRT_BUILD.subprocess, "run") as run_mock,
            self.patch_single_mirror(),
        ):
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
            patch.object(OPENWRT_BUILD, "probe_archive_size", return_value=None),
            patch.object(OPENWRT_BUILD.time, "sleep"),
            self.patch_single_mirror(),
            redirect_stdout(io.StringIO()),
        ):
            OPENWRT_BUILD.download(self.url, self.target, sha256_bytes(payload))

        self.assertEqual(len(commands), 2)
        self.assertIn("--http1.1", commands[0][0])
        self.assertIn("--speed-time", commands[0][0])
        self.assertIn("--speed-limit", commands[0][0])
        self.assertNotIn("-C", commands[0][0])
        self.assertIn("-C", commands[1][0])
        self.assertLessEqual(
            commands[0][1], OPENWRT_BUILD.DOWNLOAD_MIRROR_DEADLINE_SECS + 15
        )
        self.assertGreaterEqual(
            commands[0][1], OPENWRT_BUILD.DOWNLOAD_MIRROR_DEADLINE_SECS + 13
        )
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
            patch.object(OPENWRT_BUILD, "probe_archive_size", return_value=None),
            patch.object(OPENWRT_BUILD.time, "sleep"),
            self.patch_single_mirror(),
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
            patch.object(OPENWRT_BUILD, "probe_archive_size", return_value=None),
            patch.object(OPENWRT_BUILD.time, "sleep"),
            self.patch_single_mirror(),
            redirect_stdout(io.StringIO()),
        ):
            with self.assertRaisesRegex(ValueError, "checksum mismatch"):
                OPENWRT_BUILD.download(self.url, self.target, sha256_bytes(b"expected"))

        self.assertEqual(attempts, OPENWRT_BUILD.DOWNLOAD_MAX_ATTEMPTS)
        self.assertFalse(self.target.exists())
        self.assertFalse(self.part.exists())

    def test_deadline_exhausted_raises_timeout_and_cleans_partial(self) -> None:
        clock = iter(
            [
                0.0,
                0.0,
                0.0,
                0.0,
                OPENWRT_BUILD.DOWNLOAD_MIRROR_DEADLINE_SECS + 1.0,
            ]
        )

        def fake_run(args, **_kwargs):
            self.part.write_bytes(b"partial")
            raise subprocess.TimeoutExpired(args, timeout=255)

        with (
            patch.object(OPENWRT_BUILD.subprocess, "run", side_effect=fake_run),
            patch.object(OPENWRT_BUILD, "probe_archive_size", return_value=None),
            patch.object(OPENWRT_BUILD.time, "monotonic", side_effect=lambda: next(clock)),
            patch.object(OPENWRT_BUILD.time, "sleep"),
            self.patch_single_mirror(),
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
            patch.object(OPENWRT_BUILD, "probe_archive_size", return_value=None),
            patch.object(OPENWRT_BUILD.time, "sleep"),
            self.patch_single_mirror(),
            redirect_stdout(io.StringIO()),
        ):
            with self.assertRaisesRegex(RuntimeError, "curl exit 92"):
                OPENWRT_BUILD.download(self.url, self.target, sha256_bytes(b"expected"))

        self.assertEqual(attempts, OPENWRT_BUILD.DOWNLOAD_MAX_ATTEMPTS)
        self.assertFalse(self.part.exists())
        self.assertFalse(self.target.exists())

    def test_mirror_fallback_downloads_from_second_mirror(self) -> None:
        payload = b"mirror-fallback-payload"
        mirror_urls = [
            self.url,
            "https://mirrors.tuna.tsinghua.edu.cn/openwrt/sdk.tar.zst",
        ]
        commands: list[list[str]] = []

        def fake_run(args, **_kwargs):
            command = list(args)
            commands.append(command)
            if command[command.index("-o") - 1] == self.url:
                raise subprocess.CalledProcessError(28, command)
            target = Path(command[command.index("-o") + 1])
            target.write_bytes(payload)

        with (
            patch.object(OPENWRT_BUILD.subprocess, "run", side_effect=fake_run),
            patch.object(OPENWRT_BUILD, "probe_archive_size", return_value=None),
            patch.object(OPENWRT_BUILD, "mirror_candidates", return_value=mirror_urls),
            patch.object(OPENWRT_BUILD.time, "sleep"),
            redirect_stdout(io.StringIO()),
        ):
            OPENWRT_BUILD.download(self.url, self.target, sha256_bytes(payload))

        self.assertEqual(len(commands), OPENWRT_BUILD.DOWNLOAD_MAX_ATTEMPTS + 1)
        self.assertEqual(commands[0][commands[0].index("-o") - 1], self.url)
        self.assertEqual(commands[-1][commands[-1].index("-o") - 1], mirror_urls[1])
        self.assertEqual(self.target.read_bytes(), payload)
        self.assertFalse(self.part.exists())

    def test_chunked_download_uses_resumable_ranged_requests(self) -> None:
        payload = b"x" * 100
        commands: list[list[str]] = []

        def fake_run(args, **_kwargs):
            command = list(args)
            commands.append(command)
            start = int(command[command.index("-r") + 1].split("-")[0])
            target = Path(command[command.index("-o") + 1])
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(payload[start:])

        with (
            patch.object(OPENWRT_BUILD.subprocess, "run", side_effect=fake_run),
            patch.object(OPENWRT_BUILD, "probe_archive_size", return_value=len(payload)),
            patch.object(OPENWRT_BUILD.time, "sleep"),
            self.patch_single_mirror(),
            redirect_stdout(io.StringIO()),
        ):
            OPENWRT_BUILD.download(self.url, self.target, sha256_bytes(payload))

        self.assertEqual(len(commands), 1)
        self.assertIn("--append", commands[0])
        self.assertIn("-r", commands[0])
        self.assertIn("0-99", commands[0])
        self.assertEqual(self.target.read_bytes(), payload)
        self.assertFalse((self.root / (self.target.name + ".chunks")).exists())

    def test_mirror_candidates_use_verified_release_mirrors(self) -> None:
        candidates = OPENWRT_BUILD.mirror_candidates(self.url)
        self.assertEqual(candidates[0], self.url)
        hosts = [urlsplit(candidate).netloc for candidate in candidates]
        self.assertEqual(len(hosts), len(set(hosts)))
        self.assertTrue(
            {
                "mirrors.tuna.tsinghua.edu.cn",
                "mirrors.nju.edu.cn",
                "mirror.sjtu.edu.cn",
            }.issubset(hosts)
        )
        self.assertNotIn("mirrors.ustc.edu.cn", hosts)
        for candidate in candidates[1:]:
            parsed = urlsplit(candidate)
            self.assertEqual(parsed.scheme, "https")
            self.assertEqual(parsed.path, "/openwrt" + urlsplit(self.url).path)
        mirror_first = OPENWRT_BUILD.mirror_candidates(self.url, primary_first=False)
        self.assertEqual(mirror_first[-1], self.url)
        self.assertNotEqual(mirror_first[0], self.url)

    def test_fallback_mirror_gets_fresh_deadline_budget(self) -> None:
        mirror_urls = [
            self.url,
            "https://mirrors.tuna.tsinghua.edu.cn/openwrt/sdk.tar.zst",
        ]
        seen: list[tuple[str, float]] = []

        def fake_with_fallbacks(url, path, _expected, deadline):
            seen.append((url, deadline))
            if url == self.url:
                raise TimeoutError("primary stalled")
            path.write_bytes(b"fresh-budget-payload")

        with (
            patch.object(OPENWRT_BUILD, "mirror_candidates", return_value=mirror_urls),
            patch.object(
                OPENWRT_BUILD, "_download_with_fallbacks", side_effect=fake_with_fallbacks
            ),
            patch.object(
                OPENWRT_BUILD.time, "monotonic", side_effect=[0.0, 0.0, 500.0]
            ),
        ):
            OPENWRT_BUILD.download(
                self.url, self.target, sha256_bytes(b"fresh-budget-payload")
            )

        self.assertEqual(len(seen), 2)
        self.assertEqual(seen[0][1], OPENWRT_BUILD.DOWNLOAD_MIRROR_DEADLINE_SECS)
        self.assertGreater(seen[1][1], seen[0][1])

    def test_feed_cache_reuses_cached_file_and_rejects_path_escape(self) -> None:
        cache = self.root / "deps"
        relative = "releases/24.10.8/packages/x86_64/base/ip-full_6.11.0-r1_x86_64.ipk"
        cached = cache / relative
        cached.parent.mkdir(parents=True)
        cached.write_bytes(b"cached-feed")
        with patch.object(OPENWRT_BUILD.subprocess, "run") as run_mock:
            result = OPENWRT_BUILD.fetch_openwrt_file(relative, cache)
        self.assertEqual(result, cached)
        run_mock.assert_not_called()
        for invalid in (
            "../escape",
            "/releases/x",
            "releases/../x",
            "other/x",
            "releases//x",
            "releases/x\\y",
        ):
            with self.assertRaises(ValueError):
                OPENWRT_BUILD.fetch_openwrt_file(invalid, cache)

    def test_feed_cache_prefers_mirrors_and_falls_back_on_curl_failure(self) -> None:
        cache = self.root / "deps"
        relative = "releases/24.10.8/packages/x86_64/base/ip-full_6.11.0-r1_x86_64.ipk"
        payload = b"feed-package"
        calls: list[list[str]] = []

        def fake_run(command, **_kwargs):
            args = list(command)
            calls.append(args)
            url = args[args.index("-o") - 1]
            output = Path(args[args.index("-o") + 1])
            if "mirrors.tuna.tsinghua.edu.cn" in url:
                return subprocess.CompletedProcess(args, 22, "", "403")
            output.write_bytes(payload)
            return subprocess.CompletedProcess(args, 0, "", "")

        with (
            patch.object(OPENWRT_BUILD.subprocess, "run", side_effect=fake_run),
            patch.object(OPENWRT_BUILD.time, "sleep"),
        ):
            result = OPENWRT_BUILD.fetch_openwrt_file(relative, cache)
        self.assertEqual(result, cache / relative)
        self.assertEqual(result.read_bytes(), payload)
        self.assertGreaterEqual(len(calls), 2)
        first_url = calls[0][calls[0].index("-o") - 1]
        self.assertIn("mirrors.tuna.tsinghua.edu.cn", first_url)
        self.assertNotIn("downloads.openwrt.org", first_url)
        self.assertFalse(result.with_name(result.name + ".part").exists())
        with patch.object(OPENWRT_BUILD.subprocess, "run") as rerun:
            OPENWRT_BUILD.fetch_openwrt_file(relative, cache)
        rerun.assert_not_called()

    def test_feed_cache_sticks_to_selected_mirror_snapshot(self) -> None:
        cache = self.root / "deps"
        first = "releases/24.10.8/packages/x86_64/base/ip-full_6.11.0-r1_x86_64.ipk"
        second = "releases/24.10.8/packages/x86_64/base/Packages.gz"
        calls: list[list[str]] = []

        def fake_run(command, **_kwargs):
            args = list(command)
            calls.append(args)
            url = args[args.index("-o") - 1]
            output = Path(args[args.index("-o") + 1])
            if "mirrors.tuna.tsinghua.edu.cn" in url:
                return subprocess.CompletedProcess(args, 22, "", "403")
            output.write_bytes(b"selected-mirror-bytes")
            return subprocess.CompletedProcess(args, 0, "", "")

        with (
            patch.object(OPENWRT_BUILD.subprocess, "run", side_effect=fake_run),
            patch.object(OPENWRT_BUILD.time, "sleep"),
        ):
            OPENWRT_BUILD.fetch_openwrt_file(first, cache)
            first_calls = len(calls)
            OPENWRT_BUILD.fetch_openwrt_file(second, cache)
        selected = (cache / OPENWRT_BUILD.DOWNLOAD_MIRROR_MARKER).read_text().strip()
        self.assertEqual(selected, "mirrors.nju.edu.cn")
        second_calls = calls[first_calls:]
        self.assertEqual(len(second_calls), 1)
        selected_url = second_calls[0][second_calls[0].index("-o") - 1]
        self.assertEqual(urlsplit(selected_url).netloc, selected)
        self.assertEqual((cache / second).read_bytes(), b"selected-mirror-bytes")

    def test_feed_cache_propagates_missing_file_404(self) -> None:
        cache = self.root / "deps"
        relative = "releases/25.12.5/packages/aarch64_generic/video/packages.adb.asc"

        def fake_run(command, **_kwargs):
            args = list(command)
            return subprocess.CompletedProcess(args, 22, "404", "")

        with (
            patch.object(OPENWRT_BUILD.subprocess, "run", side_effect=fake_run),
            patch.object(OPENWRT_BUILD.time, "sleep"),
        ):
            with self.assertRaises(FileNotFoundError):
                OPENWRT_BUILD.fetch_openwrt_file(relative, cache)
        self.assertFalse((cache / relative).exists())
        self.assertFalse((cache / relative).with_name(relative.rsplit("/", 1)[1] + ".part").exists())

    def test_local_feed_server_serves_cached_release_and_blocks_traversal(self) -> None:
        cache = self.root / "deps"
        relative = "releases/25.12.5/packages/x86_64/base/packages.adb"
        cached = cache / relative
        cached.parent.mkdir(parents=True)
        payload = b"adb-index-bytes"
        cached.write_bytes(payload)
        public = self.root / "public"
        public.mkdir()
        (public / "key.pub").write_bytes(b"pub")
        server = HTTPServer(
            ("127.0.0.1", 0),
            partial(
                OPENWRT_VERIFY.QuietHandler,
                directory=str(public),
                cache_dir=cache,
            ),
        )
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            with patch.object(OPENWRT_BUILD.subprocess, "run") as run_mock:
                with urlopen(
                    f"http://127.0.0.1:{server.server_port}/openwrt/{relative}",
                    timeout=10,
                ) as response:
                    self.assertEqual(response.status, 200)
                    self.assertEqual(response.read(), payload)
                with urlopen(
                    f"http://127.0.0.1:{server.server_port}/key.pub", timeout=10
                ) as response:
                    self.assertEqual(response.read(), b"pub")
                connection = http.client.HTTPConnection(
                    "127.0.0.1", server.server_port, timeout=10
                )
                connection.request("GET", "/openwrt/releases/../secret")
                invalid = connection.getresponse()
                invalid.read()
                self.assertEqual(invalid.status, 404)
                connection.close()
                run_mock.assert_not_called()
            with patch.object(
                OPENWRT_VERIFY,
                "fetch_openwrt_file",
                side_effect=FileNotFoundError("not found"),
            ):
                with self.assertRaises(HTTPError) as caught:
                    urlopen(
                        f"http://127.0.0.1:{server.server_port}/openwrt/releases/missing",
                        timeout=10,
                    )
                self.assertEqual(caught.exception.code, 404)
        finally:
            server.shutdown()
            server.server_close()
            thread.join(timeout=5)


class OpenWrtVmInstallTests(unittest.TestCase):
    def test_openwrt_dependency_parser_reads_recipe(self) -> None:
        dependencies = OPENWRT_VERIFY.openwrt_dependencies()
        self.assertEqual(dependencies, ["kmod-tun", "ip-full", "jsonfilter"])
        with tempfile.TemporaryDirectory() as directory:
            recipe = Path(directory) / "Makefile"
            recipe.write_text("define Package/p2wlan\n  DEPENDS:=+foo +bar\nendef\n")
            self.assertEqual(OPENWRT_VERIFY.openwrt_dependencies(recipe), ["foo", "bar"])
            recipe.write_text("define Package/p2wlan\n  PKGARCH:=all\nendef\n")
            with self.assertRaises(ValueError):
                OPENWRT_VERIFY.openwrt_dependencies(recipe)
            with self.assertRaises(ValueError):
                OPENWRT_VERIFY.openwrt_dependencies(Path(directory) / "missing")

    def test_apk_untrusted_exception_is_scoped_to_local_offline_install(self) -> None:
        dependencies = OPENWRT_VERIFY.openwrt_dependencies()
        commands = OPENWRT_VERIFY.openwrt_install_commands(
            "25.12", "/tmp/p2wlan-openwrt-25.12-x64.apk", dependencies
        )
        self.assertEqual(len(commands), 2)
        remote_dependencies, local_package = commands
        self.assertTrue(remote_dependencies.startswith("apk add "))
        self.assertNotIn("--allow-untrusted", remote_dependencies)
        self.assertNotIn("--no-network", remote_dependencies)
        for dependency in dependencies:
            self.assertIn(dependency, remote_dependencies)
        self.assertEqual(
            local_package,
            "apk add --no-network --allow-untrusted /tmp/p2wlan-openwrt-25.12-x64.apk",
        )
        opkg_commands = OPENWRT_VERIFY.openwrt_install_commands(
            "24.10", "/tmp/p2wlan-openwrt-24.10-x64.ipk", dependencies
        )
        self.assertEqual(
            opkg_commands, ["opkg install /tmp/p2wlan-openwrt-24.10-x64.ipk"]
        )


class OpenWrtWorkflowTests(unittest.TestCase):
    def test_dependency_cache_saves_only_after_vm_verification_success(self) -> None:
        workflow = (SCRIPT.parents[2] / ".github" / "workflows" / "openwrt.yml").read_text()
        self.assertIn("id: openwrt-verify", workflow)
        self.assertNotIn("openwrt-deps-v1-", workflow)
        self.assertGreaterEqual(workflow.count("openwrt-deps-v2-"), 2)
        restore_block = workflow.split(
            "      - name: Restore OpenWrt dependency cache", 1
        )[1].split("\n      - name:", 1)[0]
        self.assertIn("openwrt-deps-v2-", restore_block)
        save_block = workflow.split(
            "      - name: Save OpenWrt dependency cache", 1
        )[1].split("\n      - name:", 1)[0]
        self.assertNotIn("always()", save_block)
        self.assertIn("steps.openwrt-verify.outcome == 'success'", save_block)
        self.assertIn("steps.openwrt-deps-cache.outputs.cache-hit != 'true'", save_block)


if __name__ == "__main__":
    unittest.main()
