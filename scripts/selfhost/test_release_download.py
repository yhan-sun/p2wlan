"""Verify standalone shell policy against real curl and a private loopback server."""
import hashlib
import http.server
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import threading
import time
import unittest

ROOT = Path(__file__).resolve().parents[2]
START = '# Self-contained release download policy:'
END = '# End self-contained release download policy.'
BODY = bytes(range(256)) * 8


def helper():
    # Retain indentation for the nested function bodies.
    src = (ROOT / 'scripts/install-server.sh').read_text()
    return src[src.index(START):src.index(END)]




def resume_fixture_curl():
    """The common entry fixture preserves partial bytes exactly as curl does."""
    import sys
    return '#!' + sys.executable + '\n' + r'''import json, os, pathlib, sys
args = sys.argv[1:]
if '-o' not in args:
    sys.exit(0)  # non-download service health calls in manager tests
target = pathlib.Path(args[args.index('-o')+1])
fixture = pathlib.Path(os.environ['FIXTURE_DOWNLOAD_ARCHIVE'])
url = next(arg for arg in args if arg.startswith('https://'))
with open(os.environ['FIXTURE_DOWNLOAD_CALLS'], 'a') as log:
    log.write(json.dumps(args) + '\n')
if url.endswith('.sha256'):
    target.write_bytes(pathlib.Path(str(fixture) + '.sha256').read_bytes())
elif '--max-time' in args:
    sys.exit(99)  # default has no archive deadline
elif target.exists():
    if '-C' not in args or args[args.index('-C')+1] != '-':
        sys.exit(99)
    with target.open('ab') as stream:
        stream.write(fixture.read_bytes()[target.stat().st_size:])
else:
    data = fixture.read_bytes()
    target.write_bytes(data[:len(data)//2])
    sys.exit(18)
'''

class ReleaseDownloadTests(unittest.TestCase):
    def test_embedded_download_policy_is_identical_in_all_standalone_entries(self):
        canonical = helper().rstrip()
        for name in ('bootstrap-server.sh', 'install-server.sh', 'deploy-server.sh', 'p2wlan-server'):
            source = (ROOT / 'scripts' / name).read_text()
            chunks = source.split(START)[1:]
            self.assertEqual(len(chunks), 2 if name == 'deploy-server.sh' else 1)
            for chunk in chunks:
                # Normalize the enclosing main() shell indentation only.
                if name == 'bootstrap-server.sh':
                    chunk = '\n'.join(line[2:] if line.startswith('  ') else line
                                      for line in chunk.splitlines())
                self.assertEqual((START + chunk.split(END)[0]).rstrip(), canonical, name)

    def run_curl(self, scenario, *, deadline=0, size_limit=1048576):
        requests = []
        class Handler(http.server.BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass
            def do_GET(self):
                offset = self.headers.get('Range')
                requests.append(offset)
                if scenario == 'forbidden':
                    self.send_response(403)
                    self.end_headers()
                    return
                if offset and scenario != 'ignored':
                    start = int(offset.removeprefix('bytes=').rstrip('-'))
                    data = BODY[start:]
                    self.send_response(206)
                    self.send_header('Content-Range', f'bytes {start}-{len(BODY)-1}/{len(BODY)}')
                else:
                    data = BODY
                    self.send_response(200)
                # Deliberately disconnect mid-transfer on the first request.
                if scenario == 'oversize':
                    # No Content-Length, to exercise the older curl guard too.
                    self.end_headers()
                    try:
                        for _ in range(4):
                            self.wfile.write(BODY)
                            self.wfile.flush()
                    except (BrokenPipeError, ConnectionResetError):
                        pass
                    return
                self.send_header('Content-Length', str(len(data)))
                self.end_headers()
                try:
                    if scenario in ('partial', 'ignored') and len(requests) == 1:
                        self.wfile.write(data[:len(data)//2])
                    elif scenario == 'slow':
                        for index in range(0, len(data), 256):
                            self.wfile.write(data[index:index+256])
                            self.wfile.flush()
                            time.sleep(.35)
                    else:
                        self.wfile.write(data)
                except (BrokenPipeError, ConnectionResetError):
                    pass
        if not shutil.which('curl'):
            self.skipTest('curl not available')
        with http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler) as httpd:
            thread = threading.Thread(target=httpd.serve_forever, daemon=True)
            thread.start()
            try:
                with tempfile.TemporaryDirectory() as temporary:
                    target = Path(temporary) / 'archive'
                    script = 'set -euo pipefail\n' + helper() + '\n'
                    script += 'deadline=0; [ "$4" = 0 ] || deadline=$((SECONDS+$4))\n'
                    script += 'download_release_archive "$1" "$2" "$3" "$deadline"\n'
                    env = dict(os.environ, NO_PROXY='127.0.0.1', no_proxy='127.0.0.1')
                    result = subprocess.run(
                        ['bash','-s','--',f'http://127.0.0.1:{httpd.server_port}/asset',
                         str(target), str(size_limit), str(deadline)], input=script, text=True,
                        stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=15, env=env,
                        cwd=temporary)
                    content = target.read_bytes() if target.exists() else b''
            finally:
                httpd.shutdown()
                thread.join()
        return result, requests, content

    def test_actual_partial_response_resumes_at_exact_byte_offset(self):
        result, requests, content = self.run_curl('partial')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(requests, [None, 'bytes=1024-'])
        self.assertEqual(hashlib.sha256(content).digest(), hashlib.sha256(BODY).digest())

    def test_actual_ignored_range_restarts_from_zero(self):
        result, requests, content = self.run_curl('ignored')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(requests, [None, 'bytes=1024-', None])
        self.assertEqual(content, BODY)

    def test_continuous_slow_response_without_total_limit_completes(self):
        result, requests, content = self.run_curl('slow')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(requests, [None])
        self.assertEqual(content, BODY)

    def test_optional_deadline_is_not_reset_after_timeout(self):
        result, requests, _ = self.run_curl('slow', deadline=1)
        self.assertEqual(result.returncode, 28, result.stderr)
        self.assertEqual(requests, [None])
        self.assertIn('deadline reached', result.stderr)

    def test_http_error_not_retried(self):
        result, requests, _ = self.run_curl('forbidden')
        self.assertEqual(result.returncode, 22, result.stderr)
        self.assertEqual(requests, [None])

    def test_unknown_length_cannot_exceed_archive_file_limit(self):
        result, requests, content = self.run_curl('oversize', size_limit=1024)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(requests, [None])
        self.assertLessEqual(len(content), 1024)


if __name__ == '__main__':
    unittest.main()
