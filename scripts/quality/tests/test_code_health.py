import contextlib
import io
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import check_code_health as health


class CodeHealthTests(unittest.TestCase):
    def test_production_boundary(self):
        limit = health.RUST_PRODUCTION_MAX_BYTES
        self.assertEqual(health.validate_sizes({"src/core.rs": limit}, {}), [])
        self.assertEqual(len(health.validate_sizes({"src/core.rs": limit + 1}, {})), 1)

    def test_test_file_boundary(self):
        limit = health.RUST_TEST_MAX_BYTES
        for path in ["src/tests.rs", "src/tests/scenario.rs", "tests/end_to_end.rs", "src/test_codec.rs"]:
            with self.subTest(path=path):
                self.assertEqual(health.validate_sizes({path: limit}, {}), [])
                self.assertEqual(len(health.validate_sizes({path: limit + 1}, {})), 1)

    def test_test_like_name_does_not_exempt_production(self):
        self.assertFalse(health.is_rust_test("src/testsupport/core.rs"))
        self.assertFalse(health.is_rust_test("src/latest.rs"))

    def test_legacy_growth_fails(self):
        self.assertEqual(len(health.validate_sizes({"src/old.rs": 200_001}, {"src/old.rs": 200_000})), 1)

    def test_legacy_shrink_passes(self):
        self.assertEqual(health.validate_sizes({"src/old.rs": 150_000}, {"src/old.rs": 200_000}), [])

    def test_regrowth_below_static_ceiling_still_fails(self):
        errors = health.validate_sizes({"src/old.rs": 160_000}, {"src/old.rs": 200_000}, {"src/old.rs": 150_000})
        self.assertEqual(len(errors), 1)
        self.assertIn("150000", errors[0])

    def test_smaller_reviewed_ceiling_also_applies(self):
        self.assertEqual(len(health.validate_sizes({"src/old.rs": 160_000}, {"src/old.rs": 155_000}, {"src/old.rs": 180_000})), 1)

    def test_new_legacy_file_is_rejected(self):
        errors = health.validate_sizes({"src/new.rs": 150_000}, {"src/new.rs": 150_000}, {})
        self.assertIn("no file in the base revision", errors[0])

    def test_missing_legacy_file_is_reported(self):
        self.assertIn("missing", health.validate_sizes({}, {"src/old.rs": 200_000})[0])

    def test_completed_split_must_remove_exception(self):
        errors = health.validate_sizes({"src/old.rs": 80}, {"src/old.rs": 200_000})
        self.assertIn("obsolete", errors[0])

    def test_crlf_does_not_change_budget(self):
        self.assertEqual(health.source_size(b"a\nb\n"), health.source_size(b"a\r\nb\r\n"))
        self.assertEqual(health.source_size("网络".encode()), 6)

    def test_only_tracked_rust_sources_are_counted(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            subprocess.run(["git", "init", "-q", str(root)], check=True)
            (root / "tracked.rs").write_bytes(b"a\r\nb\r\n")
            (root / "untracked.rs").write_text("ignored")
            (root / "tracked.txt").write_text("ignored")
            subprocess.run(["git", "add", "tracked.rs", "tracked.txt"], cwd=root, check=True)
            self.assertEqual(health.tracked_sizes(root), {"tracked.rs": 4})

    def test_committed_crlf_baseline_is_normalized_like_worktree(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            subprocess.run(["git", "init", "-q", str(root)], check=True)
            subprocess.run(["git", "config", "core.autocrlf", "false"], cwd=root, check=True)
            (root / "old.rs").write_bytes(b"a\r\nb\r\n")
            subprocess.run(["git", "add", "old.rs"], cwd=root, check=True)
            subprocess.run(["git", "-c", "user.name=Quality Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false", "commit", "-qm", "baseline"], cwd=root, check=True)
            with patch.object(health, "LEGACY_RUST_BYTE_CEILINGS", {"old.rs": 6}):
                self.assertEqual(health.base_sizes(root, "HEAD"), {"old.rs": 4})

    def test_invalid_base_ref_fails_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            subprocess.run(["git", "init", "-q", str(root)], check=True)
            with self.assertRaises(subprocess.CalledProcessError):
                health.base_sizes(root, "not-a-commit")


class CodeHealthHardeningTests(unittest.TestCase):
    def setUp(self):
        self._temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self._temporary.cleanup)
        self.root = Path(self._temporary.name) / "repo"
        self.root.mkdir()
        self._git("init", "-q")
        self._git("config", "user.email", "test@example.com")
        self._git("config", "user.name", "Quality Tests")
        self._git("config", "core.autocrlf", "false")
        self._git("config", "commit.gpgsign", "false")

    def _git(self, *args, input_bytes=None):
        return subprocess.run(
            ["git", *args],
            cwd=self.root,
            input=input_bytes,
            check=True,
            capture_output=True,
        ).stdout

    def _write_bytes(self, relative, content):
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)

    def _symlink(self, source, target, target_is_directory=False):
        try:
            os.symlink(str(source), str(target), target_is_directory=target_is_directory)
        except (OSError, NotImplementedError) as error:
            self.skipTest(f"symbolic links are unavailable: {error}")

    def test_rejects_tracked_symlink_to_inside_repo_file(self):
        self._write_bytes("real.rs", b"fn main() {}\n")
        self._symlink("real.rs", self.root / "alias.rs")
        self._git("add", "--", "real.rs", "alias.rs")
        with self.assertRaisesRegex(ValueError, r"alias\.rs.*symlink"):
            health.tracked_sizes(self.root)

    def test_rejects_tracked_symlink_to_outside_repo_file(self):
        with tempfile.TemporaryDirectory() as outside_directory:
            outside = Path(outside_directory) / "outside.rs"
            outside.write_bytes(b"outside source must never be read")
            self._symlink(outside, self.root / "escape.rs")
            self._git("add", "--", "escape.rs")
            with self.assertRaisesRegex(ValueError, r"escape\.rs.*symlink"):
                health.tracked_sizes(self.root)

    def test_rejects_broken_tracked_symlink(self):
        self._symlink("missing-target", self.root / "broken.rs")
        self._git("add", "--", "broken.rs")
        with self.assertRaisesRegex(ValueError, r"broken\.rs.*symlink"):
            health.tracked_sizes(self.root)

    def test_rejects_parent_directory_symlink_escape(self):
        self._write_bytes("linked/child.rs", b"inside")
        self._git("add", "--", "linked/child.rs")
        with tempfile.TemporaryDirectory() as outside_directory:
            outside_child = Path(outside_directory) / "child.rs"
            outside_child.write_bytes(b"outside")
            (self.root / "linked" / "child.rs").unlink()
            (self.root / "linked").rmdir()
            self._symlink(
                outside_directory,
                self.root / "linked",
                target_is_directory=True,
            )
            with self.assertRaisesRegex(ValueError, r"linked[/\\]child\.rs.*symlink"):
                health.tracked_sizes(self.root)

    def test_rejects_invalid_utf8_rust_source(self):
        self._write_bytes("bad.rs", b"fn main() {}\n\xff")
        self._git("add", "--", "bad.rs")
        with self.assertRaisesRegex(ValueError, r"bad\.rs.*UTF-8"):
            health.tracked_sizes(self.root)
        with self.assertRaisesRegex(ValueError, r"UTF-8"):
            health.source_size(b"\xff")

    def test_main_fails_closed_with_clear_utf8_error(self):
        self._write_bytes("bad.rs", b"\xff")
        self._git("add", "--", "bad.rs")
        stderr = io.StringIO()
        with patch.object(health, "ROOT", self.root), contextlib.redirect_stderr(stderr):
            result = health.main([])
        self.assertEqual(result, 1)
        self.assertIn("bad.rs", stderr.getvalue())
        self.assertIn("UTF-8", stderr.getvalue())

    def test_utf8_and_space_unicode_paths_are_counted(self):
        relative = "src/连接 runtime.rs"
        content = "网络\n".encode("utf-8")
        self._write_bytes(relative, content)
        self._git("add", "--", relative)
        sizes = health.tracked_sizes(self.root)
        normalized = {Path(path).as_posix(): size for path, size in sizes.items()}
        self.assertEqual(normalized, {relative: len(content)})

    def test_base_sizes_checks_git_tree_modes(self):
        self._write_bytes("old.rs", b"a\r\nb\r\n")
        self._write_bytes("exec.rs", b"fn main() {}\n")
        self._git("add", "--", "old.rs", "exec.rs")
        self._git("update-index", "--chmod=+x", "exec.rs")
        blob = self._git(
            "hash-object", "-w", "--stdin", input_bytes=b"../../outside.rs"
        ).decode("ascii").strip()
        self._git("update-index", "--add", "--cacheinfo", f"120000,{blob},link.rs")
        self._git("commit", "-qm", "baseline")
        with patch.object(
            health,
            "LEGACY_RUST_BYTE_CEILINGS",
            {"old.rs": 100, "exec.rs": 100, "link.rs": 100},
        ):
            sizes = health.base_sizes(self.root, "HEAD")
        self.assertEqual(
            sizes,
            {"old.rs": 4, "exec.rs": len(b"fn main() {}\n")},
        )

    def test_base_sizes_rejects_invalid_utf8_rust_source(self):
        self._write_bytes("bad.rs", b"\xff\xfe")
        self._git("add", "--", "bad.rs")
        self._git("commit", "-qm", "baseline")
        with patch.object(
            health, "LEGACY_RUST_BYTE_CEILINGS", {"bad.rs": 100}
        ), self.assertRaisesRegex(ValueError, r"bad\.rs.*UTF-8"):
            health.base_sizes(self.root, "HEAD")

    def test_rejects_git_index_symlink_even_with_regular_worktree_file(self):
        blob = self._git(
            "hash-object", "-w", "--stdin", input_bytes=b"real.rs"
        ).decode("ascii").strip()
        self._git("update-index", "--add", "--cacheinfo", f"120000,{blob},link.rs")
        # A checkout with core.symlinks=false materializes the link as a
        # regular file, which must not be counted as Rust source.
        self._write_bytes("link.rs", b"real.rs")
        with self.assertRaisesRegex(ValueError, r"link\.rs.*symlink"):
            health.tracked_sizes(self.root)

    def test_windows_junction_component_is_rejected(self):
        if os.name != "nt":
            self.skipTest("Windows junctions are only available on Windows")
        self._write_bytes("real/child.rs", b"fn main() {}\n")
        self._git("add", "--", "real/child.rs")
        self._git("update-index", "--force-remove", "real/child.rs")
        with tempfile.TemporaryDirectory() as outside_directory:
            outside_child = Path(outside_directory) / "child.rs"
            outside_child.write_bytes(b"outside")
            junction = self.root / "linked"
            imports = subprocess.run(
                ["cmd", "/c", "mklink", "/J", str(junction), str(outside_directory)],
                capture_output=True,
            )
            if imports.returncode != 0:
                self.skipTest("cannot create a Windows junction")
            self._git("add", "--", "linked/child.rs")
            with self.assertRaisesRegex(ValueError, r"linked[/\\]child\.rs.*symlink"):
                health.tracked_sizes(self.root)

    def test_untracked_and_deleted_rust_sources_semantics(self):
        self._write_bytes("keep.rs", b"a\r\nb\r\n")
        self._write_bytes("deleted.rs", b"fn deleted() {}\n")
        self._git("add", "--", "keep.rs", "deleted.rs")
        (self.root / "deleted.rs").unlink()
        self._write_bytes("untracked.rs", b"fn untracked() {}\n")
        self.assertEqual(health.tracked_sizes(self.root), {"keep.rs": 4})

    def test_option_like_base_ref_is_rejected_without_option_execution(self):
        self._write_bytes("base.rs", b"fn main() {}\n")
        self._git("add", "--", "base.rs")
        self._git("commit", "-qm", "baseline")
        for ref in ["--help", "--all", "-C"]:
            with self.subTest(ref=ref), self.assertRaises(
                subprocess.CalledProcessError
            ):
                health.base_sizes(self.root, ref)


if __name__ == "__main__":
    unittest.main()
