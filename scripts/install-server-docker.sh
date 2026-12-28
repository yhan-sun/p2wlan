#!/usr/bin/env bash
set -euo pipefail
command -v python3 >/dev/null 2>&1 || { echo 'install-server-docker: Python 3 is required' >&2; exit 1; }
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec python3 - "$SCRIPT_DIR" "$@" <<'PY'
"""Build verified server source locally or install a fixed server image."""
import argparse
import contextlib
import fcntl
import errno
import getpass
import hashlib
import ipaddress
import io
import json
import os
from pathlib import Path, PurePosixPath
import re
import shlex
import shutil
import socket
import sqlite3
import stat
import subprocess
import sys
import tempfile
import time
import unicodedata
import urllib.request
import urllib.parse
import warnings

os.umask(0o077)
script_dir = Path(sys.argv[1])
parser = argparse.ArgumentParser(prog='install-server-docker.sh', description='P2WLAN Docker installer (local Linux Docker Engine + Compose)')
source = parser.add_mutually_exclusive_group()
source.add_argument('--source', help='verified SERVER-SOURCE.json bundle directory; build locally with Compose')
source.add_argument('--version', help='fixed server-vX.Y.Z release; downloads its image digest manifest')
source.add_argument('--image', help='released image pinned as registry/repository@sha256:DIGEST')
source.add_argument('--manifest', help='local checksum-verified SERVER-IMAGE.json from a fixed release bundle')
parser.add_argument('--image-mirror', action='append', default=[], metavar='REGISTRY/REPOSITORY',
                    help='try this repository first, preserving the independently selected digest; repeatable')
parser.add_argument('--offline-image', action='store_true',
                    help='use an already loaded exact server image digest; do not pull the server image')
source.add_argument('--local-image', help='local sha256:IMAGE_ID; isolated --dev-localhost tests only')
interaction = parser.add_mutually_exclusive_group()
interaction.add_argument('--interactive', action='store_true')
interaction.add_argument('--non-interactive', action='store_true')
parser.add_argument('--repo', default='yhan-sun/p2wlan')
parser.add_argument('--dir', help='private persistent deployment directory (default: /opt/p2wlan-docker)')
parser.add_argument('--relay-endpoint')
parser.add_argument('--tls-cert')
parser.add_argument('--tls-key')
parser.add_argument('--tls-mode', choices=('auto', 'selfsigned', 'files'),
                    help='auto: Let\'s Encrypt for a domain; selfsigned: local CA for an IP/host; files: use --tls-cert/--tls-key')
parser.add_argument('--tls-domain', help='certificate domain for --tls-mode auto; must equal the Relay host')
parser.add_argument('--tls-email', help='ACME account email for --tls-mode auto')
parser.add_argument('--control-port', type=int, help='internal Control port (default: 18080)')
parser.add_argument('--http-port', type=int, help='public HTTP redirect port for the built-in edge (default: 80)')
parser.add_argument('--https-port', type=int, help='public HTTPS panel port for the built-in edge (default: 443)')
parser.add_argument('--metrics-port', type=int, help='internal Relay readiness port (default: 18082)')
parser.add_argument('--publish-host', help='Relay host bind IP; public 0.0.0.0, test 127.0.0.1')
parser.add_argument('--edge-mode', choices=('builtin', 'nginx', 'external'),
                    help='public Docker HTTPS entry: built-in edge (default), host nginx on 80/443, or an existing reverse proxy')
parser.add_argument('--panel-domain', help='host nginx mode: panel/Control hostname (defaults to the Relay host)')
parser.add_argument('--dev-localhost', action='store_true')
parser.add_argument('--no-start', action='store_true', help='prepare deployment without starting/recreating services')
parser.add_argument('--dry-run', action='store_true', help='show a plan without Docker, downloads or filesystem changes')
parser.add_argument('--wait-timeout', type=int, default=90, help='Compose health deadline, 10-600 seconds')
args = parser.parse_args(sys.argv[2:])
interactive = args.interactive or len(sys.argv) == 2

EDGE_IMAGE_DEFAULT = 'nginxinc/nginx-unprivileged:1.27-alpine'
ACME_LIVE_DIR = Path(os.environ.get('P2WLAN_ACME_LIVE_DIR', '/etc/letsencrypt/live'))
RENEWAL_HOOKS_DIR = Path(os.environ.get('P2WLAN_RENEWAL_HOOKS_DIR', '/etc/letsencrypt/renewal-hooks'))
NGINX_SITE_DIR = Path(os.environ.get('P2WLAN_NGINX_SITE_DIR', '/etc/nginx/conf.d'))
_NGINX_SITES_AVAILABLE_OVERRIDE = os.environ.get('P2WLAN_NGINX_SITES_AVAILABLE_DIR')
NGINX_SITES_AVAILABLE_DIR = (
    Path(_NGINX_SITES_AVAILABLE_OVERRIDE) if _NGINX_SITES_AVAILABLE_OVERRIDE
    else (Path('/etc/nginx/sites-available') if NGINX_SITE_DIR == Path('/etc/nginx/conf.d') else None)
)
NGINX_ACME_WEBROOT = Path(os.environ.get('P2WLAN_ACME_WEBROOT', '/var/www/p2wlan-acme'))

class InstallError(Exception):
    pass

def fail(message):
    raise InstallError(message)

def color(stream, text, code):
    if os.environ.get('NO_COLOR') is not None or not getattr(stream, 'isatty', lambda: False)():
        return text
    return '\033[' + code + 'm' + text + '\033[0m'

def step(terminal, label):
    terminal.write('\n' + color(terminal, '▌', '36') + ' ' + color(terminal, label, '1') + '\n')

def display_width(text):
    return sum(2 if unicodedata.east_asian_width(character) in ('W', 'F') else 1 for character in text)

def summary_rows(terminal, rows):
    width = max(display_width(label) for label, _ in rows)
    for label, value in rows:
        terminal.write('  ' + color(terminal, label, '2') + ' ' * (width - display_width(label) + 2)
                       + str(value) + '\n')

def run(arguments, *, timeout=30, capture=True, env=None, input_text=None):
    try:
        result = subprocess.run(arguments, stdin=subprocess.DEVNULL if input_text is None else None, input=input_text,
                                stdout=subprocess.PIPE if capture else None,
                                stderr=subprocess.PIPE if capture else None,
                                text=True, encoding='utf-8' if input_text is not None else None,
                                timeout=timeout, env=env, check=False)
    except subprocess.TimeoutExpired:
        fail('command timed out: ' + ' '.join(arguments[:3]))
    except OSError:
        fail('cannot execute ' + arguments[0])
    if result.returncode:
        # Docker output can include environment/configuration. Keep credentials
        # out of installer output; status/logs remain an explicit operator step.
        fail('command failed: ' + ' '.join(arguments[:3]))
    return result.stdout.strip() if capture else ''

def run_logged(arguments, label, *, timeout, env=None):
    """Run a long command with a compact status line; keep its log for failures."""
    log = tempfile.NamedTemporaryFile(prefix='p2wlan-command-', delete=False)
    log.close()
    started = time.monotonic()
    tty = getattr(sys.stdout, 'isatty', lambda: False)()
    if tty:
        sys.stdout.write('  ⏳ ' + label + ' …')
        sys.stdout.flush()
    else:
        print('  ⏳ ' + label + ' …', flush=True)
    code = None
    process = None
    try:
        with open(log.name, 'wb') as stream:
            try:
                process = subprocess.Popen(arguments, stdin=subprocess.DEVNULL, stdout=stream,
                                           stderr=subprocess.STDOUT, env=env)
            except OSError:
                fail('cannot execute ' + arguments[0])
            ticks = 0
            while True:
                code = process.poll()
                if code is not None:
                    break
                if time.monotonic() - started > timeout:
                    process.kill()
                    process.wait()
                    code = -1
                    break
                time.sleep(0.1)
                ticks += 1
                if tty and ticks % 10 == 0:
                    sys.stdout.write('.')
                    sys.stdout.flush()
        duration = time.monotonic() - started
        if tty:
            sys.stdout.write('\n')
        if code == 0:
            print('  ' + color(sys.stdout, '✔', '32') + f' {label}（{duration:.0f}s）', flush=True)
        else:
            print('  ' + color(sys.stderr, '✗', '31') + f' {label} 失败（{duration:.0f}s）', file=sys.stderr, flush=True)
            try:
                lines = Path(log.name).read_text(errors='replace').splitlines()[-20:]
            except OSError:
                lines = []
            for line in lines:
                print('    ' + line, file=sys.stderr)
            fail('command failed: ' + ' '.join(arguments[:3]))
    finally:
        if process is not None and process.poll() is None:
            process.kill()
            process.wait()
        try:
            Path(log.name).unlink()
        except OSError:
            pass

def read_env(path, content=None):
    values = {}
    allowed = {'P2WLAN_UID', 'P2WLAN_GID', 'CONTROL_PORT', 'RELAY_PORT', 'METRICS_PORT',
               'RELAY_PUBLISH_HOST', 'P2WLAN_IMAGE', 'P2WLAN_CONFIG_DIR', 'COMPOSE_PROJECT_NAME',
               'P2WLAN_VERSION', 'P2WLAN_COMMIT', 'P2WLAN_DEV_LOCALHOST',
               'P2WLAN_INSTALL_MODE', 'P2WLAN_SOURCE_DIR', 'P2WLAN_BUILD_IMAGE',
               'P2WLAN_BUILD_MANIFEST', 'P2WLAN_BUILD_PLATFORM',
               'P2WLAN_TLS_MODE', 'P2WLAN_TLS_DOMAIN', 'COMPOSE_PROFILES',
               'P2WLAN_HTTP_PORT', 'P2WLAN_HTTPS_PORT', 'P2WLAN_EDGE_CONF', 'P2WLAN_EDGE_MODE',
               'P2WLAN_NGINX_SITE', 'P2WLAN_PANEL_DOMAIN'}
    for line in (path.read_text() if content is None else content.decode()).splitlines():
        if not line or line.startswith('#'):
            continue
        key, separator, value = line.partition('=')
        if not separator or key not in allowed or key in values:
            fail('invalid deployment environment file')
        if any(c in value for c in '\r\n\x00'):
            fail('invalid deployment environment value')
        values[key] = value
    if values.get('P2WLAN_INSTALL_MODE', 'image') not in ('source', 'image'):
        fail('invalid saved installation mode')
    if values.get('P2WLAN_EDGE_MODE', 'builtin') not in ('builtin', 'nginx', 'external'):
        fail('invalid saved HTTPS entry mode')
    return values

def write_env(path, values):
    if any(any(character in value for character in '\r\n\x00') for value in values.values()):
        fail('deployment environment values cannot contain newlines')
    path.write_text(''.join(f'{key}={value}\n' for key, value in values.items()))
    path.chmod(0o600)

def protected(path, *, directory=False):
    info = path.lstat()
    if (not (stat.S_ISDIR(info.st_mode) if directory else stat.S_ISREG(info.st_mode))
            or info.st_mode & 0o077 or (not directory and info.st_nlink != 1)):
        fail('private regular configuration files and directories are required: ' + str(path))
    return info

CANCEL_REPLIES = frozenset(('q', 'quit', 'exit', 'cancel', '取消'))

def decode_reply(data):
    # Terminals do not always send UTF-8: legacy zh_CN sessions use GB18030.
    # Decode leniently so a stray byte cancels or re-prompts instead of
    # aborting the wizard with a codec error.
    for encoding in ('utf-8', 'gb18030'):
        try:
            return data.decode(encoding)
        except UnicodeDecodeError:
            continue
    return data.decode('utf-8', 'replace')

def prompt(terminal, label, default=''):
    terminal.write(color(terminal, '?', '36') + ' ' + label + (f' [{default}]' if default else '') + ': ')
    terminal.flush()
    try:
        raw = terminal.buffer.readline()
    except (OSError, ValueError):
        fail('terminal input is unavailable; installation cancelled')
    if not raw:
        fail('terminal input ended; installation cancelled')
    value = decode_reply(raw).strip() or default
    if value.lower() in CANCEL_REPLIES:
        fail('installation cancelled')
    return value

def ask(terminal, label, default, validate):
    while True:
        value = prompt(terminal, label, str(default) if default is not None else '')
        try:
            return validate(value)
        except InstallError as error:
            terminal.write(color(terminal, '✗', '31') + ' 输入无效：' + str(error) + '。请重试，或输入 q 取消。\n')
        except (OSError, ValueError):
            terminal.write(color(terminal, '✗', '31') + ' 输入格式不正确或路径不可读取。请重试，或输入 q 取消。\n')

def choice(terminal, label, default, choices):
    def validate(value):
        if value not in choices:
            fail('请选择 ' + '/'.join(choices))
        return value
    return ask(terminal, label, default, validate)

def admin_account(terminal):
    def username(value):
        if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._-]{0,63}', value):
            fail('账号须以字母或数字开头，可含点、下划线和短横线，最多 64 个字符')
        return value
    def secret(label):
        try:
            with warnings.catch_warnings():
                warnings.simplefilter('error', getpass.GetPassWarning)
                value = getpass.getpass(color(terminal, '?', '36') + ' ' + label, stream=terminal)
        except (getpass.GetPassWarning, EOFError, KeyboardInterrupt):
            fail('无法从终端安全读取密码，安装已取消')
        if value.lower() in CANCEL_REPLIES:
            fail('installation cancelled')
        return value
    step(terminal, '设置管理员账号')
    name = ask(terminal, '管理员账号', 'admin', username)
    while True:
        password = secret('管理员密码（12–72 个 UTF-8 字节，输入隐藏）: ')
        if 12 <= len(password.encode()) <= 72 and '\x00' not in password:
            check = secret('确认管理员密码: ')
            if password == check:
                return name, password
        terminal.write(color(terminal, '✗', '31') + ' 密码长度不符或两次输入不一致，请重新输入。\n')

def access_addresses(control, endpoint, panel, https_port=443):
    local = 'http://127.0.0.1:' + str(control)
    host = '[' + panel.strip('[]') + ']' if panel and ':' in panel else panel
    base = 'https://' + host + (f':{https_port}' if https_port != 443 else '') if host else local
    return f'服务端地址（Control）：{base}\n管理后台地址：{base}/admin/\nRelay 地址：{endpoint}'

@contextlib.contextmanager
def show_failed_addresses(addresses):
    try:
        yield
    except Exception:
        print('\n' + color(sys.stderr, '!', '33') + ' 本次部署未完成。以下为计划地址，可用性尚未确认。\n'
              + addresses(), file=sys.stderr, flush=True)
        raise

def require_edge_port(port):
    if not port_available(port):
        fail(f'主机 TCP {port} 已被占用。请用 sudo ss -ltnp 查看监听进程。'
             'Certbot standalone 签发证书时需要公网 TCP 80。')

def deployment_directory(raw):
    if (not raw.startswith('/') or not re.fullmatch(r'/[A-Za-z0-9_./-]+', raw)
            or '..' in Path(raw).parts or '//' in raw or Path(raw) == Path('/')):
        fail('deployment directory must be a safe absolute path')
    directory = Path(raw)
    if directory.is_symlink():
        fail('deployment directory cannot be a symlink')
    directory = directory.resolve()
    if directory.exists():
        owner = protected(directory, directory=True)
        if owner.st_uid != os.geteuid():
            fail('deployment directory must belong to the installer user; run with its owner')
    return directory

def port_number(value, used=()):
    if not str(value).isascii() or not str(value).isdigit() or not 1 <= int(value) <= 65535:
        fail('端口必须是 1-65535 的整数')
    number = int(value)
    if number in used:
        fail(f'端口 {number} 已用于此部署，请另选端口')
    return number

def relay_host(value, dev=False):
    value = value.strip('[]')
    try:
        address = ipaddress.ip_address(value)
    except ValueError:
        if not re.fullmatch(r'(?=.{1,253}$)[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?', value):
            fail('请输入主机名或 IP，不含协议和端口')
        if any(not label or len(label) > 63 or label.startswith('-') or label.endswith('-') for label in value.split('.')):
            fail('主机名格式不正确')
        if dev and value.lower() != 'localhost':
            fail('本机测试的 Relay 主机必须是 localhost 或 loopback IP')
        return value.lower()
    if address.is_unspecified:
        fail('Relay 公告地址不能是通配地址')
    if dev and not address.is_loopback:
        fail('本机测试的 Relay 主机必须是 loopback IP')
    return address.compressed

def endpoint_parts(endpoint, dev=False):
    try:
        parsed = urllib.parse.urlsplit(endpoint)
        host, port = parsed.hostname, parsed.port
    except (ValueError, TypeError):
        fail('Relay 地址必须是 tls://host:port，端口为 1-65535 的整数')
    if (parsed.scheme != 'tls' or parsed.username is not None or parsed.password is not None
            or parsed.path or parsed.query or parsed.fragment or '?' in endpoint or '#' in endpoint
            or any(character in endpoint for character in '\r\n\t\x00') or not host or port is None):
        fail('Relay 地址必须是 tls://host:port，不含路径或凭据')
    return relay_host(host, dev), port_number(port)

def tls_path(value):
    try:
        if any(character in value for character in '\r\n\x00'):
            fail('PEM 文件路径不能包含控制字符')
        path = Path(value).expanduser()
        if path.is_file() and os.access(path, os.R_OK):
            return str(path.resolve())
    except (OSError, RuntimeError, ValueError):
        pass
    fail('请输入存在且可读取的 PEM 文件路径')

EDGE_NGINX = '''# Managed by the P2WLAN installer: public HTTPS/WSS entry for Control.
map $http_upgrade $connection_upgrade {
    default upgrade;
    ''      close;
}
server {
    listen 8080;
    server_name __DOMAIN__;
    location = /healthz {
        add_header Content-Type text/plain;
        return 200 'ok';
    }
    location / {
        return 301 https://$host__HTTPS_SUFFIX__$request_uri;
    }
}
server {
    listen 8443 ssl;
    http2 on;
    server_name __DOMAIN__;
    ssl_certificate /run/secrets/p2wlan_tls_cert;
    ssl_certificate_key /run/secrets/p2wlan_tls_key;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_session_cache shared:SSL:10m;
    ssl_session_timeout 1h;
    client_max_body_size 8m;
    location / {
        proxy_pass http://control:__CONTROL_PORT__;
        proxy_http_version 1.1;
        proxy_set_header Host $http_host;
        proxy_set_header X-Forwarded-Port __HTTPS_PORT__;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
    }
}
'''

def certificate_domain(value):
    if not re.fullmatch(r'(?=.{1,253}$)(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}', value):
        fail('证书域名必须是公网域名，不能是 IP 地址')
    return value.lower()

def optional_email(value):
    return certificate_email(value) if value else ''

def certificate_email(value):
    if not re.fullmatch(r'[^@\s]+@[^@\s]+\.[A-Za-z]{2,}', value):
        fail('请输入有效的 ACME 账户邮箱')
    return value

def port_without_bind_privilege(port):
    # The caller can use a rootful daemon without permission to bind privileged
    # ports itself. The kernel still exposes its TCP listening sockets.
    if shutil.which('ss'):
        return not run(['ss', '-H', '-ltn', f'sport = :{port}'])
    tables = [path for path in (Path('/proc/net/tcp'), Path('/proc/net/tcp6')) if path.is_file()]
    if not tables:
        fail(f'无法检查主机 TCP {port}，请安装 ss 或使用 sudo 运行安装器。')
    for table in tables:
        for line in table.read_text().splitlines()[1:]:
            fields = line.split()
            if fields[3] == '0A' and int(fields[1].rsplit(':', 1)[1], 16) == port:
                return False
    return True

def port_available(port):
    for family, host in ((socket.AF_INET, '0.0.0.0'), (socket.AF_INET6, '::')):
        try:
            with socket.socket(family, socket.SOCK_STREAM) as probe:
                probe.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                if family == socket.AF_INET6:
                    probe.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
                probe.bind((host, port))
        except OSError as error:
            if error.errno == errno.EADDRINUSE:
                return False
            if error.errno in (errno.EACCES, errno.EPERM):
                return port_without_bind_privilege(port)
            if error.errno not in (errno.EAFNOSUPPORT, errno.EPROTONOSUPPORT, errno.EADDRNOTAVAIL):
                raise
    return True

def check_edge_ports(control, relay, http=80, https=443):
    if len({http, https, control, relay}) != 4:
        fail(f'网页 HTTP/HTTPS 端口 {http}/{https}、Control 和 Relay 的主机端口必须各不相同')

def docker_port_bindings(ports, project):
    # Published ports can exist only in Docker's NAT rules, without a listening PID.
    bindings = {port: [] for port in ports}
    fields = ('{{.Id}}\t{{.Name}}\t{{json .HostConfig.AutoRemove}}\t{{json (index .Config.Labels "com.docker.compose.project")}}\t'
              '{{json (index .Config.Labels "com.docker.compose.service")}}\t{{json .NetworkSettings.Ports}}')
    def inspect_running():
        ids = run(['docker', 'ps', '--quiet', '--no-trunc']).splitlines()
        return '\n'.join(run(['docker', 'container', 'inspect', '--format', fields] + ids[start:start + 32])
                         for start in range(0, len(ids), 32))
    try:
        rows = inspect_running()
    except InstallError:
        # An unrelated, short-lived container may have disappeared after docker ps.
        rows = inspect_running()
    for row in rows.splitlines():
        identity, name, removable, owner, service, mapping = row.split('\t', 5)
        own = json.loads(owner) == project and json.loads(service) in ('control', 'relay', 'edge')
        for target, entries in (json.loads(mapping) or {}).items():
            if not target.endswith('/tcp'):
                continue
            for entry in entries or []:
                port = int(entry['HostPort'])
                if port in bindings:
                    bindings[port].append((identity, name.lstrip('/'), own, entry['HostIp'], json.loads(removable)))
    return bindings

def web_port_conflicts(ports, project):
    conflicts = {}
    for port, bindings in docker_port_bindings(ports, project).items():
        foreign = {(identity, name, removable) for identity, name, own, _, removable in bindings if not own}
        own_wildcard = any(own and address in ('', '0.0.0.0', '::') for _, _, own, address, _ in bindings)
        if foreign or (not own_wildcard and not port_available(port)):
            conflicts[port] = foreign
    return conflicts

def host_nginx_port_conflicts(project):
    """Host nginx can share its own sockets, never a foreign listener."""
    conflicts = web_port_conflicts([80, 443], project)
    for port, containers in tuple(conflicts.items()):
        if containers or not shutil.which('ss'):
            continue
        try:
            listeners = run(['ss', '-H', '-ltnp', f'sport = :{port}'])
            lines = [line for line in listeners.splitlines() if line.strip()]
            owners = [re.findall(r'\("([^"]+)",pid=\d+', line) for line in lines]
            if owners and all(names and all(name == 'nginx' for name in names) for names in owners):
                # Explicit ownership is required on every occupied socket.
                del conflicts[port]
        except InstallError:
            pass  # Unknown ownership fails closed.
    return conflicts

def check_host_nginx_ports(terminal, plan, project, *, existing, directory):
    while True:
        conflicts = host_nginx_port_conflicts(project)
        if not conflicts:
            return
        descriptions = [f'TCP {port}：' + listener_owner(port, owners)[0]
                        for port, owners in conflicts.items()]
        message = '宿主机 nginx 无法使用 80/443：' + '；'.join(descriptions)
        # For an existing managed site, don't remove its config implicitly.
        can_switch = not (existing and (nginx_site_path(directory).exists()
                                        or nginx_site_path(directory).is_symlink()))
        if not terminal:
            fail(message + '。请保留其他服务；改用 --edge-mode builtin --http-port 8080 --https-port 8443，或复用现有 HTTPS 代理。')
        terminal.write(message + '\n不会自动停止其他服务。\n')
        if can_switch:
            terminal.write('  1) 使用内置 nginx 容器并选择其他网页端口\n  2) 手动处理后重新检查\n  q) 取消\n')
            answer = choice(terminal, '处理宿主机端口冲突', '1', ('1', '2'))
        else:
            terminal.write('已有 P2WLAN nginx 站点，保留站点；请手动释放冲突端口后重新检查。\n')
            answer = choice(terminal, '处理宿主机端口冲突', '2', ('2',))
        if answer == '1':
            if plan['tls_mode'] == 'auto' and 80 in conflicts and existing:
                terminal.write('现有自动续期仍需要 TCP 80，请先解决续期入口，避免证书过期。\n')
                continue
            if plan['tls_mode'] == 'auto' and 80 in conflicts:
                terminal.write('自动申请 HTTP-01 仍需 TCP 80；更换端口后请选择已有证书或自签名。\n')
                method = choice(terminal, '更换证书方式', '2', ('1', '2'))
                plan['tls_mode'] = 'files' if method == '1' else 'selfsigned'
                plan['tls_domain'] = plan_relay_host(plan)
                if method == '1':
                    plan['tls_cert'] = ask(terminal, '证书链路径', '', tls_path)
                    plan['tls_key'] = ask(terminal, '私钥路径', '', tls_path)
            plan['edge_mode'] = 'builtin'
            plan['panel_domain'] = ''
            edit_web_ports(terminal, plan, conflicts)
            terminal.write(f"将使用内置 nginx：HTTP {plan['http_port']} / HTTPS {plan['https_port']}\n")
            if choice(terminal, '确认改用内置 nginx（1 继续，0 退出）', '1', ('1', '0')) == '0':
                fail('installation cancelled')
            return

def service_port_conflicts(targets, project):
    """Return occupied published ports for (port, host bind IP) targets."""
    ports = {port for port, _ in targets}
    bindings = docker_port_bindings(ports, project)
    conflicts = {}
    for port, host in targets:
        entries = bindings[port]
        foreign = {(identity, name, removable) for identity, name, own, _, removable in entries if not own}
        covered = any(own and (address in ('', '0.0.0.0', '::') or host in ('0.0.0.0', '::')
                               or address == host)
                      for _, _, own, address, _ in entries)
        if foreign or (not covered and not port_available(port)):
            conflicts[port] = foreign
    return conflicts

def listener_owner(port, containers):
    if containers:
        targets = sorted(containers)
        names = ', '.join(name + ('（停止即删除）' if removable else '') for _, name, removable in targets)
        target = ('docker', targets[0][1], targets[0][0]) if len(targets) == 1 and not targets[0][2] else None
        return 'Docker ' + names, target
    if not shutil.which('ss'):
        return '请在主机上查看监听服务', None
    try:
        listeners = run(['ss', '-H', '-ltnp', f'sport = :{port}'])
    except InstallError:
        return '请用 sudo ss -ltnp 查看监听服务', None
    pids = set(re.findall(r'pid=(\d+)', listeners))
    units = set()
    for pid in pids:
        try:
            groups = Path('/proc', pid, 'cgroup').read_text()
        except OSError:
            return listeners, None
        match = re.search(r'/((?:nginx|apache2|httpd|caddy|haproxy)\.service)(?:/|$)', groups, re.MULTILINE)
        if not match:
            return listeners, None
        units.add(match[1])
    if len(units) == 1 and shutil.which('systemctl'):
        unit = units.pop()
        try:
            invocation = run(['systemctl', 'show', '--property=InvocationID', '--value', unit])
        except InstallError:
            return unit, None
        if re.fullmatch(r'[a-f0-9]{32}', invocation):
            return unit, ('systemd', unit, invocation)
    return listeners or '请用 sudo ss -ltnp 查看监听服务', None

def edit_web_ports(terminal, plan, busy):
    used = (plan['control_port'], plan['relay_port'])
    for field, label, alternate in [('http_port', '网页 HTTP 端口', 8080), ('https_port', '网页 HTTPS 端口', 8443)]:
        default = plan[field]
        if default in busy or default in used:
            default = alternate
            while default in busy or default in used:
                default += 1
        plan[field] = ask(terminal, label, default, lambda value: port_number(value, used))
        used += (plan[field],)

def resolve_web_ports(terminal, plan, project, *, issue_certificate=False):
    while True:
        http, https = plan['http_port'], plan['https_port']
        check_edge_ports(plan['control_port'], plan['relay_port'], http, https)
        required = [] if plan['no_start'] else [http, https]
        acme = plan['tls_mode'] == 'auto' and issue_certificate
        if acme and 80 not in required:
            required.append(80)
        conflicts = web_port_conflicts(required, project) if required else {}
        if not conflicts:
            return
        port = next(iter(conflicts))
        message = f'主机 TCP {port} 已被占用。'
        if not terminal:
            fail(message + '可用 --http-port 和 --https-port 修改网页端口。' +
                 ('HTTP-01 签发时需要公网 TCP 80。' if acme and port == 80 else ''))
        description, target = listener_owner(port, conflicts[port])
        terminal.write(message + '\n占用者：' + description + '\n'
                       '  1) 给 P2WLAN 更换网页端口\n  2) 手动处理后重新检测\n')
        if target:
            terminal.write('  3) 正常停止占用服务 ' + target[1] + '（该服务会中断）\n')
        terminal.write('  q) 取消并退出\n')
        action = choice(terminal, '处理端口冲突', '1', ('1', '2', '3') if target else ('1', '2'))
        if action == '1':
            if acme and 80 in conflicts:
                terminal.write('独立 HTTP-01 仍需公网 TCP 80。可改用已有证书，或选择客户端需信任的自签名证书。\n'
                               '  1) 已有证书文件  2) 自签名证书  3) 返回端口冲突菜单\n')
                certificate = choice(terminal, '更换证书方式', '', ('1', '2', '3'))
                if certificate == '3':
                    continue
                plan['tls_mode'] = 'files' if certificate == '1' else 'selfsigned'
                plan['tls_domain'] = endpoint_parts(plan['endpoint'], False)[0]
                if certificate == '1':
                    plan['tls_cert'] = ask(terminal, '证书链路径', '', tls_path)
                    plan['tls_key'] = ask(terminal, '私钥路径', '', tls_path)
            edit_web_ports(terminal, plan, conflicts)
        elif action == '3':
            if prompt(terminal, '确认停止请完整输入 ' + target[1] + '，回车返回') != target[1]:
                continue
            current = web_port_conflicts([port], project)
            if port not in current or listener_owner(port, current[port])[1] != target:
                terminal.write('占用者已变化，重新检测。\n')
                continue
            command = ['docker', 'stop', '--timeout', '30', target[2]] if target[0] == 'docker' else ['systemctl', 'stop', target[1]]
            try:
                run(command, timeout=120)
            except InstallError:
                terminal.write('未能停止 ' + target[1] + '。重新检测后可更换网页端口或退出。\n')
                continue
            restart = 'docker start ' + target[2][:12] if target[0] == 'docker' else 'systemctl start ' + target[1]
            terminal.write(f'已停止 {target[1]}。如需恢复该服务，可执行 sudo {restart}。\n')

def plan_relay_host(plan):
    """Return the normalized Relay host from a deployment plan."""
    return endpoint_parts(plan['endpoint'], plan.get('dev', False))[0]

def reserved_service_ports(plan):
    """Return host ports reserved by metrics and the active HTTPS entry mode."""
    used = {plan['metrics_port']}
    if not plan.get('dev') and plan.get('edge_mode') == 'builtin':
        used.update((plan['http_port'], plan['https_port']))
    elif not plan.get('dev') and plan.get('edge_mode') == 'nginx':
        used.update((80, 443))
    return used

def port_busy(port):
    try:
        return not port_available(port)
    except (InstallError, OSError):
        return False

def endpoint_with_port(endpoint, port):
    host, _ = endpoint_parts(endpoint)
    return 'tls://' + ('[' + host + ']' if ':' in host else host) + ':' + str(port)

def edit_service_ports(terminal, plan):
    terminal.write('Relay 主机名由现有证书决定；此处修改 Control/Relay 的公网端口。\n')
    used = reserved_service_ports(plan)
    def validate(value, blocked):
        number = port_number(value, blocked)
        if port_busy(number):
            terminal.write(color(terminal, '!', '33') + f' 提示：端口 {number} 当前已有监听进程，部署时会再次检查并提示处理。\n')
        return number
    default_control = plan['control_port']
    if default_control in used:
        default_control = next(candidate for candidate in range(18080, 65536) if candidate not in used)
    control = ask(terminal, 'Control端口', default_control, lambda value: validate(value, used))
    used.add(control)
    default_relay = plan['relay_port']
    if default_relay in used:
        default_relay = next(candidate for candidate in range(18081, 65536) if candidate not in used)
    relay = ask(terminal, 'Relay端口', default_relay, lambda value: validate(value, used))
    plan['control_port'] = control
    plan['relay_port'] = relay
    plan['endpoint'] = endpoint_with_port(plan['endpoint'], relay)

def edit_edge_mode(terminal, plan, directory, saved_edge_mode=None):
    previous = plan['edge_mode']
    terminal.write('  HTTPS 入口\n'
                   '    1) 内置 edge（自动生成 nginx 配置，使用 80/443 或摘要中的网页端口）\n'
                   '    2) 自动配置宿主机 nginx（80/443 反代到 Control，推荐）\n'
                   '    3) 复用已有 nginx/反向代理（只停止 edge，不修改 nginx）\n')
    default = {'builtin': '1', 'nginx': '2', 'external': '3'}[previous]
    chosen = {'1': 'builtin', '2': 'nginx', '3': 'external'}[
        choice(terminal, 'HTTPS入口', default, ('1', '2', '3'))]
    if chosen == 'builtin' and (previous == 'nginx' or saved_edge_mode == 'nginx') and nginx_site_path(directory).exists():
        terminal.write(color(terminal, '!', '33') + ' 宿主机 nginx 仍占用 80/443；请先停止 nginx，或选择外部代理。保留宿主机 nginx 模式。\n')
        chosen = 'nginx'
    if chosen == 'external' and plan['tls_mode'] == 'auto':
        terminal.write(color(terminal, '!', '33') + ' 当前证书使用自动 HTTP-01 签发，无法同时复用外部入口；请先改用已有证书。\n')
        chosen = previous if previous != 'external' else 'builtin'
    plan['edge_mode'] = chosen
    if chosen == 'nginx':
        relay_name = plan_relay_host(plan)
        validate_panel = certificate_domain if plan.get('tls_mode') == 'auto' else relay_host
        plan['panel_domain'] = ask(terminal, '面板域名', plan['panel_domain'] or relay_name, validate_panel)
    else:
        plan['panel_domain'] = ''

def suggest_free_port(start, used, host, project):
    candidates, candidate = [], start
    while len(candidates) < 512:
        if candidate > 65535:
            candidate = 1024
        if candidate not in used:
            candidates.append(candidate)
        candidate += 1
    bindings = docker_port_bindings(set(candidates), project)
    for candidate in candidates:
        entries = bindings[candidate]
        foreign = any(not own for _, _, own, _, _ in entries)
        covered = any(own and (address in ('', '0.0.0.0', '::') or host in ('0.0.0.0', '::')
                               or address == host)
                      for _, _, own, address, _ in entries)
        if not foreign and (covered or port_available(candidate)):
            return candidate
    fail('找不到可用的主机端口；请先释放端口再重试')

def resolve_service_ports(terminal, plan, project):
    # Relay and Control are published on the host. Check them before building
    # or pulling an image so a bind conflict is resolved by choosing a new port
    # instead of failing inside `docker compose up`.
    if plan['no_start']:
        return
    while True:
        targets = [('relay', plan['relay_port'], plan['publish_host']),
                   ('control', plan['control_port'], '127.0.0.1')]
        conflicts = service_port_conflicts([(port, host) for _, port, host in targets], project)
        if not conflicts:
            return
        port, bindings = next(iter(conflicts.items()))
        role, _, host = next(item for item in targets if item[1] == port)
        label = 'Relay' if role == 'relay' else 'Control'
        message = f'主机 TCP {port} 已被占用（{label}）。'
        if not terminal:
            hint = ('请用 --relay-endpoint tls://<主机>:<新端口> 指定其他 Relay 端口。'
                    if role == 'relay' else '请用 --control-port <新端口> 指定其他 Control 端口。')
            fail(message + hint)
        description, _ = listener_owner(port, bindings)
        terminal.write(message + '\n占用者：' + description + '\n')
        used = (reserved_service_ports(plan) | {plan['relay_port'], plan['control_port']}) - {port}
        default = suggest_free_port(port + 1, used, host, project)

        def validate(value, host=host, used=used):
            number = port_number(value, used)
            if service_port_conflicts([(number, host)], project):
                fail(f'主机 TCP {number} 已被占用，请换一个端口')
            return number

        chosen = ask(terminal, '新的 Relay 端口' if role == 'relay' else '新的 Control 端口',
                     str(default), validate)
        if role == 'relay':
            plan['relay_port'] = chosen
            plan['endpoint'] = endpoint_with_port(plan['endpoint'], chosen)
        else:
            plan['control_port'] = chosen

def check_panel(host, config, mode, port=443):
    authority = '[' + host.strip('[]') + ']' if ':' in host else host
    command = ['curl', '--silent', '--show-error', '--fail', '--noproxy', '*',
               '--connect-timeout', '3', '--max-time', '10', '--connect-to',
               f'{authority}:{port}:127.0.0.1:{port}', '--output', os.devnull, '--write-out', '%{http_code}']
    if mode == 'selfsigned':
        command += ['--cacert', str(config / 'relay-ca.crt')]
    elif mode == 'files':
        command += ['--cacert', str(config / 'tls.crt')]
    url = 'https://' + authority + (f':{port}' if port != 443 else '') + '/health'
    # `nginx -s reload` signals master asynchronously, so briefly retry while
    # workers finish loading the updated site and certificate configuration.
    deadline = time.monotonic() + 5.0
    detail = ''
    while True:
        try:
            result = subprocess.run(command + [url], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                    stderr=subprocess.PIPE, text=True, timeout=15, check=False)
        except subprocess.TimeoutExpired:
            detail = 'curl timed out'
        except OSError:
            fail('HTTPS edge verification failed: cannot execute curl')
        else:
            code = result.stdout.strip()
            if result.returncode == 0 and code == '200':
                return
            detail = re.sub(r'\s+', ' ', result.stderr or (f'HTTP {code}' if code else '')).strip()
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            break
        time.sleep(min(0.25, remaining))
    fail('HTTPS edge verification failed: check the certificate chain, hostname and Control /health'
         + (f' ({detail[-240:]})' if detail else ''))

def atomic_write(path, content, mode=0o600):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as temporary:
        name = Path(temporary.name)
        try:
            temporary.write(content)
            temporary.flush()
            os.fchmod(temporary.fileno(), mode)
            name.replace(path)
        finally:
            name.unlink(missing_ok=True)

def atomic_write_owned(path, content, mode, uid, gid):
    atomic_write(path, content, mode)
    info = path.lstat()
    if (info.st_uid, info.st_gid) != (uid, gid):
        try:
            os.chown(path, uid, gid)
        except OSError:
            fail('cannot preserve the owner of ' + str(path))

def env_values(text, label):
    values = {}
    for line in text.splitlines():
        if not line or line.startswith('#') or '=' not in line:
            continue
        key, _, value = line.partition('=')
        if key in values:
            fail(label + ' contains duplicate ' + key)
        values[key] = value
    return values

def replace_env_values(text, updates, label):
    seen = set()
    lines = []
    for line in text.splitlines(keepends=True):
        if '=' in line and not line.startswith('#'):
            key = line.partition('=')[0]
            if key in updates:
                lines.append(key + '=' + str(updates[key]) + ('\n' if line.endswith('\n') else ''))
                seen.add(key)
                continue
        lines.append(line)
    missing = set(updates) - seen
    if missing:
        fail('cannot update port fields in ' + label + ': ' + ', '.join(sorted(missing)))
    return ''.join(lines)

def bind_with_port(value, port):
    host, separator, _ = value.rpartition(':')
    if not separator:
        fail('saved bind address is invalid')
    return host + ':' + str(port)

def url_with_port(value, port):
    parsed = urllib.parse.urlsplit(value)
    if not parsed.hostname:
        fail('saved relay revocation feed is invalid')
    host = parsed.hostname.strip('[]')
    netloc = ('[' + host + ']' if ':' in host else host) + ':' + str(port)
    return urllib.parse.urlunsplit((parsed.scheme, netloc, parsed.path, parsed.query, parsed.fragment))

def restore_mutated(mutated):
    for path, data, mode, uid, gid in reversed(mutated):
        atomic_write_owned(path, data, mode, uid, gid)

def rewrite_existing_ports(config, settings, *, advertised_host, old_control, old_relay,
                           new_control, new_relay):
    """Update app-managed port fields without regenerating credentials or data."""
    control_path, relay_path = config / 'control.env', config / 'relay.env'
    for path in (control_path, relay_path):
        protected(path)
    control_text = control_path.read_text()
    relay_text = relay_path.read_text()
    control_values = env_values(control_text, 'control.env')
    relay_values = env_values(relay_text, 'relay.env')
    try:
        catalog = json.loads(control_values['RELAY_CATALOG_JSON'])
    except (KeyError, ValueError):
        fail('saved Relay catalog is invalid')
    if not isinstance(catalog, list) or not catalog:
        fail('saved Relay catalog is empty')
    updated = 0
    for entry in catalog:
        if not isinstance(entry, dict) or not isinstance(entry.get('endpoint'), str):
            fail('saved Relay catalog is invalid')
        host, port = endpoint_parts(entry['endpoint'])
        if port == old_relay and host == advertised_host:
            entry['endpoint'] = endpoint_with_port(entry['endpoint'], new_relay)
            updated += 1
    if not updated:
        fail('saved Relay catalog does not advertise port ' + str(old_relay))
    if 'CONTROL_BIND' not in control_values or 'RELAY_BIND' not in relay_values:
        fail('saved Control/Relay bind fields are missing')
    control_updates = {
        'PORT': new_control,
        'CONTROL_BIND': bind_with_port(control_values['CONTROL_BIND'], new_control),
        'RELAY_CATALOG_JSON': json.dumps(catalog, separators=(',', ':')),
    }
    relay_updates = {
        'RELAY_BIND': bind_with_port(relay_values['RELAY_BIND'], new_relay),
    }
    if relay_values.get('RELAY_UDP_BIND', '').strip():
        relay_updates['RELAY_UDP_BIND'] = bind_with_port(relay_values['RELAY_UDP_BIND'], new_relay)
    if 'RELAY_REVOCATION_FEED_URL' in relay_values:
        relay_updates['RELAY_REVOCATION_FEED_URL'] = url_with_port(
            relay_values['RELAY_REVOCATION_FEED_URL'], new_control)
    changes = [
        (control_path, replace_env_values(control_text, control_updates, 'control.env').encode()),
        (relay_path, replace_env_values(relay_text, relay_updates, 'relay.env').encode()),
    ]
    if new_control != old_control:
        name = settings.get('P2WLAN_EDGE_CONF') or 'nginx.conf'
        if '/' in name or name in ('.', '..'):
            fail('saved HTTPS configuration name is invalid')
        edge_path = config / 'edge' / name
        if edge_path.exists():
            info = edge_path.lstat()
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_mode & 0o022:
                fail('unsafe managed HTTPS configuration file')
            text = edge_path.read_text()
            previous = f'proxy_pass http://control:{old_control};'
            replacement = f'proxy_pass http://control:{new_control};'
            if text.count(previous) == 1:
                changes.append((edge_path, text.replace(previous, replacement).encode()))
            elif not (text.startswith('# Managed by the P2WLAN installer') and text.count(replacement) == 1):
                fail('saved HTTPS configuration does not use Control port ' + str(old_control))
    originals = []
    try:
        for path, data in changes:
            info = path.lstat()
            originals.append((path, path.read_bytes(), stat.S_IMODE(info.st_mode), info.st_uid, info.st_gid))
            atomic_write_owned(path, data, stat.S_IMODE(info.st_mode), info.st_uid, info.st_gid)
    except (InstallError, OSError):
        restore_mutated(originals)
        raise
    return originals

def database_path(config):
    raw = next((line[8:] for line in (config / 'control.env').read_text().splitlines()
                if line.startswith('DB_PATH=')), '/data/p2pnet.db')
    try:
        relative = Path(raw).relative_to('/data')
    except ValueError:
        fail('cannot snapshot DB_PATH outside the mounted /data directory')
    data = config / 'data'
    result = data / relative
    if '..' in relative.parts or result.resolve() != result:
        fail('unsafe DB_PATH for upgrade recovery')
    return result

def sqlite_schema(connection):
    version = connection.execute('PRAGMA user_version').fetchone()
    app = connection.execute('PRAGMA application_id').fetchone()
    rows = connection.execute('SELECT type, name, tbl_name, sql FROM sqlite_master ORDER BY type, name')
    return version, app, tuple(rows)

def snapshot_database(database, directory):
    if not database.exists():
        return None, None
    recovery = Path(tempfile.mkdtemp(prefix='.upgrade-', dir=directory))
    snapshot = recovery / 'database.sqlite'
    try:
        with contextlib.closing(sqlite3.connect(database.as_uri() + '?mode=ro', uri=True)) as source, \
                contextlib.closing(sqlite3.connect(str(snapshot))) as copy:
            source.backup(copy)
            if copy.execute('PRAGMA integrity_check').fetchall() != [('ok',)]:
                fail('SQLite upgrade snapshot failed integrity_check')
            return snapshot, sqlite_schema(copy)
    except (sqlite3.Error, InstallError, OSError):
        shutil.rmtree(recovery)
        fail('could not verify the pre-upgrade SQLite snapshot; current deployment files were preserved')

def same_schema(database, previous):
    if not database.exists():
        return previous is None
    try:
        with contextlib.closing(sqlite3.connect(database.as_uri() + '?mode=ro', uri=True)) as connection:
            connection.execute('BEGIN')
            return sqlite_schema(connection) == previous
    except sqlite3.Error:
        return False

def activate_compose(directory, stage, settings, previous_env, no_start, wait, *,
                     restored_files=(), force_recreate=False, removed_services=()):
    config = directory / 'config'
    env_file, compose_file = directory / '.env', directory / 'compose.yml'
    receipt = directory / '.last-healthy.json'
    blocked = directory / '.recovery-required'
    recovery_pending = blocked.exists()
    previous = None
    if receipt.exists():
        protected(receipt)
        previous = json.loads(receipt.read_text())
    elif previous_env is not None:
        previous = [previous_env.decode(), compose_file.read_text()]
    command = ['docker', 'compose', '--project-name', settings['COMPOSE_PROJECT_NAME'],
               '--env-file', str(env_file), '-f', str(compose_file)]
    candidate = [(stage / '.env').read_text(), (stage / 'compose.yml').read_text()]
    starting = ['up', '-d', '--no-build', '--pull', 'never', '--wait', '--wait-timeout', str(wait)]
    if force_recreate:
        # A port-only change can leave the image and Compose service definition
        # unchanged, so recreate every service to reload the rewritten env files
        # and the HTTPS edge configuration.
        starting.append('--force-recreate')
    environment = dict(os.environ, **settings)
    snapshot = database = schema = None
    running, stopped = [], []
    if previous:
        old = read_env(env_file, previous[0].encode())
        old_environment = dict(os.environ, **old)
        if not receipt.exists():
            atomic_write(receipt, json.dumps(previous).encode())
        if not no_start:
            running = run(command + ['ps', '--status', 'running', '--services'], env=old_environment).splitlines()
            present = run(command + ['ps', '--all', '--services'], env=old_environment).splitlines()
            stopped = sorted(set(present) - set(running))
            if (set(running) | set(present)) - {'control', 'relay', 'edge'}:
                fail('unexpected service in the deployment')
            if old['P2WLAN_IMAGE'] != settings['P2WLAN_IMAGE'] and not recovery_pending:
                database = database_path(config)
                snapshot, schema = snapshot_database(database, directory)
                atomic_write(blocked, f'Activation in progress. Snapshot: {snapshot or "no prior database"}\n'.encode())
    (stage / 'compose.yml').replace(compose_file)
    (stage / '.env').replace(env_file)
    def remove_edge_services():
        if not removed_services:
            return
        present = run(command + ['--profile', 'edge', 'ps', '-q'] + list(removed_services), env=environment)
        if present.strip():
            run(command + ['--profile', 'edge', 'rm', '--stop', '--force'] + list(removed_services),
                timeout=120, env=environment)

    if no_start:
        remove_edge_services()
        return
    try:
        remove_edge_services()
        run(command + starting, timeout=wait + 60, capture=False, env=environment)
        if settings.get('COMPOSE_PROFILES') == 'edge':
            check_panel(settings['P2WLAN_TLS_DOMAIN'], config, settings['P2WLAN_TLS_MODE'], int(settings.get('P2WLAN_HTTPS_PORT', 443)))
    except InstallError as error:
        if snapshot:
            print(f'Pre-upgrade SQLite snapshot: {snapshot}', file=sys.stderr)
        run(command + ['stop'], timeout=120, env=environment)
        if previous:
            if recovery_pending:
                fail(f'{error}; services stopped. Prior upgrade recovery record and snapshot preserved: {blocked}')
            if database and not same_schema(database, schema):
                fail(f'{error}; services stopped after database schema changed. Snapshot: {snapshot or "no prior database"}')
            run(command + ['rm', '--force'], env=environment)
            atomic_write(compose_file, previous[1].encode())
            atomic_write(env_file, previous[0].encode())
            if restored_files:
                restore_mutated(restored_files)
            if stopped:
                run(command + ['up', '--no-start', '--no-deps', '--no-build', '--pull', 'never'] + stopped,
                    timeout=wait + 60, env=old_environment)
            if running:
                run(command + starting + ['--no-deps'] + running, timeout=wait + 60, env=old_environment)
                if 'edge' in running:
                    check_panel(old['P2WLAN_TLS_DOMAIN'], config, old['P2WLAN_TLS_MODE'], int(old.get('P2WLAN_HTTPS_PORT', 443)))
            blocked.unlink(missing_ok=True)
            print('Restored the prior deployment files and previously running services.', file=sys.stderr)
        raise
    atomic_write(receipt, json.dumps(candidate).encode())
    blocked.unlink(missing_ok=True)
    if snapshot:
        snapshot.unlink()
        snapshot.parent.rmdir()

def ensure_certbot():
    if shutil.which('certbot'):
        return
    environment = dict(os.environ, DEBIAN_FRONTEND='noninteractive')
    try:
        run_logged(['apt-get', 'update', '-qq'], '更新 apt 软件包索引', timeout=600, env=environment)
        run_logged(['apt-get', 'install', '-y', '-qq', 'certbot'], '安装 certbot', timeout=600, env=environment)
    except InstallError:
        fail('installing certbot failed; install it with apt-get, or use --tls-mode files')

def request_certificate(domain, contact, hooks, *, webroot=False, extra_domains=()):
    if not webroot:
        require_edge_port(80)
    ensure_certbot()
    print('[TLS] Requesting a certificate for ' + domain)
    contact_arguments = (['-m', contact, '--no-eff-email'] if contact
                         else ['--register-unsafely-without-email'])
    method = (['--webroot', '-w', str(NGINX_ACME_WEBROOT)] if webroot else ['--standalone'])
    domains = [domain] + [value for value in extra_domains if value and value != domain]
    domain_arguments = []
    for value in domains:
        domain_arguments += ['-d', value]
    try:
        run(['certbot', 'certonly'] + method + ['--non-interactive', '--agree-tos',
             '--keep-until-expiring', '--cert-name', domain, '--pre-hook', str(hooks / 'pre'),
             '--post-hook', str(hooks / 'post'), '--deploy-hook', str(hooks / 'deploy')] + contact_arguments + domain_arguments, timeout=900, capture=False)
    except InstallError:
        fail('certificate request failed; verify DNS, inbound TCP 80 and ACME rate limits')
    live = ACME_LIVE_DIR / domain
    chain, key = live / 'fullchain.pem', live / 'privkey.pem'
    if not chain.is_file() or not key.is_file():
        fail('certbot did not create the expected certificate files')
    return str(chain), str(key)

def self_signed_certificate(work, host, extra_hosts=()):
    work = work / 'selfsigned'
    work.mkdir(mode=0o700, exist_ok=True)
    openssl = shutil.which('openssl')
    if not openssl:
        fail('openssl is required for a self-signed certificate')
    hosts = [host] + [value for value in extra_hosts if value and value != host]
    san_parts = []
    for value in hosts:
        try:
            address = ipaddress.ip_address(value.strip('[]'))
        except ValueError:
            san_parts.append('DNS:' + value)
        else:
            san_parts.append('IP:' + str(address))
    san = ','.join(san_parts)
    ca_config = work / 'ca.cnf'
    ca_config.write_text('[req]\nprompt=no\ndistinguished_name=dn\nx509_extensions=v3\n'
                         '[dn]\nCN=P2WLAN Relay CA\n'
                         '[v3]\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign,cRLSign\n')
    san_config = work / 'san.cnf'
    san_config.write_text('[ext]\nsubjectAltName=' + san +
                          '\nextendedKeyUsage=serverAuth\nkeyUsage=digitalSignature,keyEncipherment\n')
    ca_key, ca_crt = work / 'relay-ca.key', work / 'relay-ca.crt'
    cert, key, csr = work / 'input.crt', work / 'input.key', work / 'server.csr'
    try:
        run([openssl, 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '3650',
             '-config', str(ca_config), '-keyout', str(ca_key), '-out', str(ca_crt)])
        run([openssl, 'req', '-newkey', 'rsa:2048', '-nodes', '-subj', '/CN=' + host,
             '-keyout', str(key), '-out', str(csr)])
        run([openssl, 'x509', '-req', '-in', str(csr), '-CA', str(ca_crt), '-CAkey', str(ca_key),
             '-CAcreateserial', '-days', '825', '-extfile', str(san_config), '-extensions', 'ext',
             '-out', str(cert)])
    except InstallError:
        fail('self-signed certificate generation failed; install openssl and retry')
    for path in (ca_key, key):
        path.chmod(0o600)
    for path in (ca_config, san_config, csr):
        path.unlink()
    return str(cert), str(key), str(ca_crt)

def nginx_site_path(directory):
    return NGINX_SITE_DIR / ('p2wlan-' + hashlib.sha256(str(directory).encode()).hexdigest()[:12] + '.conf')

def ensure_nginx():
    if shutil.which('nginx'):
        return
    environment = dict(os.environ, DEBIAN_FRONTEND='noninteractive')
    try:
        run_logged(['apt-get', 'update', '-qq'], '更新 apt 软件包索引', timeout=600, env=environment)
        run_logged(['apt-get', 'install', '-y', '-qq', 'nginx'], '安装宿主机 nginx', timeout=600, env=environment)
    except InstallError:
        fail('installing nginx failed; install it with apt-get or choose the built-in edge')
    if not shutil.which('nginx'):
        fail('nginx is unavailable after installation')

def nginx_test():
    try:
        result = subprocess.run(['nginx', '-t'], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, text=True, timeout=60, check=False)
    except subprocess.TimeoutExpired:
        fail('nginx configuration test timed out')
    except OSError:
        fail('cannot execute nginx')
    if result.returncode:
        detail = re.sub(r'\s+', ' ', result.stderr or result.stdout or '').strip()
        fail('nginx configuration test failed' + (': ' + detail[-240:] if detail else ''))

def nginx_reload():
    try:
        run(['nginx', '-s', 'reload'], timeout=60)
    except InstallError:
        try:
            run(['nginx'], timeout=60)
        except InstallError:
            fail('nginx is not running and could not be started; check nginx configuration and service')

NGINX_HTTP_ONLY = '''# Managed by the P2WLAN installer. Do not edit manually.
server {
    listen 80;
    server_name __DOMAIN__;
    location ^~ /.well-known/acme-challenge/ {
        root __WEBROOT__;
    }
    location / {
        return 404;
    }
}
'''

NGINX_ACME_BLOCK = '''server {
    listen 80;
    server_name __ACME_DOMAINS__;
    location ^~ /.well-known/acme-challenge/ {
        root __WEBROOT__;
    }
    location / {
        return 404;
    }
}
'''

NGINX_SITE = '''# Managed by the P2WLAN installer. Do not edit manually.
map $http_upgrade $__MAP__ {
    default upgrade;
    ''      close;
}
__ACME_EXTRA__server {
    listen 80;
    server_name __DOMAIN__;
    location ^~ /.well-known/acme-challenge/ {
        root __WEBROOT__;
    }
    location / {
        return 301 https://$host$request_uri;
    }
}
server {
    listen 443 ssl http2;
    server_name __DOMAIN__;
    ssl_certificate __CERT__;
    ssl_certificate_key __KEY__;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_session_cache shared:__SSL_CACHE__:10m;
    ssl_session_timeout 1h;
    client_max_body_size 8m;
    location / {
        proxy_pass http://127.0.0.1:__CONTROL__;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-Host $http_host;
        proxy_set_header X-Forwarded-Port $server_port;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $__MAP__;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
    }
}
'''

def nginx_domain_conflict(domain, site):
    roots = [NGINX_SITE_DIR]
    if NGINX_SITE_DIR == Path('/etc/nginx/conf.d'):
        roots.append(Path('/etc/nginx/sites-enabled'))
    domain = domain.lower()
    for root in roots:
        if not root.is_dir():
            continue
        conf_only = root == Path('/etc/nginx/conf.d')
        for path in sorted(root.iterdir()):
            try:
                if (path.resolve() == site.resolve() or path.name.endswith('.p2wlan-disabled')
                        or (conf_only and path.suffix != '.conf') or not path.is_file()):
                    continue
                text = path.read_text()
            except (OSError, UnicodeError):
                continue
            cleaned = re.sub(r'#[^\n]*', '', text)
            for match in re.finditer(r'(?:^|[;{}])\s*server_name\s+([^;]+);', cleaned, re.MULTILINE | re.IGNORECASE):
                tokens = [token.strip('\'"').lower() for token in match.group(1).split()]
                if domain in tokens:
                    return path
    return None

def disable_nginx_conflict(path):
    if path.is_symlink():
        target = os.readlink(path)
        path.unlink()
        restore_command = 'ln -s ' + shlex.quote(target) + ' ' + shlex.quote(str(path))
        def restore():
            path.symlink_to(target)
    else:
        backup_dir = (NGINX_SITES_AVAILABLE_DIR
                      if NGINX_SITES_AVAILABLE_DIR is not None and NGINX_SITES_AVAILABLE_DIR.is_dir()
                      else path.parent)
        backup = backup_dir / (path.name + '.p2wlan-disabled')
        if backup.exists():
            fail('refusing to overwrite existing disabled nginx site ' + str(backup))
        path.rename(backup)
        restore_command = 'mv ' + shlex.quote(str(backup)) + ' ' + shlex.quote(str(path))
        def restore():
            backup.rename(path)
    try:
        nginx_test()
        nginx_reload()
    except InstallError:
        restore()
        raise
    return restore_command

def resolve_nginx_site_conflict(terminal, domain, site):
    while True:
        conflict = nginx_domain_conflict(domain, site)
        if conflict is None:
            return
        message = f'已有 nginx 站点占用 {domain}: {conflict}'
        if not terminal:
            fail(message + '; choose another panel domain or disable that site first')
        terminal.write(color(terminal, '!', '33') + ' ' + message + '\n'
                       '  1) 停用该站点并继续（该站点会暂时不可用，可随时恢复）\n'
                       '  2) 取消并退出\n')
        if choice(terminal, '处理 nginx 站点冲突', '1', ('1', '2')) != '1':
            fail('installation cancelled')
        if prompt(terminal, '确认停用请完整输入 ' + str(conflict), '') != str(conflict):
            fail('nginx site path did not match; installation cancelled')
        current = nginx_domain_conflict(domain, site)
        if current is None or current.resolve() != conflict.resolve():
            terminal.write('占用者已变化，重新检测。\n')
            continue
        restore = disable_nginx_conflict(conflict)
        terminal.write(color(terminal, '✔', '32') + ' 已停用 ' + str(conflict) + '。恢复命令：sudo ' + restore + '\n')

def cert_covers_host(cert_path, host):
    """Return True/False if X.509 SAN/CN covers host, or None if unreadable/mocked."""
    openssl = shutil.which('openssl')
    if not openssl or not Path(cert_path).is_file():
        return None
    result = subprocess.run([openssl, 'x509', '-in', str(cert_path), '-noout', '-ext', 'subjectAltName', '-subject'],
                            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            text=True, timeout=15, check=False)
    if result.returncode:
        return None
    target = host.strip('[]').lower()
    sans = []
    for line in result.stdout.splitlines():
        if 'DNS:' in line or 'IP Address:' in line:
            for item in line.split(','):
                item = item.strip()
                if item.startswith('DNS:'):
                    sans.append(('dns', item[4:].strip().lower()))
                elif item.startswith('IP Address:'):
                    sans.append(('ip', item[11:].strip().lower()))
    try:
        target_ip = str(ipaddress.ip_address(target))
    except ValueError:
        target_ip = None
    if sans:
        for kind, value in sans:
            if target_ip is not None and kind == 'ip' and value == target_ip:
                return True
            if target_ip is None and kind == 'dns':
                if value == target:
                    return True
                if value.startswith('*.') and '.' in target and target.split('.', 1)[1] == value[2:]:
                    return True
        return False
    match = re.search(r'(?:^|[,/])\s*CN\s*=\s*([^,/]+)', result.stdout)
    return bool(match and match.group(1).strip().lower() == target)

def write_nginx_site(directory, domain, control_port, cert=None, key=None, *, http_only=False, acme_domains=()):
    ensure_nginx()
    site = nginx_site_path(directory)
    NGINX_SITE_DIR.mkdir(parents=True, exist_ok=True)
    extra = [value for value in acme_domains if value and value != domain]
    checked = list(dict.fromkeys([domain] + extra))
    for item in checked:
        conflict = nginx_domain_conflict(item, site)
        if conflict is not None:
            fail('existing nginx configuration already serves ' + item + ': ' + str(conflict))
    NGINX_ACME_WEBROOT.mkdir(parents=True, exist_ok=True)
    NGINX_ACME_WEBROOT.chmod(0o755)
    if http_only:
        content = (NGINX_HTTP_ONLY.replace('__DOMAIN__', ' '.join(checked))
                   .replace('__WEBROOT__', str(NGINX_ACME_WEBROOT)))
    else:
        if not cert or not key:
            fail('nginx mode requires a certificate and private key')
        slug = 'p2wlan_' + hashlib.sha256(str(directory).encode()).hexdigest()[:12]
        acme_extra = (NGINX_ACME_BLOCK.replace('__ACME_DOMAINS__', ' '.join(extra))
                      .replace('__WEBROOT__', str(NGINX_ACME_WEBROOT)) if extra else '')
        content = (NGINX_SITE.replace('__DOMAIN__', domain)
                   .replace('__ACME_EXTRA__', acme_extra)
                   .replace('__WEBROOT__', str(NGINX_ACME_WEBROOT))
                   .replace('__CERT__', str(cert))
                   .replace('__KEY__', str(key))
                   .replace('__CONTROL__', str(control_port))
                   .replace('__MAP__', slug + '_connection_upgrade')
                   .replace('__SSL_CACHE__', slug + '_ssl'))
    previous = site.read_bytes() if site.exists() else None
    atomic_write(site, content.encode(), 0o644)
    try:
        nginx_test()
        nginx_reload()
    except InstallError:
        if previous is None:
            site.unlink(missing_ok=True)
        else:
            atomic_write(site, previous, 0o644)
        raise
    return site

def remove_nginx_site(directory):
    site = nginx_site_path(directory)
    if not site.exists():
        return
    site.unlink()
    nginx_test()
    try:
        run(['nginx', '-s', 'reload'], timeout=60)
    except InstallError:
        pass

def write_edge_config(config, domain, control_port, https_port, *, sync_control=True):
    edge = config / 'edge'
    edge.mkdir(mode=0o700, exist_ok=True)
    if protected(edge, directory=True).st_uid != os.geteuid():
        fail('unexpected owner of the managed HTTPS configuration directory')
    name = 'nginx.conf' if https_port == 443 else f'nginx-{https_port}.conf'
    target = edge / name
    suffix = f':{https_port}' if https_port != 443 else ''
    try:
        info = target.lstat()
    except FileNotFoundError:
        content = (EDGE_NGINX.replace('__DOMAIN__', domain)
                   .replace('__CONTROL_PORT__', str(control_port))
                   .replace('__HTTPS_SUFFIX__', suffix)
                   .replace('__HTTPS_PORT__', str(https_port)))
        atomic_write(target, content.encode(), 0o644)
    else:
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_mode & 0o022:
            fail('unsafe managed HTTPS configuration file')
        if sync_control:
            text = target.read_text()
            if text.startswith('# Managed by the P2WLAN installer'):
                updated = re.sub(r'proxy_pass http://control:\d+;', f'proxy_pass http://control:{control_port};', text)
                if updated != text:
                    atomic_write(target, updated.encode(), 0o644)
    return name

def install_renewal_hooks(directory, domain, uid, gid, publish, relay_port, nginx_site=None):
    # Certbot runs these commands as root. Keep all executables and state in its
    # own directory, outside the bind mounts writable by application containers.
    name = 'p2wlan-' + hashlib.sha256(str(directory).encode()).hexdigest()[:12]
    hooks = RENEWAL_HOOKS_DIR / name
    hooks.mkdir(parents=True, exist_ok=True, mode=0o700)
    if protected(hooks, directory=True).st_uid != os.geteuid():
        fail('renewal hook directory has an unexpected owner')
    address = ipaddress.ip_address(publish)
    if address.is_unspecified:
        address = ipaddress.ip_address('127.0.0.1' if address.version == 4 else '::1')
    relay = f'[{address}]:{relay_port}' if address.version == 6 else f'{address}:{relay_port}'
    header = ('#!/bin/sh\nset -eu\numask 077\n'
              + 'directory=' + shlex.quote(str(directory)) + '\n'
              + 'live=' + shlex.quote(str(ACME_LIVE_DIR / domain)) + '\n'
              + 'marker=' + shlex.quote(str(hooks / 'edge-stopped')) + '\n'
              + 'domain=' + shlex.quote(domain) + '\n'
              + 'relay=' + shlex.quote(relay) + '\n'
              + 'nginx_site=' + shlex.quote(str(nginx_site) if nginx_site else '') + '\n'
              + f'uid={int(uid)}\ngid={int(gid)}\n'
              + """[ -f "$directory/.env" ] && [ -f "$directory/compose.yml" ] || exit 0
http_port=$(sed -n 's/^P2WLAN_HTTP_PORT=//p' "$directory/.env")
https_port=$(sed -n 's/^P2WLAN_HTTPS_PORT=//p' "$directory/.env")
http_port=${http_port:-80}
https_port=${https_port:-443}
case "$http_port:$https_port" in *[!0-9:]*) exit 1 ;; esac
https="127.0.0.1:$https_port"
compose() { docker compose --env-file "$directory/.env" -f "$directory/compose.yml" "$@"; }
recreate() { compose up -d --no-deps --force-recreate --no-build --pull never --wait --wait-timeout 90 "$1"; }
verify() {
    expected=$(openssl x509 -in "$directory/config/tls.crt" -noout -fingerprint -sha256)
    served=$(timeout 8 openssl s_client -connect "$1" -servername "$domain" </dev/null 2>/dev/null |
             openssl x509 -noout -fingerprint -sha256)
    [ "$served" = "$expected" ] || { echo "renewed certificate is not served on $1" >&2; return 1; }
}
""")
    scripts = {
        'pre': """running=$(compose ps --status running --services)
if [ "$http_port" = 80 ] && echo "$running" | grep -Fxq edge; then
    : > "$marker"
    compose stop edge
fi
""",
        'post': """[ -f "$marker" ] || exit 0
recreate edge
verify "$https"
rm -f "$marker"
""",
        'deploy': """[ "${RENEWED_LINEAGE:-}" = "$live" ] || exit 0
running=$(compose ps --status running --services)
stage=$(mktemp -d "$directory/.renew-XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
install -m 0600 -o "$uid" -g "$gid" "$live/fullchain.pem" "$stage/tls.crt"
install -m 0600 -o "$uid" -g "$gid" "$live/privkey.pem" "$stage/tls.key"
python3 - "$stage" "$directory/config" <<'REPLACE'
from pathlib import Path
import sys
source, destination = map(Path, sys.argv[1:])
for name in ('tls.crt', 'tls.key'):
    (source / name).replace(destination / name)
REPLACE
if echo "$running" | grep -Fxq relay; then recreate relay; verify "$relay"; fi
if echo "$running" | grep -Fxq edge; then recreate edge; verify "$https"; fi
if [ -n "$nginx_site" ] && [ -f "$nginx_site" ]; then
    nginx -t >/dev/null 2>&1 && nginx -s reload >/dev/null 2>&1 || true
fi
""",
    }
    for kind, script in scripts.items():
        atomic_write(hooks / kind, (header + script).encode(), 0o700)
    return hooks

def bind_renewal_hooks(directory, domain, hooks):
    # Older releases used three global symlinks. Move just this registration
    # to its own lineage while preserving Certbot's comments and other options.
    renewal = ACME_LIVE_DIR.parent / 'renewal' / (domain + '.conf')
    original = renewal.read_text()
    match = re.search(r'(?m)^\[renewalparams\][ \t]*$', original)
    if not match:
        fail('missing [renewalparams] in ' + str(renewal))
    start = match.end()
    next_section = re.search(r'(?m)^\[', original[start:])
    end = start + next_section.start() if next_section else len(original)
    section = original[start:end]
    add = []
    for kind, key in (('pre', 'pre_hook'), ('post', 'post_hook'), ('deploy', 'renew_hook')):
        value = str(hooks / kind)
        existing = re.findall(r'(?m)^[ \t]*' + key + r'[ \t]*=[ \t]*(.*?)[ \t]*$', section)
        if existing and existing != [value]:
            fail(f'custom Certbot {key} in {renewal}; integrate the hook at {value} before upgrading')
        if not existing:
            add.append(key + ' = ' + value)
    if add:
        backup = hooks / 'renewal.conf.before-p2wlan'
        if not backup.exists():
            atomic_write(backup, original.encode())
        atomic_write(renewal, (original[:start] + '\n' + '\n'.join(add) + original[start:]).encode())
    for kind in ('pre', 'post', 'deploy'):
        legacy = RENEWAL_HOOKS_DIR / kind / (hooks.name + '.sh')
        if legacy.is_symlink() and Path(os.readlink(legacy)) == (directory / 'config/edge' / (kind + '.sh')):
            legacy.unlink()

def bind_address(value, dev=False):
    try:
        address = ipaddress.ip_address(value)
    except ValueError:
        fail('Relay 绑定地址必须是 IPv4 或 IPv6 地址')
    if dev and not address.is_loopback:
        fail('本机测试的 Relay 绑定 IP 必须是 loopback 地址')
    return address.compressed

def stored_edge_mode(settings):
    mode = settings.get('P2WLAN_EDGE_MODE')
    if mode in ('builtin', 'nginx', 'external'):
        return mode
    return 'builtin' if settings.get('COMPOSE_PROFILES') == 'edge' else 'external'

def saved_deployment(directory):
    config, environment = directory / 'config', directory / '.env'
    if not (config.exists() or environment.exists()):
        return None
    if not config.is_dir() or not environment.is_file():
        fail('partial deployment found; existing configuration was preserved')
    protected(config, directory=True)
    protected(environment)
    snapshot = environment.read_bytes()
    settings = read_env(environment, snapshot)
    if settings.get('P2WLAN_DEV_LOCALHOST') not in ('true', 'false'):
        fail('deployment test/production mode is missing from .env')
    for name in ('control.env', 'relay.env', 'tls.crt', 'tls.key'):
        protected(config / name)
    protected(config / 'data', directory=True)
    return settings, snapshot

def plan_addresses(plan, panel):
    if plan['dev']:
        return access_addresses(plan['control_port'], plan['endpoint'], None)
    if plan['edge_mode'] == 'builtin':
        return access_addresses(plan['control_port'], plan['endpoint'], panel, plan['https_port'])
    if plan['edge_mode'] == 'nginx':
        return access_addresses(plan['control_port'], plan['endpoint'], panel, 443)
    return (access_addresses(plan['control_port'], plan['endpoint'], None)
            + f"\nHTTPS 入口：复用现有 nginx/反向代理；请转发到 http://127.0.0.1:{plan['control_port']} 并配置 TLS。")

def render_summary(terminal, plan, *, directory, target_version, image, source_bundle, expected, existing):
    summary_panel = plan['panel_domain'] or plan['tls_domain'] or (
        endpoint_parts(plan['endpoint'], False)[0] if '://' in plan['endpoint'] else '')
    summary_edge = not plan['dev'] and plan['edge_mode'] == 'builtin'
    summary_nginx = not plan['dev'] and plan['edge_mode'] == 'nginx'
    rows = []
    if source_bundle:
        rows.append(('安装来源', '已校验源码，本机 Docker Compose 构建'))
        rows.append(('源码提交', expected['source_sha']))
    rows += [
        ('目标版本', target_version),
        ('本机构建镜像' if source_bundle else '固定镜像', image),
        ('部署目录', str(directory)),
        ('部署模式', '本机测试' if plan['dev'] else '公网部署'),
        ('HTTPS入口', '本机测试（不启用公网 HTTPS）' if plan['dev'] else
         {'builtin': '内置 edge', 'nginx': '宿主机 nginx（80/443）',
          'external': '复用现有 nginx/反向代理'}[plan['edge_mode']]),
    ]
    if summary_edge:
        rows.append(('网页端口', f"HTTP {plan['http_port']} / HTTPS {plan['https_port']}"))
    elif summary_nginx and summary_panel:
        rows.append(('面板域名', summary_panel))
    rows += [
        ('Relay地址', plan['endpoint']),
        ('Control端口', plan['control_port']),
        ('Relay端口', plan['relay_port']),
        ('metrics端口', plan['metrics_port']),
        ('Relay绑定IP', plan['publish_host']),
        ('证书来源', '本机测试证书' if plan['dev'] else
         {'auto': '自动申请（自动续期）', 'selfsigned': '自签名（本地 CA）',
          'files': '已有证书文件'}[plan['tls_mode']]),
    ]
    if not plan['dev'] and plan['tls_mode'] == 'auto' and plan['tls_domain']:
        rows.append(('证书域名', plan['tls_domain']))
    if plan['tls_cert'] and plan['tls_key']:
        rows += [('证书链路径', plan['tls_cert']), ('私钥路径', plan['tls_key'])]
    rows.append(('启动方式', '只准备' if plan['no_start'] else '安装并启动'))
    summary_rows(terminal, rows)
    if plan['dev']:
        terminal.write('  说明：Control 仅监听 loopback；本机测试不配置公网 HTTPS。\n')
    elif summary_edge and len({plan['http_port'], plan['https_port'], plan['control_port'], plan['relay_port']}) != 4:
        terminal.write(color(terminal, '!', '33') + ' 网页端口与 Control/Relay 端口存在冲突，请选 3 或 4 修改后再部署。\n')
    elif summary_nginx and ({plan['control_port'], plan['relay_port']} & {80, 443}):
        terminal.write(color(terminal, '!', '33') + ' 宿主机 nginx 占用 80/443，请选 4 修改 Control/Relay 端口后再部署。\n')
    terminal.write('\n  计划访问地址\n')
    for line in plan_addresses(plan, summary_panel).splitlines():
        terminal.write('    ' + line + '\n')
    terminal.write('\n  1) 确认部署\n')
    terminal.write('  2) 重新填写' + ('启动方式\n' if existing else '配置\n'))
    if summary_edge:
        terminal.write('  3) 更改网页 HTTP/HTTPS 端口\n')
    if existing:
        terminal.write('  4) 更改 Relay/Control 端口\n')
    if existing and not plan['dev']:
        terminal.write('  5) 更改 HTTPS 入口（内置 edge / 宿主机 nginx / 现有 nginx）\n')
    terminal.write('  0/q) 取消并退出\n')
    return (('1', '2') + (('3',) if summary_edge else ()) + (('4',) if existing else ())
            + (('5',) if existing and not plan['dev'] else ()) + ('0',))

def configure_new(terminal, plan, edit=False):
    previous_dev = plan['dev']
    supplied_tls = bool(args.relay_endpoint and args.tls_cert and args.tls_key)
    step(terminal, '[2/7] 部署模式')
    terminal.write('  1) 公网部署（Control 仅 loopback，HTTPS 入口可内置或复用现有代理）\n'
                   '  2) 本机测试（24 小时测试证书，仅 loopback）\n')
    if edit or not (args.dev_localhost or supplied_tls):
        mode = choice(terminal, '部署模式', '2' if plan['dev'] else '1', ('2',) if args.local_image else ('1', '2'))
        plan['dev'] = mode == '2'
    if previous_dev != plan['dev']:
        if plan['publish_host'] == ('127.0.0.1' if previous_dev else '0.0.0.0'):
            plan['publish_host'] = None
        if previous_dev and not plan['dev']:
            plan['edge_mode'] = args.edge_mode or 'builtin'
        if plan['dev']:
            plan['panel_domain'] = ''
    terminal.write('已选择：' + ('本机测试\n' if plan['dev'] else '公网部署\n'))
    step(terminal, '[3/7] Relay 公告地址')
    if not plan['dev']:
        terminal.write('  说明：客户端与节点通过此公网域名或 IP 连接 Relay。\n')
    parts = None
    if plan['endpoint']:
        try:
            parts = endpoint_parts(plan['endpoint'], plan['dev'])
        except (InstallError, ValueError):
            if not edit and args.relay_endpoint:
                terminal.write('提供的 Relay 地址无效，请重新输入主机和端口。\n')
    if edit or not args.relay_endpoint or parts is None:
        default_host = parts[0] if parts else ('localhost' if plan['dev'] else '')
        if previous_dev and not plan['dev'] and default_host in ('localhost', '127.0.0.1', '::1'):
            default_host = ''
        host = ask(terminal, 'Relay主机（主机名或IP）', default_host,
                   lambda value: relay_host(value, plan['dev']))
        relay_port = ask(terminal, 'Relay端口', parts[1] if parts else 18081, port_number)
        plan['endpoint'] = 'tls://' + ('[' + host + ']' if ':' in host else host) + ':' + str(relay_port)
    else:
        relay_port = parts[1]
    terminal.write('Relay 地址：' + plan['endpoint'] + '\n')
    step(terminal, '[4/7] HTTPS 入口与 TLS 证书')
    if plan['dev']:
        plan['edge_mode'] = 'external'
        plan['panel_domain'] = ''
        plan['tls_cert'] = plan['tls_key'] = None
        terminal.write('使用仅本机测试证书；不会配置公网 HTTPS 或签发可信证书。\n')
    else:
        terminal.write('  HTTPS 入口\n'
                       '    1) 内置 edge（自动生成 nginx 配置，默认使用 80/443）\n'
                       '    2) 自动配置宿主机 nginx（80/443 反代到 Control，推荐）\n'
                       '    3) 复用已有 nginx/反向代理（不启动 edge，不占用 80/443）\n')
        if edit or args.edge_mode is None:
            default = {'builtin': '1', 'nginx': '2', 'external': '3'}[plan['edge_mode']]
            plan['edge_mode'] = {'1': 'builtin', '2': 'nginx', '3': 'external'}[
                choice(terminal, 'HTTPS入口', default, ('1', '2', '3'))]
        if plan['edge_mode'] == 'nginx':
            relay_name = plan_relay_host(plan)
            if edit or args.panel_domain is None:
                plan['panel_domain'] = ask(terminal, '面板域名', plan['panel_domain'] or relay_name,
                                           lambda value: relay_host(value))
            terminal.write('  说明：宿主 nginx 使用 80/443，可与现有站点共用服务器，需 root 权限和可写 /etc/nginx。\n')
        else:
            plan['panel_domain'] = ''
            if plan['edge_mode'] == 'external':
                terminal.write('P2WLAN 不启动 edge；请让现有 nginx 转发到稍后确认的 127.0.0.1:Control 端口并配置 TLS。\n')
        relay_name = plan_relay_host(plan)
        try:
            ipaddress.ip_address(relay_name.strip('[]'))
            relay_is_ip = True
        except ValueError:
            relay_is_ip = False
        external = plan['edge_mode'] == 'external'
        if edit or not plan['tls_mode'] or (external and plan['tls_mode'] == 'auto') or (relay_is_ip and plan['tls_mode'] == 'auto'):
            if external:
                terminal.write('  2) 自签名证书（IP 或主机名，无需域名和邮箱；客户端需信任生成的 CA）\n'
                               '  3) 使用已有证书文件\n')
                default = {'selfsigned': '2', 'files': '3'}.get(plan['tls_mode'], '3')
                plan['tls_mode'] = {'2': 'selfsigned', '3': 'files'}[
                    choice(terminal, 'Relay 证书来源', default, ('2', '3'))]
            else:
                terminal.write("  1) 自动申请 Let's Encrypt 证书（需要域名，自动续期；邮箱可留空）\n"
                               '  2) 自签名证书（IP 或主机名，无需域名和邮箱；客户端需信任生成的 CA）\n'
                               '  3) 使用已有证书文件\n')
                fallback = '2' if relay_is_ip else 'auto'
                default = '2' if (relay_is_ip and plan['tls_mode'] in (None, 'auto')) else {'auto': '1', 'selfsigned': '2', 'files': '3'}[plan['tls_mode'] or fallback]
                def validate_tls_choice(value):
                    if value not in ('1', '2', '3'):
                        fail('请选择 1/2/3')
                    if value == '1' and relay_is_ip:
                        fail('Relay 是 IP，自动申请需要域名；请选 2 自签名或 3 已有证书')
                    return value
                plan['tls_mode'] = {'1': 'auto', '2': 'selfsigned', '3': 'files'}[
                    ask(terminal, '证书来源', default, validate_tls_choice)]
        if plan['tls_mode'] == 'auto':
            def validate_tls_domain(value):
                domain = certificate_domain(value)
                if domain != relay_name.lower():
                    fail('证书域名必须与 Relay 主机名一致：' + relay_name)
                return domain
            plan['tls_domain'] = ask(terminal, '证书域名', plan['tls_domain'] or relay_name, validate_tls_domain)
            if plan['edge_mode'] == 'nginx':
                try:
                    certificate_domain(plan['panel_domain'])
                except InstallError:
                    terminal.write(color(terminal, '!', '33') + ' 自动申请证书要求面板域名也是公网域名，请重新填写。\n')
                    plan['panel_domain'] = ask(terminal, '面板域名', relay_name, certificate_domain)
            plan['tls_email'] = ask(terminal, 'ACME 邮箱（留空跳过）', plan['tls_email'] or '', optional_email)
            plan['tls_cert'] = plan['tls_key'] = None
            terminal.write('将签发证书并自动续期：' + plan['tls_domain'] + '\n')
        elif plan['tls_mode'] == 'selfsigned':
            plan['tls_cert'] = plan['tls_key'] = None
            terminal.write('将生成本地 CA 和覆盖 ' + relay_name +
                           ' 的自签名证书；客户端需信任 config/relay-ca.crt。\n')
        else:
            for field, label, supplied in (('tls_cert', '证书链路径', args.tls_cert), ('tls_key', '私钥路径', args.tls_key)):
                if edit or not supplied:
                    plan[field] = ask(terminal, label, plan[field], tls_path)
                else:
                    try:
                        plan[field] = tls_path(supplied)
                    except (InstallError, OSError, ValueError):
                        plan[field] = ask(terminal, label, supplied, tls_path)
    step(terminal, '[5/7] 监听端口与 Relay 绑定')
    for field, label, supplied in (
        ('control_port', 'Control端口', args.control_port),
        ('metrics_port', 'metrics端口', args.metrics_port),
    ):
        used = (relay_port,) if field == 'control_port' else (relay_port, plan['control_port'])
        if edit or supplied is None or plan[field] in used:
            plan[field] = ask(terminal, label, plan[field], lambda value, used=used: port_number(value, used))
        else:
            plan[field] = port_number(plan[field], used)
    # Recheck after Control may have changed: metrics must use its final value.
    if plan['metrics_port'] == plan['control_port']:
        plan['metrics_port'] = ask(terminal, 'metrics端口', plan['metrics_port'],
                                   lambda value: port_number(value, (relay_port, plan['control_port'])))
    default_bind = plan['publish_host'] or ('127.0.0.1' if plan['dev'] else '0.0.0.0')
    if edit or not args.publish_host:
        plan['publish_host'] = ask(terminal, 'Relay绑定IP', default_bind, lambda value: bind_address(value, plan['dev']))
    else:
        plan['publish_host'] = bind_address(args.publish_host, plan['dev'])
    return plan

def validate_reference(image, local=False):
    pattern = r'sha256:[a-f0-9]{64}' if local else r'[a-z0-9][a-z0-9._:/-]*@sha256:[a-f0-9]{64}'
    if not re.fullmatch(pattern, image or '') or '//' in image:
        fail('image must be pinned to an immutable SHA-256 digest')

def mirror_reference(repository, original):
    if (not re.fullmatch(r'[a-z0-9][a-z0-9.-]*(?::[0-9]{1,5})?/[a-z0-9][a-z0-9._/-]*', repository)
            or '//' in repository or repository.endswith('/') or any(
                part in ('.', '..') for part in repository.split('/'))):
        fail('image mirror must be a registry/repository without scheme, tag or digest')
    return repository + '@' + original.rsplit('@', 1)[1]


def select_released_image(image, expected):
    candidates = list(dict.fromkeys([mirror_reference(repo, image) for repo in args.image_mirror] + [image]))
    for ref in candidates:
        try:
            if not args.offline_image:
                run_logged(['docker', 'pull', ref], '拉取服务端镜像', timeout=600 if ref == image else 180)
            metadata = json.loads(run(['docker', 'image', 'inspect', ref, '--format', '{{json .}}']))
            labels = metadata.get('Config', {}).get('Labels') or {}
            version = labels.get('org.opencontainers.image.version', '')
            commit = labels.get('org.opencontainers.image.revision', '')
            if (ref not in metadata.get('RepoDigests', [])
                    or not re.fullmatch(r'server-v[A-Za-z0-9._-]+', version)
                    or not re.fullmatch(r'[a-f0-9]{40}', commit)
                    or (expected and (version != expected['version'] or commit != expected['source_sha']))):
                fail('image identity does not match the selected digest and release labels')
            return ref, metadata
        except (InstallError, ValueError):
            if ref == candidates[-1]:
                raise
            print('Image mirror unavailable or identity mismatch; trying next fixed-digest source.', file=sys.stderr)
    fail('no verified server image available')


def manifest(path, requested=None):
    try:
        checksum = path.with_name(path.name + '.sha256').read_text().strip()
    except (OSError, UnicodeError):
        fail('image manifest checksum mismatch')
    match = re.fullmatch(r'([a-fA-F0-9]{64}) [ *]SERVER-IMAGE.json', checksum)
    if not match or hashlib.sha256(path.read_bytes()).hexdigest() != match[1].lower():
        fail('image manifest checksum mismatch')
    def unique_object(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                fail('server image manifest contains duplicate keys')
            result[key] = value
        return result
    try:
        data = json.loads(path.read_text(), object_pairs_hook=unique_object)
    except (OSError, UnicodeError, ValueError):
        fail('invalid server image manifest')
    if not isinstance(data, dict) or data.get('schema_version') != 1 or not re.fullmatch(r'server-v[A-Za-z0-9._-]+', data.get('version', '')):
        fail('invalid server image manifest version')
    if requested and data['version'] != requested:
        fail('image manifest does not match requested version')
    if not re.fullmatch(r'[a-f0-9]{40}', data.get('source_sha', '')):
        fail('image manifest requires an exact source SHA')
    image_reference = data.get('image')
    validate_reference(image_reference)
    if data.get('digest') != image_reference.split('@', 1)[1]:
        fail('image manifest digest does not match image reference')
    if data.get('platforms') != ['linux/amd64', 'linux/arm64']:
        fail('image manifest platforms are invalid')
    return data

SOURCE_REQUIRED = {'server/Dockerfile', 'server/.dockerignore', 'server/go.mod', 'server/go.sum',
                   'server/admin-ui/package.json', 'server/admin-ui/package-lock.json',
                   'scripts/install-server-docker.sh',
                   'deploy/selfhost/compose.production.yml', 'deploy/selfhost/compose.build.yml'}
SOURCE_METADATA = {'SERVER-SOURCE.json', 'SERVER-SOURCE.json.sha256'}

def source_member(name):
    if (not isinstance(name, str) or not re.fullmatch(r'[A-Za-z0-9_./-]{1,512}', name)
            or str(PurePosixPath(name)) != name or name.startswith('/')
            or any(part in ('.', '..') for part in name.split('/')) or len(name.split('/')) > 32
            or not (name.startswith('server/') or name in SOURCE_REQUIRED)):
        fail('source manifest contains an unsupported relative path')
    return name

def source_read(root, name, limit, *, destination=None, capture=False):
    """Read via no-follow directory handles and fence each regular file read."""
    parent = os.open(root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
    descriptor = None
    writer = None
    try:
        parts = name.split('/')
        for part in parts[:-1]:
            child = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=parent)
            os.close(parent)
            parent = child
        descriptor = os.open(parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=parent)
        before = os.fstat(descriptor)
        if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1 or before.st_size > limit:
            fail('source files must be bounded regular files without hard links')
        if destination is not None:
            destination.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            writer = destination.open('xb')
        content = bytearray() if capture else None
        digest, length = hashlib.sha256(), 0
        while True:
            block = os.read(descriptor, 1024 * 1024)
            if not block:
                break
            length += len(block)
            if length > limit:
                fail('source file exceeds its size limit')
            digest.update(block)
            if writer is not None:
                writer.write(block)
            if content is not None:
                content.extend(block)
        after = os.fstat(descriptor)
        identity = lambda info: (info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns, info.st_nlink)
        if identity(before) != identity(after) or length != before.st_size:
            fail('source file changed during verification')
        if writer is not None:
            writer.close()
            writer = None
            destination.chmod(0o700 if before.st_mode & 0o111 else 0o600)
        return bytes(content) if content is not None else None, digest.hexdigest(), length
    finally:
        if writer is not None:
            writer.close()
        if descriptor is not None:
            os.close(descriptor)
        os.close(parent)

def verified_source(raw, resources, *, copy=True, exact=False):
    root = Path(raw)
    if root.is_symlink() or not root.is_dir():
        fail('source directory must be a real directory')
    root = root.resolve()
    metadata_bytes, metadata_hash, _ = source_read(root, 'SERVER-SOURCE.json', 1024 * 1024, capture=True)
    checksum, _, _ = source_read(root, 'SERVER-SOURCE.json.sha256', 1024, capture=True)
    try:
        checksum_text = checksum.decode().strip()
    except UnicodeError:
        fail('source manifest checksum mismatch')
    match = re.fullmatch(r'([a-fA-F0-9]{64}) [ *]SERVER-SOURCE.json', checksum_text)
    if not match or metadata_hash != match[1].lower():
        fail('source manifest checksum mismatch')
    def unique_object(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                fail('source manifest contains duplicate keys')
            result[key] = value
        return result
    metadata = json.loads(metadata_bytes, object_pairs_hook=unique_object)
    if (not isinstance(metadata, dict) or metadata.get('schema_version') != 1 or metadata.get('context') != 'server'
            or not isinstance(metadata.get('version'), str) or not isinstance(metadata.get('source_sha'), str)
            or not re.fullmatch(r'server-v[A-Za-z0-9._-]+', metadata.get('version', ''))
            or not re.fullmatch(r'[a-f0-9]{40}', metadata.get('source_sha', ''))):
        fail('source manifest requires a fixed server version, source SHA and server context')
    files = metadata.get('files')
    if not isinstance(files, dict) or not 1 <= len(files) <= 4096 or not SOURCE_REQUIRED.issubset(files):
        fail('source manifest is missing required build files or exceeds its file count limit')
    for name, digest in files.items():
        source_member(name)
        if not isinstance(digest, str) or not re.fullmatch(r'[a-f0-9]{64}', digest):
            fail('source manifest contains an invalid file checksum')
    if exact:
        expected_files = set(files) | SOURCE_METADATA
        expected_directories = {str(parent) for name in files for parent in PurePosixPath(name).parents if str(parent) != '.'}
        observed = set()
        for directory, folders, names in os.walk(root, followlinks=False):
            for name in folders:
                path = Path(directory) / name
                if path.is_symlink() or path.relative_to(root).as_posix() not in expected_directories:
                    fail('saved source directory contains unexpected directories or links')
            for name in names:
                relative = (Path(directory) / name).relative_to(root).as_posix()
                if relative not in expected_files:
                    fail('saved source directory contains unverified files')
                observed.add(relative)
        if observed != expected_files:
            fail('saved source directory is incomplete')
    snapshot = Path(resources.enter_context(tempfile.TemporaryDirectory(prefix='p2wlan-source-'))) if copy else None
    total = len(metadata_bytes) + len(checksum)
    for name, digest in files.items():
        _, actual, size = source_read(root, name, min(64 * 1024 * 1024, 256 * 1024 * 1024 - total),
                                     destination=snapshot / name if snapshot is not None else None)
        if actual != digest:
            fail('source file checksum mismatch: ' + name)
        total += size
    if snapshot is not None:
        (snapshot / 'SERVER-SOURCE.json').write_bytes(metadata_bytes)
        (snapshot / 'SERVER-SOURCE.json.sha256').write_bytes(checksum)
    return dict(metadata=metadata, snapshot=snapshot, root=root, metadata_hash=metadata_hash)

def source_image(directory, commit):
    return 'p2wlan-' + hashlib.sha256(str(directory).encode()).hexdigest()[:12] + '-server:' + commit

def persist_source(directory, bundle, resources):
    parent = directory / 'sources'
    if parent.exists() or parent.is_symlink():
        owner = protected(parent, directory=True)
        if owner.st_uid != os.geteuid():
            fail('saved source parent must belong to the installer user')
    else:
        parent.mkdir(mode=0o700)
    target = parent / bundle['metadata']['source_sha']
    if target.exists() or target.is_symlink():
        owner = protected(target, directory=True)
        if owner.st_uid != os.geteuid():
            fail('saved source must belong to the installer user')
        saved = verified_source(target, resources, copy=False, exact=True)
        if saved['metadata_hash'] != bundle['metadata_hash']:
            fail('saved source SHA already has different release metadata')
        return target
    temporary = Path(tempfile.mkdtemp(prefix='.source-', dir=parent))
    try:
        shutil.copytree(bundle['snapshot'], temporary, dirs_exist_ok=True)
        temporary.rename(target)
    finally:
        if temporary.exists():
            shutil.rmtree(temporary)
    return target

def install(resources):
    if not re.fullmatch(r'[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+', args.repo):
        fail('repo must be OWNER/REPO')
    if args.version and not re.fullmatch(r'server-v[A-Za-z0-9._-]+', args.version):
        fail('version must be a fixed server-vX.Y.Z tag')
    terminal = None
    if interactive and not args.dry_run:
        try:
            terminal = io.TextIOWrapper(open('/dev/tty', 'r+b', buffering=0),
                                        encoding='utf-8', write_through=True)
        except OSError:
            fail('interactive setup requires a terminal; use --non-interactive with --version or --image')
        terminal.write('\n' + color(terminal, '══════════════════════════════════════════════════', '36') + '\n')
        terminal.write('  ' + color(terminal, 'P2WLAN Docker 服务端安装向导', '1;36') + '\n')
        terminal.write('  所有步骤可输入 q 取消；方括号内为默认值。\n')
        terminal.write(color(terminal, '══════════════════════════════════════════════════', '36') + '\n')
        step(terminal, '[1/7] 部署目录')
    if terminal and args.dir is None:
        directory = ask(terminal, '部署目录', '/opt/p2wlan-docker', deployment_directory)
    else:
        directory = deployment_directory(args.dir or '/opt/p2wlan-docker')
        if terminal:
            terminal.write('部署目录：' + str(directory) + '\n')
    if not 10 <= args.wait_timeout <= 600:
        fail('wait timeout must be between 10 and 600 seconds')
    if args.local_image and not args.dev_localhost:
        fail('--local-image is restricted to --dev-localhost tests')
    if args.dev_localhost and (args.tls_cert or args.tls_key):
        fail('choose supplied TLS files or --dev-localhost')
    if len(args.image_mirror) > 4:
        fail('at most four image mirrors are supported')
    for repo in args.image_mirror:
        mirror_reference(repo, 'placeholder@sha256:' + '0' * 64)
    if args.image_mirror or args.offline_image:
        if args.source or args.local_image:
            fail('image mirror/offline-image requires a released image digest')
        if args.offline_image and not (args.image or args.manifest):
            fail('--offline-image requires a local --manifest or explicit --image digest')
    if args.image:
        validate_reference(args.image)
    if args.local_image:
        validate_reference(args.local_image, local=True)
    if args.publish_host:
        address = ipaddress.ip_address(args.publish_host)
        if args.dev_localhost and not address.is_loopback:
            fail('development Relay publication must remain loopback-only')
    config = directory / 'config'
    settings_path = directory / '.env'
    saved = saved_deployment(directory)
    existing = saved is not None
    settings, settings_snapshot = saved if existing else ({}, None)
    if args.dev_localhost and args.edge_mode:
        fail('--edge-mode applies only to public Docker deployments')
    if existing:
        if args.dev_localhost and settings['P2WLAN_DEV_LOCALHOST'] != 'true':
            fail('existing production TLS is preserved; use a separate directory for local tests')
        if args.tls_cert or args.tls_key:
            fail('existing TLS and configuration are preserved; rotate them explicitly')
        if args.metrics_port is not None and str(args.metrics_port) != settings.get('METRICS_PORT'):
            fail('existing metrics port is preserved; change deployment configuration explicitly')
        if args.publish_host and args.publish_host != settings.get('RELAY_PUBLISH_HOST'):
            fail('existing publication is preserved; edit .env explicitly to change it')
    else:
        settings = {}
    def initial_web_ports(saved):
        http = port_number(args.http_port if args.http_port is not None else saved.get('P2WLAN_HTTP_PORT', 80))
        https = port_number(args.https_port if args.https_port is not None else saved.get('P2WLAN_HTTPS_PORT', 443), (http,))
        return {'http_port': http, 'https_port': https}
    web = initial_web_ports(settings)
    target_edge_mode = (args.edge_mode or (stored_edge_mode(settings) if existing
                                           else ('external' if args.dev_localhost else 'builtin')))
    if args.http_port is not None or args.https_port is not None:
        if args.dev_localhost or target_edge_mode == 'external':
            fail('网页端口只适用于启用内置 edge 的公网 Docker 部署')
        if target_edge_mode == 'nginx':
            fail('宿主机 nginx 模式固定使用 80/443，不接受网页端口参数')
    selection = bool(args.source or args.version or args.image or args.local_image or args.manifest)
    source_bundle = None
    expected = None
    if args.source:
        source_bundle = verified_source(args.source, resources, copy=not args.dry_run)
    elif not selection and existing and settings.get('P2WLAN_INSTALL_MODE') == 'source':
        stored_commit = settings.get('P2WLAN_COMMIT', '')
        stored_source = directory / 'sources' / stored_commit
        if (not re.fullmatch(r'[a-f0-9]{40}', stored_commit)
                or settings.get('P2WLAN_SOURCE_DIR') != str(stored_source)
                or settings.get('P2WLAN_BUILD_IMAGE') != source_image(directory, stored_commit)):
            fail('saved source deployment identity is invalid')
        source_bundle = verified_source(stored_source, resources, copy=not args.dry_run, exact=True)
        if (source_bundle['metadata']['version'] != settings.get('P2WLAN_VERSION')
                or source_bundle['metadata']['source_sha'] != stored_commit):
            fail('saved source identity does not match deployment settings')
    elif not selection and not existing and (script_dir.parent / 'SERVER-SOURCE.json').is_file():
        source_bundle = verified_source(script_dir.parent, resources, copy=not args.dry_run)
    if source_bundle is not None:
        expected = source_bundle['metadata']
        selection = True
        template = (source_bundle['snapshot'] or source_bundle['root']) / 'deploy/selfhost/compose.production.yml'
    else:
        template = next((path for path in (script_dir / 'compose.production.yml', script_dir.parent / 'deploy/selfhost/compose.production.yml') if path.is_file()), None)
    if template is None:
        fail('compose.production.yml is missing; use the complete Docker deployment bundle')
    if args.dry_run:
        if not existing:
            control_port = port_number(args.control_port if args.control_port is not None else 18080)
            metrics_port = port_number(args.metrics_port if args.metrics_port is not None else 18082, (control_port,))
            endpoint = args.relay_endpoint or ('tls://localhost:18081' if args.dev_localhost else '')
            relay_port = endpoint_parts(endpoint, args.dev_localhost)[1] if endpoint else 18081
            port_number(control_port, (relay_port,))
            port_number(metrics_port, (relay_port, control_port))
            if target_edge_mode == 'builtin':
                check_edge_ports(control_port, relay_port, web['http_port'], web['https_port'])
            elif target_edge_mode == 'nginx':
                if args.http_port is not None or args.https_port is not None:
                    fail('宿主机 nginx 模式固定使用 80/443，不接受网页端口参数')
                if {control_port, relay_port} & {80, 443}:
                    fail('宿主机 nginx 模式要求 Control 和 Relay 端口不是 80 或 443')
        elif target_edge_mode == 'builtin':
            check_edge_ports(int(settings['CONTROL_PORT']), int(settings['RELAY_PORT']), web['http_port'], web['https_port'])
        elif target_edge_mode == 'nginx':
            if args.http_port is not None or args.https_port is not None:
                fail('宿主机 nginx 模式固定使用 80/443，不接受网页端口参数')
            if {int(settings['CONTROL_PORT']), int(settings['RELAY_PORT'])} & {80, 443}:
                fail('宿主机 nginx 模式要求 Control 和 Relay 端口不是 80 或 443')
        if source_bundle is not None:
            print('Would build source ' + expected['version'] + ' commit=' + expected['source_sha'] + ' with Docker Compose')
        else:
            print('Would deploy ' + (args.image or args.local_image or args.version or settings.get('P2WLAN_IMAGE', 'a fixed server release')))
        if target_edge_mode == 'builtin':
            print(f"网页端口：HTTP {web['http_port']} / HTTPS {web['https_port']}")
        elif target_edge_mode == 'nginx':
            print('HTTPS 入口：宿主机 nginx，HTTP 80 / HTTPS 443 反向代理到 Control')
        else:
            print('HTTPS 入口：复用现有 nginx/反向代理（不启动 edge）')
        print(f'Directory: {directory}; start={not args.no_start}; health timeout={args.wait_timeout}s')
        return
    adjacent = script_dir / 'SERVER-IMAGE.json'
    if source_bundle is not None:
        pass
    elif args.manifest:
        expected = manifest(Path(args.manifest))
        args.image = expected['image']
    elif not selection and existing:
        args.image = settings.get('P2WLAN_IMAGE')
        if settings.get('P2WLAN_DEV_LOCALHOST') == 'true':
            args.dev_localhost = True
            if (args.image or '').startswith('sha256:'):
                args.local_image, args.image = args.image, None
    elif not selection and adjacent.is_file():
        expected = manifest(adjacent)
        args.image = expected['image']
    elif not selection and terminal:
        args.version = prompt(terminal, '固定服务端版本（server-vX.Y.Z）')
        if not re.fullmatch(r'server-v[A-Za-z0-9._-]+', args.version):
            fail('version must be a fixed server-vX.Y.Z tag')
    if source_bundle and (args.image_mirror or args.offline_image):
        fail('image mirror/offline-image does not apply to local source builds')
    if not (source_bundle or args.version or args.image or args.local_image):
        fail('provide --source, --version or --image, or use --interactive')
    # Fetch metadata into an ephemeral directory so the complete plan can be
    # confirmed before pulling an image or creating the persistent deployment.
    if args.version:
        with tempfile.TemporaryDirectory(prefix='p2wlan-image-') as temporary:
            metadata_dir = Path(temporary)
            for name in ('SERVER-IMAGE.json', 'SERVER-IMAGE.json.sha256'):
                url = f'https://github.com/{args.repo}/releases/download/{args.version}/{name}'
                with urllib.request.urlopen(url, timeout=30) as response:
                    data = response.read(64 * 1024 + 1)
                if len(data) > 64 * 1024:
                    fail('image manifest exceeds its size limit')
                (metadata_dir / name).write_bytes(data)
            expected = manifest(metadata_dir / 'SERVER-IMAGE.json', args.version)
            args.image = expected['image']
    image = source_image(directory, expected['source_sha']) if source_bundle else args.local_image or args.image
    if source_bundle is None:
        validate_reference(image, local=bool(args.local_image))

    def plan_for(saved):
        if saved:
            endpoint = '沿用已有 Relay catalog'
            for line in (directory / 'config/control.env').read_text().splitlines():
                if line.startswith('RELAY_CATALOG_JSON='):
                    try:
                        catalog = json.loads(line.split('=', 1)[1])
                        if catalog and isinstance(catalog[0].get('endpoint'), str):
                            host, port = endpoint_parts(catalog[0]['endpoint'], saved['P2WLAN_DEV_LOCALHOST'] == 'true')
                            endpoint = 'tls://' + ('[' + host + ']' if ':' in host else host) + ':' + str(port)
                    except (InstallError, ValueError, TypeError, AttributeError, KeyError, IndexError):
                        pass
                    break
            return dict(**initial_web_ports(saved), dev=saved['P2WLAN_DEV_LOCALHOST'] == 'true', endpoint=endpoint,
                        edge_mode=stored_edge_mode(saved),
                        panel_domain=saved.get('P2WLAN_PANEL_DOMAIN', ''),
                        tls_cert=str(directory / 'config/tls.crt'), tls_key=str(directory / 'config/tls.key'),
                        tls_mode=saved.get('P2WLAN_TLS_MODE', 'files'),
                        tls_domain=saved.get('P2WLAN_TLS_DOMAIN') or '',
                        tls_email=None,
                        control_port=port_number(saved.get('CONTROL_PORT', '')),
                        metrics_port=port_number(saved.get('METRICS_PORT', '')),
                        relay_port=port_number(saved.get('RELAY_PORT', '')),
                        publish_host=saved.get('RELAY_PUBLISH_HOST', ''), no_start=args.no_start)
        return dict(**initial_web_ports(saved), dev=args.dev_localhost, endpoint=args.relay_endpoint or '',
                    edge_mode=('external' if args.dev_localhost else args.edge_mode or 'builtin'),
                    panel_domain=args.panel_domain or '',
                    tls_cert=args.tls_cert, tls_key=args.tls_key,
                    tls_mode=args.tls_mode or ('files' if args.tls_cert and args.tls_key else None),
                    tls_domain=args.tls_domain, tls_email=args.tls_email,
                    control_port=args.control_port if args.control_port is not None else 18080,
                    metrics_port=args.metrics_port if args.metrics_port is not None else 18082,
                    publish_host=args.publish_host, no_start=args.no_start)

    plan = plan_for(settings)
    if existing and args.relay_endpoint:
        old_host, _ = endpoint_parts(plan['endpoint'], plan['dev'])
        new_host, new_relay = endpoint_parts(args.relay_endpoint, plan['dev'])
        if new_host != old_host:
            fail('existing certificate is bound to ' + old_host +
                 '; keep the Relay host and change only its port')
        new_relay = port_number(new_relay, (plan['metrics_port'],))
        plan['relay_port'] = new_relay
        plan['endpoint'] = endpoint_with_port(plan['endpoint'], new_relay)
    if existing and args.control_port is not None:
        plan['control_port'] = port_number(args.control_port, (plan['relay_port'], plan['metrics_port']))
    saved_edge_mode = plan['edge_mode']
    if existing and args.edge_mode:
        plan['edge_mode'] = args.edge_mode
    if plan['dev']:
        plan['edge_mode'] = 'external'
    if (existing and saved_edge_mode == 'nginx' and plan['edge_mode'] == 'builtin'
            and (nginx_site_path(directory).exists() or nginx_site_path(directory).is_symlink())):
        fail('host nginx still owns 80/443; preserve its configured site or explicitly remove it before switching')
    if args.panel_domain:
        if plan['edge_mode'] != 'nginx':
            fail('--panel-domain requires --edge-mode nginx')
        plan['panel_domain'] = relay_host(args.panel_domain, False)
    elif plan['panel_domain'] and plan['edge_mode'] == 'nginx':
        plan['panel_domain'] = relay_host(plan['panel_domain'], False)
    if plan['dev'] or plan['edge_mode'] != 'nginx':
        plan['panel_domain'] = ''
    edge_mode_changed = existing and plan['edge_mode'] != saved_edge_mode
    if (plan['edge_mode'] == 'external' and plan['tls_mode'] == 'auto'
            and (not existing or edge_mode_changed) and (not terminal or args.edge_mode is not None)):
        fail('复用现有 nginx/反向代理时不能使用自动 HTTP-01 证书；请用 --tls-mode files 复用已有证书')
    edit = False
    if terminal:
        while True:
            if existing:
                step(terminal, '[2-5/7] 检测到已有部署')
                terminal.write('  将升级/重装选定版本，并沿用凭据、证书和数据库。\n')
                terminal.write('  当前版本：' + settings.get('P2WLAN_VERSION', '未知') + '\n')
            else:
                plan = configure_new(terminal, plan, edit)
                plan['relay_port'] = endpoint_parts(plan['endpoint'], plan['dev'])[1]
            step(terminal, '[6/7] 启动方式')
            if edit or not args.no_start:
                terminal.write('  1) 安装并启动（等待本机健康检查）\n  2) 只准备，不启动或重新创建容器\n')
                plan['no_start'] = choice(terminal, '启动方式', '2' if plan['no_start'] else '1', ('1', '2')) == '2'
            else:
                terminal.write('  已通过 --no-start 指定：只准备，不启动或重新创建容器。\n')
            target_version = expected['version'] if expected else args.version or '镜像版本将在拉取后核验'
            if source_bundle:
                image = source_image(directory, expected['source_sha'])
            step(terminal, '[7/7] 部署摘要')
            summary_actions = render_summary(
                terminal, plan, directory=directory, target_version=target_version,
                image=image, source_bundle=source_bundle, expected=expected, existing=existing)
            action = choice(terminal, '确认部署', '1', summary_actions)
            while action in ('3', '4', '5'):
                if action == '3':
                    edit_web_ports(terminal, plan, {})
                elif action == '4':
                    edit_service_ports(terminal, plan)
                else:
                    edit_edge_mode(terminal, plan, directory, saved_edge_mode)
                step(terminal, '[7/7] 更新后的部署摘要')
                summary_actions = render_summary(
                    terminal, plan, directory=directory, target_version=target_version,
                    image=image, source_bundle=source_bundle, expected=expected, existing=existing)
                action = choice(terminal, '确认部署', '1', summary_actions)
            if action == '0':
                fail('installation cancelled')
            if action == '1':
                break
            edit = True
            if not existing:
                step(terminal, '[1/7] 重新填写部署目录')
                selected = ask(terminal, '部署目录', str(directory), deployment_directory)
                if selected != directory:
                    directory = selected
                    config, settings_path = directory / 'config', directory / '.env'
                    saved = saved_deployment(directory)
                    existing = saved is not None
                    settings, settings_snapshot = saved if existing else ({}, None)
                    if existing:
                        plan = plan_for(settings)
                        saved_edge_mode = plan['edge_mode']
    elif not existing:
        endpoint = plan['endpoint'] or ('tls://localhost:18081' if plan['dev'] else '')
        if not endpoint:
            fail('new deployment requires --relay-endpoint and TLS files, or --dev-localhost')
        host, relay_port = endpoint_parts(endpoint, plan['dev'])
        plan['endpoint'], plan['relay_port'] = endpoint, relay_port
        plan['control_port'] = port_number(plan['control_port'], (relay_port,))
        plan['metrics_port'] = port_number(plan['metrics_port'], (relay_port, plan['control_port']))
        plan['publish_host'] = bind_address(plan['publish_host'] or ('127.0.0.1' if plan['dev'] else '0.0.0.0'), plan['dev'])
        if not plan['dev'] and plan['tls_mode'] not in ('auto', 'selfsigned'):
            plan['tls_cert'], plan['tls_key'] = tls_path(plan['tls_cert'] or ''), tls_path(plan['tls_key'] or '')
    if (existing and saved_edge_mode == 'nginx' and plan['edge_mode'] == 'builtin'
            and (nginx_site_path(directory).exists() or nginx_site_path(directory).is_symlink())):
        fail('host nginx still owns 80/443; preserve its configured site or explicitly remove it before switching')
    if plan['dev'] or plan['edge_mode'] != 'nginx':
        plan['panel_domain'] = ''
    if plan['control_port'] == plan['relay_port']:
        fail('Control 和 Relay 端口必须不同')
    if len({plan['control_port'], plan['relay_port'], plan['metrics_port']}) != 3:
        fail(f'Control、Relay 和 metrics（{plan["metrics_port"]}）的端口必须各不相同')
    if not plan['dev']:
        if plan['tls_mode'] is None:
            plan['tls_mode'] = 'auto' if (args.tls_domain or args.tls_email) else 'files'
        if plan['tls_mode'] == 'auto':
            if not plan['tls_domain']:
                fail('--tls-mode auto requires --tls-domain')
            plan['tls_domain'] = certificate_domain(plan['tls_domain'])
            plan['tls_email'] = optional_email(plan['tls_email'] or '')
            relay_name = plan_relay_host(plan)
            try:
                ipaddress.ip_address(relay_name.strip('[]'))
            except ValueError:
                pass
            else:
                fail('Relay 是 IP，自动申请需要域名；请选 2 自签名或 3 已有证书')
            if plan['tls_domain'] != relay_name.lower():
                fail('--tls-domain must equal the Relay host')
            if plan['edge_mode'] == 'nginx' and plan['panel_domain']:
                plan['panel_domain'] = certificate_domain(plan['panel_domain'])
            plan['tls_cert'] = plan['tls_key'] = None
        elif plan['tls_mode'] == 'selfsigned':
            plan['tls_cert'] = plan['tls_key'] = None
    args.dev_localhost, args.relay_endpoint = plan['dev'], plan['endpoint']
    edge_enabled = (not plan['dev']) and plan['edge_mode'] == 'builtin'
    nginx_enabled = (not plan['dev']) and plan['edge_mode'] == 'nginx'
    panel = ((plan['panel_domain'] or plan['tls_domain'] or plan_relay_host(plan))
             if (edge_enabled or nginx_enabled) else None)
    def addresses():
        return plan_addresses(plan, panel)
    resources.enter_context(show_failed_addresses(addresses))
    if edge_enabled:
        check_edge_ports(plan['control_port'], plan['relay_port'], plan['http_port'], plan['https_port'])
        if not existing and not terminal and plan['tls_mode'] == 'auto':
            require_edge_port(80)
    elif nginx_enabled:
        if {plan['control_port'], plan['relay_port']} & {80, 443}:
            fail('宿主机 nginx 模式要求 Control 和 Relay 端口不是 80 或 443')
        if args.http_port is not None or args.https_port is not None:
            fail('宿主机 nginx 模式固定使用 80/443，不接受网页端口参数')
    elif args.http_port is not None or args.https_port is not None:
        fail('网页端口只适用于启用内置 edge 的公网 Docker 部署')
    args.control_port, args.metrics_port = plan['control_port'], plan['metrics_port']
    args.publish_host, args.no_start = plan['publish_host'], plan['no_start']
    if args.local_image and not args.dev_localhost:
        fail('--local-image is restricted to --dev-localhost tests')
    if not shutil.which('docker'):
        fail('install Docker Engine and the Docker Compose plugin first')
    if os.environ.get('DOCKER_HOST') and not os.environ['DOCKER_HOST'].startswith('unix://'):
        fail('a local Docker Engine is required for private bind mounts')
    host = run(['docker', 'context', 'inspect', '--format', '{{.Endpoints.docker.Host}}'])
    if not host.startswith('unix://'):
        fail('a local Docker Engine context is required')
    info = json.loads(run(['docker', 'info', '--format', '{{json .}}']))
    if info.get('OSType') != 'linux' or any('rootless' in option or 'userns' in option for option in info.get('SecurityOptions', [])):
        fail('this installer requires local rootful Linux Docker without user namespace remapping')
    run(['docker', 'compose', 'version', '--short'])
    help_text = run(['docker', 'compose', 'up', '--help'])
    if '--wait' not in help_text or '--wait-timeout' not in help_text:
        fail('upgrade Docker Compose: up --wait and --wait-timeout are required')
    project = 'p2wlan-' + hashlib.sha256(str(directory).encode()).hexdigest()[:12]
    if nginx_enabled:
        check_host_nginx_ports(terminal, plan, project, existing=existing, directory=directory)
        if plan['edge_mode'] == 'builtin':
            nginx_enabled, edge_enabled = False, True
            panel = plan['tls_domain'] or plan_relay_host(plan)
    if nginx_enabled:
        resolve_nginx_site_conflict(terminal, panel, nginx_site_path(directory))
        if not existing and plan['tls_mode'] == 'auto' and plan['tls_domain'] and plan['tls_domain'] != panel:
            resolve_nginx_site_conflict(terminal, plan['tls_domain'], nginx_site_path(directory))
    # Resolve host-port conflicts before building or pulling anything so a
    # conflicting Relay or Control port can be replaced in the same run.
    resolve_service_ports(terminal, plan, project)
    args.relay_endpoint, args.control_port = plan['endpoint'], plan['control_port']
    args.metrics_port, args.publish_host = plan['metrics_port'], plan['publish_host']
    if edge_enabled:
        previous_ports = plan['http_port'], plan['https_port']
        resolve_web_ports(terminal, plan, project, issue_certificate=not existing)
        if terminal and previous_ports != (plan['http_port'], plan['https_port']):
            terminal.write(f"将使用 HTTP {plan['http_port']} / HTTPS {plan['https_port']}\n" + addresses() + '\n')
            if choice(terminal, '确认使用这些网页端口（1 继续，0 退出）', '1', ('1', '0')) == '0':
                fail('installation cancelled')
        if existing and plan['tls_mode'] == 'auto' and plan['http_port'] != 80 and web_port_conflicts([80], project):
            print('现有证书将继续使用。Certbot HTTP-01 自动续期时仍须释放公网 TCP 80。', file=sys.stderr)
    args.tls_mode, args.tls_domain, args.tls_email = plan['tls_mode'], plan['tls_domain'], plan['tls_email']
    args.tls_cert, args.tls_key = plan['tls_cert'], plan['tls_key']
    account = admin_account(terminal) if terminal and not existing else None
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    owner = protected(directory, directory=True)
    if owner.st_uid != os.geteuid():
        fail('deployment directory must belong to the installer user; run with its owner')
    lock_fd = os.open(directory / '.install.lock', os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    with os.fdopen(lock_fd, 'w') as lock:
        if os.fstat(lock.fileno()).st_nlink != 1:
            fail('unsafe installation lock')
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            fail('another installation is already using this directory')
        # Recheck after acquiring the directory lock: no second installer may
        # rotate configuration that appeared while Docker was being inspected.
        if existing != (config.exists() or settings_path.exists()) or (existing and settings_path.read_bytes() != settings_snapshot):
            fail('deployment changed; rerun to preserve the new configuration')
        with tempfile.TemporaryDirectory(prefix='.setup-', dir=directory) as temporary:
            stage = Path(temporary)
            saved_source = None
            build_image = None
            metadata = None
            if source_bundle:
                saved_source = persist_source(directory, source_bundle, resources)
                build_image = source_image(directory, expected['source_sha'])
                build_env = dict(os.environ, P2WLAN_BUILD_CONTEXT=str(saved_source / 'server'),
                                 P2WLAN_BUILD_IMAGE=build_image, P2WLAN_VERSION=expected['version'],
                                 P2WLAN_COMMIT=expected['source_sha'])
                arch = info.get('Architecture', '')
                arch = {'x86_64': 'amd64', 'aarch64': 'arm64'}.get(arch, arch)
                platform = os.environ.get('DOCKER_DEFAULT_PLATFORM') or 'linux/' + arch
                previous_id = settings.get('P2WLAN_IMAGE', '')
                if (existing and settings.get('P2WLAN_INSTALL_MODE') == 'source'
                        and settings.get('P2WLAN_BUILD_MANIFEST') == source_bundle['metadata_hash']
                        and arch and settings.get('P2WLAN_BUILD_PLATFORM') == platform
                        and re.fullmatch(r'sha256:[a-f0-9]{64}', previous_id)):
                    try:
                        cached = json.loads(run(['docker', 'image', 'inspect', previous_id, '--format', '{{json .}}']))
                    except InstallError:
                        cached = {}
                    actual = '/'.join(filter(None, (cached.get('Os'), cached.get('Architecture'), cached.get('Variant'))))
                    if cached.get('Id') == previous_id and (actual == platform or
                            ('/'.join(actual.split('/')[:2]) == platform and platform.count('/') == 1)):
                        metadata = cached
                if metadata is None:
                    try:
                        run_logged(['docker', 'compose', '--project-name', project + '-build', '--env-file', '/dev/null',
                                    '-f', str(saved_source / 'deploy/selfhost/compose.build.yml'), 'build', 'builder'],
                                   '构建服务端镜像', timeout=1800, env=build_env)
                    except InstallError:
                        fail('source build failed; existing runtime configuration and data were preserved')
                else:
                    print('  ✔ 复核已构建的镜像身份')
                image = build_image
            elif not args.local_image:
                if args.image_mirror or args.offline_image:
                    image, metadata = select_released_image(image, expected)
                else:
                    try:
                        run_logged(['docker', 'pull', image], '拉取服务端镜像', timeout=600)
                    except InstallError:
                        fail('image pull failed; check registry access/network and docker login if the image is private')
            if metadata is None:
                metadata = json.loads(run(['docker', 'image', 'inspect', image, '--format', '{{json .}}']))
            labels = metadata.get('Config', {}).get('Labels') or {}
            version = labels.get('org.opencontainers.image.version', '')
            commit = labels.get('org.opencontainers.image.revision', '')
            if args.local_image:
                if metadata.get('Id') != image:
                    fail('local image identity mismatch')
            elif source_bundle:
                if (version != expected['version'] or commit != expected['source_sha']
                        or not re.fullmatch(r'sha256:[a-f0-9]{64}', metadata.get('Id', ''))):
                    fail('built image identity does not match the verified source')
                image = metadata['Id']
            else:
                if (not re.fullmatch(r'server-v[A-Za-z0-9._-]+', version)
                        or not re.fullmatch(r'[a-f0-9]{40}', commit)
                        or image not in metadata.get('RepoDigests', [])):
                    fail('image must be a released server digest with version/source labels')
                if expected and (version != expected['version'] or commit != expected['source_sha']):
                    fail('image identity does not match the release manifest')
            common = ['docker', 'run', '--rm', '--network', 'none', '--read-only', '--cap-drop', 'ALL',
                      '--security-opt', 'no-new-privileges=true']
            if args.offline_image:
                common += ['--pull', 'never']
            if not args.local_image:
                for component in ('control', 'relay'):
                    identity = run(common + ['--entrypoint', f'/usr/local/bin/p2wlan-{component}', image, '--version'])
                    if identity != f'p2wlan-{component} {version} ({commit})':
                        fail('image binary identity does not match its release labels')
            if existing:
                for name in ('control.env', 'relay.env', 'tls.crt', 'tls.key'):
                    protected(config / name)
                protected(config / 'data', directory=True)
                candidate = config
                settings = dict(settings)
            else:
                endpoint = args.relay_endpoint or ('tls://localhost:18081' if args.dev_localhost else '')
                if not endpoint:
                    fail('new deployment requires --relay-endpoint and TLS files, or --dev-localhost')
                self_signed_ca = None
                if args.tls_mode == 'auto':
                    nginx_site = nginx_site_path(directory) if nginx_enabled else None
                    hooks = install_renewal_hooks(directory, args.tls_domain, os.geteuid() or 10001,
                                                  os.getegid() if os.geteuid() else 10001,
                                                  args.publish_host, plan['relay_port'], nginx_site=nginx_site)
                    if nginx_enabled:
                        write_nginx_site(directory, panel, plan['control_port'], http_only=True,
                                         acme_domains=[args.tls_domain, panel])
                    try:
                        args.tls_cert, args.tls_key = request_certificate(
                            args.tls_domain, args.tls_email, hooks, webroot=nginx_enabled,
                            extra_domains=[plan['panel_domain']] if nginx_enabled else [])
                    except InstallError:
                        if nginx_enabled:
                            remove_nginx_site(directory)
                        raise
                elif args.tls_mode == 'selfsigned':
                    args.tls_cert, args.tls_key, self_signed_ca = self_signed_certificate(
                        stage, endpoint_parts(endpoint, False)[0],
                        [plan['panel_domain']] if nginx_enabled else [])
                uid = os.geteuid() or 10001
                gid = os.getegid() if os.geteuid() else 10001
                if uid <= 0 or gid <= 0:
                    fail('a non-root container UID/GID is required')
                if os.geteuid() == 0:
                    os.chown(stage, uid, gid)
                generator = ['--mode', 'docker', '--output', '/output/config', '--relay-endpoint', endpoint,
                             '--control-port', str(args.control_port), '--metrics-port', str(args.metrics_port)]
                if args.dev_localhost:
                    generator += ['--dev-localhost']
                else:
                    for source_path, destination in ((args.tls_cert, 'input.crt'), (args.tls_key, 'input.key')):
                        if not source_path or not Path(source_path).is_file():
                            fail('provide readable --tls-cert and --tls-key files')
                        shutil.copyfile(source_path, stage / destination)
                        (stage / destination).chmod(0o600)
                        if os.geteuid() == 0:
                            os.chown(stage / destination, uid, gid)
                    generator += ['--tls-cert', '/output/input.crt', '--tls-key', '/output/input.key']
                print('▶ 生成 Control/Relay 配置')
                if account:
                    generator += ['--admin-user', account[0]]
                try:
                    run(common + (['--interactive'] if account else []) + ['--user', f'{uid}:{gid}', '--mount',
                        f'type=bind,src={stage},dst=/output', '--entrypoint', '/usr/local/bin/p2wlan-config', image]
                        + generator, timeout=60, input_text=account[1] + '\n' if account else None)
                except InstallError:
                    fail('configuration generation failed; verify Relay endpoint, matching TLS chain/key and certificate hostname/validity')
                if self_signed_ca is not None:
                    shutil.copyfile(self_signed_ca, stage / 'config/relay-ca.crt')
                    (stage / 'config/relay-ca.crt').chmod(0o644)
                candidate = stage / 'config'
                for name in ('control.env', 'relay.env', 'tls.crt', 'tls.key', 'compose.env'):
                    protected(candidate / name)
                protected(candidate, directory=True)
                protected(candidate / 'data', directory=True)
                settings = read_env(candidate / 'compose.env')
                settings['RELAY_PUBLISH_HOST'] = args.publish_host or ('127.0.0.1' if args.dev_localhost else '0.0.0.0')
            saved_control = saved_relay = None
            ports_changed = False
            if existing:
                saved_control = port_number(settings.get('CONTROL_PORT', ''))
                saved_relay = port_number(settings.get('RELAY_PORT', ''))
                ports_changed = (saved_control, saved_relay) != (plan['control_port'], plan['relay_port'])
                settings['CONTROL_PORT'] = str(plan['control_port'])
                settings['RELAY_PORT'] = str(plan['relay_port'])
            for key in ('P2WLAN_UID', 'P2WLAN_GID'):
                if not settings.get(key, '').isdigit() or int(settings[key]) <= 0:
                    fail('Compose requires a non-root UID/GID')
            for key in ('CONTROL_PORT', 'RELAY_PORT', 'METRICS_PORT'):
                if not settings.get(key, '').isdigit() or not 1 <= int(settings[key]) <= 65535:
                    fail('invalid deployment port')
            publish = ipaddress.ip_address(settings.get('RELAY_PUBLISH_HOST', ''))
            if args.dev_localhost and not publish.is_loopback:
                fail('development publication must stay loopback-only')
            settings.update(P2WLAN_IMAGE=image, P2WLAN_CONFIG_DIR=str(config), COMPOSE_PROJECT_NAME=project,
                            P2WLAN_VERSION=version, P2WLAN_COMMIT=commit,
                            P2WLAN_DEV_LOCALHOST='true' if args.dev_localhost else 'false',
                            P2WLAN_INSTALL_MODE='source' if source_bundle else 'image')
            if not args.dev_localhost and not existing:
                settings.update(P2WLAN_TLS_MODE=args.tls_mode or 'files',
                                P2WLAN_TLS_DOMAIN=args.tls_domain or endpoint_parts(args.relay_endpoint, False)[0])
            settings['P2WLAN_EDGE_MODE'] = plan['edge_mode']
            if edge_enabled:
                settings.update(COMPOSE_PROFILES='edge',
                                P2WLAN_HTTP_PORT=str(plan['http_port']), P2WLAN_HTTPS_PORT=str(plan['https_port']),
                                P2WLAN_EDGE_CONF=write_edge_config(candidate, panel, args.control_port,
                                                                   plan['https_port'], sync_control=not ports_changed))
                settings.pop('P2WLAN_NGINX_SITE', None)
                settings.pop('P2WLAN_PANEL_DOMAIN', None)
            else:
                settings.pop('COMPOSE_PROFILES', None)
                settings.pop('P2WLAN_EDGE_CONF', None)
                settings.pop('P2WLAN_HTTP_PORT', None)
                settings.pop('P2WLAN_HTTPS_PORT', None)
                if nginx_enabled:
                    settings['P2WLAN_NGINX_SITE'] = str(nginx_site_path(directory))
                    settings['P2WLAN_PANEL_DOMAIN'] = plan['panel_domain'] or panel
                else:
                    settings.pop('P2WLAN_NGINX_SITE', None)
                    settings.pop('P2WLAN_PANEL_DOMAIN', None)
            if source_bundle:
                settings.update(P2WLAN_SOURCE_DIR=str(saved_source), P2WLAN_BUILD_IMAGE=build_image,
                                P2WLAN_BUILD_MANIFEST=source_bundle['metadata_hash'], P2WLAN_BUILD_PLATFORM=platform)
            else:
                for field in ('P2WLAN_SOURCE_DIR', 'P2WLAN_BUILD_IMAGE', 'P2WLAN_BUILD_MANIFEST', 'P2WLAN_BUILD_PLATFORM'):
                    settings.pop(field, None)
            staged_compose = stage / 'compose.yml'
            shutil.copyfile(template, staged_compose)
            staged_env = stage / '.env'
            write_env(staged_env, settings)
            # Validate against the candidate mounts before committing files.
            validation_env = dict(os.environ, **settings)
            validation_env['P2WLAN_CONFIG_DIR'] = str(candidate)
            base = ['docker', 'compose', '--project-name', project]
            if edge_enabled:
                base += ['--profile', 'edge']
            run(base + ['--env-file', str(staged_env), '-f', str(staged_compose), 'config', '--quiet'], env=validation_env)
            if edge_enabled and not args.no_start:
                run_logged(['docker', 'pull', os.environ.get('P2WLAN_EDGE_IMAGE', EDGE_IMAGE_DEFAULT)],
                           '拉取 HTTPS edge 镜像', timeout=600)
            if (edge_enabled or nginx_enabled) and args.tls_mode == 'auto':
                if existing and saved_edge_mode == 'builtin' and nginx_enabled:
                    print(color(sys.stdout, '!', '33') + ' 原内置 edge 使用 Certbot standalone 签发；'
                          '下次续期前如 Certbot 配置仍为 authenticator = standalone，请改用 webroot 或停用占用 80 的站点。')
                if existing and not ports_changed:
                    hooks = install_renewal_hooks(directory, args.tls_domain, settings['P2WLAN_UID'],
                                                  settings['P2WLAN_GID'], settings['RELAY_PUBLISH_HOST'],
                                                  settings['RELAY_PORT'],
                                                  nginx_site=nginx_site_path(directory) if nginx_enabled else None)
                    bind_renewal_hooks(directory, args.tls_domain, hooks)
                elif not existing:
                    bind_renewal_hooks(directory, args.tls_domain, hooks)
            if edge_enabled and not args.no_start:
                resolve_web_ports(None, plan, project)
            if nginx_enabled:
                check_host_nginx_ports(None, plan, project, existing=existing, directory=directory)
            mutated = ()
            if ports_changed:
                advertised_host, _ = endpoint_parts(plan['endpoint'], plan['dev'])
                mutated = rewrite_existing_ports(config, settings, advertised_host=advertised_host,
                                                 old_control=saved_control, old_relay=saved_relay,
                                                 new_control=plan['control_port'], new_relay=plan['relay_port'])
            if not existing:
                (candidate / 'compose.env').unlink()
                candidate.rename(config)
            if not args.no_start:
                print('▶ 启动服务并等待健康检查')
            removed_services = (('edge',) if existing and saved_edge_mode == 'builtin'
                                and plan['edge_mode'] in ('nginx', 'external') else ())
            activate_compose(directory, stage, settings, settings_snapshot, args.no_start, args.wait_timeout,
                             restored_files=mutated, force_recreate=ports_changed,
                             removed_services=removed_services)
            if ports_changed and (edge_enabled or nginx_enabled) and args.tls_mode == 'auto':
                try:
                    hooks = install_renewal_hooks(directory, args.tls_domain, settings['P2WLAN_UID'],
                                                  settings['P2WLAN_GID'], settings['RELAY_PUBLISH_HOST'],
                                                  settings['RELAY_PORT'],
                                                  nginx_site=nginx_site_path(directory) if nginx_enabled else None)
                    bind_renewal_hooks(directory, args.tls_domain, hooks)
                except InstallError:
                    fail('the deployment is active but the certificate renewal hooks could not be updated; rerun this installer')
            if nginx_enabled:
                acme = ([args.tls_domain, panel] if args.tls_mode == 'auto' and args.tls_domain
                        and args.tls_domain != panel else ())
                write_nginx_site(directory, panel, plan['control_port'],
                                 config / 'tls.crt', config / 'tls.key', acme_domains=acme)
                if not args.no_start and plan['tls_mode'] in ('auto', 'selfsigned'):
                    covered = cert_covers_host(config / 'tls.crt', panel)
                    if covered is True or (covered is None and (not existing or not plan['panel_domain'] or plan['panel_domain'] == plan['tls_domain'])):
                        check_panel(panel, config, plan['tls_mode'], 443)
                    else:
                        print(color(sys.stdout, '!', '33') + ' 现有证书可能不包含面板域名 ' + panel
                              + '；已保留该证书，请用 Cloudflare Full 模式或在 nginx 上换用覆盖该域名的证书。')
            elif existing and saved_edge_mode == 'nginx':
                remove_nginx_site(directory)
            if not args.no_start:
                print(color(sys.stdout, '✔', '32') + ' 本机健康检查通过')
            else:
                print(color(sys.stdout, '✔', '32') + ' 部署文件已准备；本次未启动或重建容器')
            print('\n' + color(sys.stdout, '──────── 部署结果 ────────', '36'))
            print(f'部署目录：{directory}')
            print(f'私有配置：{config}')
            print(f'管理：cd {directory} && docker compose ps')
            print(f'日志：cd {directory} && docker compose logs --tail 100 control relay')
            print(f'重启：cd {directory} && docker compose restart')
            if args.dev_localhost:
                print('Local test only: the generated certificate expires in 24 hours and is not publicly trusted.')
            if account:
                print('管理员账号：' + account[0])
            print('管理令牌保存在 ' + str(config / 'control.env') + ' 的 CONTROL_ADMIN_TOKEN 字段。')
            if not plan['dev'] and plan['tls_mode'] == 'selfsigned' and (config / 'relay-ca.crt').is_file():
                print(color(sys.stdout, '!', '33') + f' 自签名 CA 证书：{config / "relay-ca.crt"}（客户端需导入并信任该 CA）。')
            if not plan['dev']:
                print(color(sys.stdout, '!', '33') + ' 域名如使用 Cloudflare 等 CDN 代理，代理只转发 Web 80/443；'
                      'Relay 的 TCP/UDP 端口必须使用 DNS only 主机名。')
            print('\n' + color(sys.stdout, '──────── 访问地址 ────────', '36'))
            print('配置已就绪，本次未启动服务。计划访问地址' if args.no_start else '健康检查通过，访问地址')
            print(addresses())
    if terminal:
        terminal.close()

try:
    with contextlib.ExitStack() as resources:
        install(resources)
except (InstallError, OSError, ValueError, KeyError, sqlite3.Error) as error:
    print('', file=sys.stderr)
    print(color(sys.stderr, '✗ 安装未完成', '1;31'), file=sys.stderr)
    print('  ' + str(error), file=sys.stderr)
    print('  修复后重新运行同一条命令；现有配置和数据不会被自动删除。', file=sys.stderr)
    sys.exit(1)
PY
