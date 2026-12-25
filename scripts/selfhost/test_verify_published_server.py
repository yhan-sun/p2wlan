"""Offline synthetic regression tests for the published-server acceptance verifier."""

import hashlib
import io
import json
import os
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace

if os.name != 'posix':
    raise unittest.SkipTest('published-server verifier requires POSIX')

import importlib.util

SCRIPT = Path(__file__).with_name('verify_published_server.py')
SPEC = importlib.util.spec_from_file_location('verify_published_server_fixture', SCRIPT)
VPS = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(VPS)

VERSION = 'server-v9.9.9'
SHA = 'a' * 40
REQUIRED = {
    'server/Dockerfile': b'FROM scratch\n',
    'server/.dockerignore': b'.git\n',
    'server/go.mod': b'module example.test/server\n',
    'server/go.sum': b'',
    'server/admin-ui/package.json': b'{"name":"fixture"}\n',
    'server/admin-ui/package-lock.json': b'{"lockfileVersion":3}\n',
    'scripts/install-server-docker.sh': b'#!/bin/sh\n',
    'deploy/selfhost/compose.production.yml': b'services: {}\n',
    'deploy/selfhost/compose.build.yml': b'services: {}\n',
}
IMAGE = 'ghcr.io/yhan-sun/p2wlan/server@sha256:' + 'a' * 64


def source_archive(path, *, remove=None, duplicate_key=False):
    members = dict(REQUIRED)
    if remove is not None:
        members.pop(remove)
    metadata = {
        'schema_version': 1,
        'version': VERSION,
        'source_sha': SHA,
        'context': 'server',
        'files': {name: hashlib.sha256(data).hexdigest() for name, data in members.items()},
    }
    raw = json.dumps(metadata, sort_keys=True).encode()
    if duplicate_key:
        raw = ('{"version":"server-v8.8.8",' + raw.decode().lstrip()[1:]).encode()
    sidecar = (hashlib.sha256(raw).hexdigest() + '  SERVER-SOURCE.json\n').encode()
    members['SERVER-SOURCE.json'] = raw
    members['SERVER-SOURCE.json.sha256'] = sidecar
    with tarfile.open(path, 'w:gz') as bundle:
        for name, data in members.items():
            info = tarfile.TarInfo(name)
            info.size = len(data)
            info.mode = 0o755 if name.endswith('.sh') else 0o644
            bundle.addfile(info, io.BytesIO(data))
    return path


def image_smoke(raw, checksum):
    smoke = VPS.PublishedServerSmoke.__new__(VPS.PublishedServerSmoke)
    smoke.args = SimpleNamespace(repo='yhan-sun/p2wlan', version=VERSION, expected_source_sha=SHA)
    smoke.evidence = {}
    smoke.image = None
    smoke.public_download = lambda url, limit: (
        checksum if url.endswith('SERVER-IMAGE.json.sha256') else raw
    )
    smoke.command = lambda *args, **kwargs: b''
    smoke.require_anonymous_config = lambda: None
    return smoke


class PublishedServerVerifierTests(unittest.TestCase):
    def test_source_archive_accepts_official_required_set(self):
        with tempfile.TemporaryDirectory() as temp:
            archive = source_archive(Path(temp) / 'source.tar.gz')
            digest, count = VPS.verify_source_archive(archive, VERSION, SHA)
            self.assertEqual(count, len(REQUIRED))
            self.assertEqual(len(digest), 64)

    def test_source_archive_rejects_missing_official_required_files(self):
        for relative in ('server/.dockerignore', 'server/admin-ui/package.json', 'server/admin-ui/package-lock.json'):
            with self.subTest(relative=relative), tempfile.TemporaryDirectory() as temp:
                archive = source_archive(Path(temp) / 'source.tar.gz', remove=relative)
                with self.assertRaises(VPS.SmokeFailure):
                    VPS.verify_source_archive(archive, VERSION, SHA)

    def test_source_archive_rejects_duplicate_json_keys(self):
        with tempfile.TemporaryDirectory() as temp:
            archive = source_archive(Path(temp) / 'source.tar.gz', duplicate_key=True)
            with self.assertRaises(VPS.SmokeFailure):
                VPS.verify_source_archive(archive, VERSION, SHA)

    def test_prepare_image_mock_download_matches_official_and_rejects_duplicates_or_mixed_identity(self):
        official = {
            'schema_version': 1,
            'version': VERSION,
            'source_sha': SHA,
            'image': IMAGE,
            'digest': IMAGE.split('@', 1)[1],
            'platforms': ['linux/amd64', 'linux/arm64'],
        }
        raw = json.dumps(official, sort_keys=True).encode()
        checksum = (hashlib.sha256(raw).hexdigest() + '  SERVER-IMAGE.json\n').encode()
        smoke = image_smoke(raw, checksum)
        smoke.prepare_image()
        self.assertEqual(smoke.image, IMAGE)
        duplicate = ('{"version":"server-v8.8.8",' + raw.decode().lstrip()[1:]).encode()
        duplicate_checksum = (hashlib.sha256(duplicate).hexdigest() + '  SERVER-IMAGE.json\n').encode()
        with self.assertRaises(VPS.SmokeFailure):
            image_smoke(duplicate, duplicate_checksum).prepare_image()
        for field, value in (('version', 'server-v8.8.8'), ('source_sha', 'b' * 40),
                             ('digest', 'sha256:' + 'f' * 64), ('platforms', ['linux/arm64'])):
            with self.subTest(field=field):
                mixed = {**official, field: value}
                raw_mixed = json.dumps(mixed, sort_keys=True).encode()
                checksum_mixed = (hashlib.sha256(raw_mixed).hexdigest() + '  SERVER-IMAGE.json\n').encode()
                with self.assertRaises(VPS.SmokeFailure):
                    image_smoke(raw_mixed, checksum_mixed).prepare_image()

    def test_prepare_source_mock_download_verifies_outer_and_inner_records(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            source = source_archive(root / 'source.tar.gz')
            outer = (hashlib.sha256(source.read_bytes()).hexdigest() + '  p2wlan-server-source.tar.gz\n').encode()
            smoke = VPS.PublishedServerSmoke.__new__(VPS.PublishedServerSmoke)
            smoke.args = SimpleNamespace(repo='yhan-sun/p2wlan', version=VERSION,
                                         expected_source_sha=SHA)
            smoke.evidence = {'checks': {}}
            smoke.public_download = lambda url, limit: outer
            def command(label, arguments, **kwargs):
                output = Path(arguments[arguments.index('--output') + 1])
                output.write_bytes(source.read_bytes())
                return b''
            smoke.command = command
            smoke.require_no_application_pull = lambda: None
            with mock_env(RUNNER_TEMP=str(root)):
                smoke.prepare_source()
            self.assertEqual(smoke.evidence['source_file_count'], len(REQUIRED))


class mock_env:
    def __init__(self, **values):
        self.values = values
        self.previous = {}

    def __enter__(self):
        for key, value in self.values.items():
            self.previous[key] = os.environ.get(key)
            os.environ[key] = value

    def __exit__(self, *exc):
        for key, value in self.previous.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value


if __name__ == '__main__':
    unittest.main()
