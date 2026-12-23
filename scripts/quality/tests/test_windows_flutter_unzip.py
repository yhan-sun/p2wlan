"""Exercise the narrow Flutter ZIP fallback using BSD tar and temporary paths."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[3]
SCRIPT = ROOT / 'scripts/release/prepare_windows_flutter_unzip.sh'


@unittest.skipUnless(shutil.which('bash') and shutil.which('tar'), 'bash and tar required')
class FlutterUnzipCompatTests(unittest.TestCase):
    def setUp(self):
        tar = shutil.which('bsdtar') or shutil.which('tar')
        if 'bsdtar' not in subprocess.check_output([tar, '--version'], text=True).lower():
            self.skipTest('native BSD tar ZIP extraction is required')
        self.tmp = tempfile.TemporaryDirectory(prefix='unzip compat ')
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        cygpath = self.bin / 'cygpath'
        cygpath.write_text('#!/bin/sh\nprintf "%s\\n" "$2"\n')
        cygpath.chmod(0o755)
        system = self.root / 'windows system'
        (system / 'System32').mkdir(parents=True)
        (system / 'System32/tar.exe').symlink_to(tar)
        self.env = dict(os.environ, SystemRoot=str(system), PATH=str(self.bin) + os.pathsep + os.environ['PATH'])
        self.archive = self.root / 'archive with spaces.zip'
        self.destination = self.root / 'output with spaces'
        self.destination.mkdir()
        with zipfile.ZipFile(self.archive, 'w') as z:
            z.writestr('flutter/bin/tool.txt', 'new content')

    def run_script(self, *args):
        return subprocess.run(['bash', str(SCRIPT), *map(str, args)], env=self.env, capture_output=True)

    def test_extract_and_overwrite(self):
        target = self.destination / 'flutter/bin/tool.txt'
        target.parent.mkdir(parents=True)
        target.write_text('old content')
        result = self.run_script('-q', '-o', self.archive, '-d', self.destination)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(target.read_text(), 'new content')

    def test_unknown_flags_fail_closed(self):
        self.assertNotEqual(self.run_script('-l', self.archive).returncode, 0)
        self.assertEqual(list(self.destination.iterdir()), [])

    def test_installation_preflight_and_native_bypass(self):
        # A restricted tool directory forces the fallback without changing the
        # developer machine's installed unzip or relying on timing.
        for name in ('bash', 'mktemp', 'cp', 'chmod', 'mkdir', 'cmp', 'rm'):
            executable = shutil.which(name)
            if not executable:
                self.skipTest(f'{name} required')
            (self.bin / name).symlink_to(executable)
        github_path = self.root / 'github-path'
        github_path.write_text('')
        self.env.update(PATH=str(self.bin), RUNNER_OS='Windows',
                        RUNNER_TEMP=str(self.root), GITHUB_PATH=str(github_path))
        result = self.run_script('--install')
        self.assertEqual(result.returncode, 0, result.stderr)
        shim = Path(github_path.read_text().strip()) / 'unzip'
        self.assertTrue(shim.is_file())
        self.assertEqual(shim.read_bytes(), SCRIPT.read_bytes())
        # Once a native tool is found, installation does not modify PATH.
        (self.bin / 'unzip').symlink_to(shim)
        github_path.write_text('existing\n')
        result = self.run_script('--install')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(github_path.read_text(), 'existing\n')

    def test_corrupt_zip_fails(self):
        self.archive.write_bytes(b'not a zip archive')
        self.assertNotEqual(self.run_script('-q', '-o', self.archive, '-d', self.destination).returncode, 0)


if __name__ == '__main__':
    unittest.main()
