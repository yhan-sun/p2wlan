#!/usr/bin/env bash
set -euo pipefail
umask 077

REPO=${P2WLAN_REPO:-yhan-sun/p2wlan}
VERSION=${P2WLAN_SERVER_VERSION:-}
ROLE=all
INSTALL_ROOT=${P2WLAN_SERVER_ROOT:-/opt/p2wlan-server}
CONFIG_DIR=${P2WLAN_SERVER_CONFIG:-/etc/p2wlan}
DATA_DIR=${P2WLAN_SERVER_DATA:-/var/lib/p2wlan}
INTERACTIVE=0
[ "$#" -ne 0 ] || INTERACTIVE=1
DRY_RUN=0
START=0
START_SET=0
ARCHIVE=
ENDPOINT=
TLS_CERT=
TLS_KEY=
TLS_MODE=
TLS_DOMAIN=
TLS_EMAIL=
AUTO_SITE=
AUTO_HOOK=
AUTO_NGINX_STARTED=0
AUTO_COMMITTED=0
DEV_LOCALHOST=0
INSTALL_DEPS=0
CONTROL_PORT=18080
METRICS_PORT=18082
ROOT_SET=0
CONFIG_SET=0
DATA_SET=0
CONTROL_PORT_SET=0
METRICS_PORT_SET=0
ADMIN_USER=

die() { echo "install-server: $*" >&2; exit 1; }
# Self-contained release download policy: keep this block identical in the
# bootstrap, standalone installer, manager and both SSH deploy entry points.
# Each caller verifies the complete archive against its existing checksum policy.
archive_deadline() {
  local timeout=${P2WLAN_DOWNLOAD_TIMEOUT:-0}
  if [ "$timeout" = 0 ]; then printf '0\n'; return; fi
  if ! [[ "$timeout" =~ ^[1-9][0-9]{2,4}$ ]] || [ "$timeout" -lt 300 ] || [ "$timeout" -gt 21600 ]; then
    echo 'P2WLAN_DOWNLOAD_TIMEOUT must be 0 (no total deadline) or 300–21600 seconds' >&2
    return 2
  fi
  printf '%s\n' "$((SECONDS+timeout))"
}

download_release_archive() {
  local url=$1 target=$2 limit=$3 deadline=$4
  local attempt rc remaining size resume restarted=0 http1=0 file_limit
  local -a options
  # A different origin always starts at byte zero, in the caller's private dir.
  rm -f -- "$target" || return
  for ((attempt=1; attempt<=4; attempt++)); do
    options=(-q -fSL --progress-bar --connect-timeout 15 --speed-limit 1 --speed-time 90 --max-filesize "$limit")
    # Canonical HTTPS and HTTPS mirrors may never downgrade. Only the manager
    # can explicitly select a legacy custom (non-HTTPS) base URL.
    [[ "$url" != https://* ]] || options+=(--proto '=https' --proto-redir '=https')
    [ "$http1" = 0 ] || options+=(--http1.1)
    if [ "$deadline" -gt 0 ]; then
      remaining=$((deadline-SECONDS))
      [ "$remaining" -gt 0 ] || { echo 'release archive download deadline reached' >&2; return 28; }
      options+=(--max-time "$remaining")
    fi
    resume=0
    if [ -s "$target" ]; then
      resume=1
      options+=(-C -)
    fi
    # Older curl versions enforce --max-filesize only with known response
    # lengths. A per-process file limit also bounds chunked and resumed writes.
    if (
      file_limit=$(ulimit -S -f)
      if [ "$file_limit" = unlimited ] || [ "$file_limit" -gt "$((limit/1024))" ]; then
        ulimit -S -f "$((limit/1024))" || exit 23
      fi
      curl "${options[@]}" -o "$target" "$url"
    ); then
      [ -s "$target" ] || { echo 'empty release archive' >&2; return 18; }
      size=$(wc -c < "$target") || return 23
      [ "$size" -le "$limit" ] || { echo 'release archive exceeds size limit' >&2; return 63; }
      return 0
    else
      rc=$?
    fi
    if [ "$deadline" -gt 0 ] && [ "$SECONDS" -ge "$deadline" ]; then
      echo 'release archive download deadline reached' >&2; return 28
    fi
    case "$rc" in
      33|36)
        # The server rejected Range, not an HTTP 4xx verdict. Start over at
        # most once at this same URL; never append a full 200 response.
        [ "$resume" = 1 ] && [ "$restarted" = 0 ] || return "$rc"
        restarted=1
        rm -f -- "$target" || return
        ;;
      16|18|28|52|55|56|92|5|6|7)
        # Transport-only retry. The next attempt resumes from bytes already
        # written; fall back to HTTP/1.1 after the first transport failure.
        http1=1
        ;;
      *) return "$rc" ;; # TLS, HTTP status, cancellation, local/disk, size
    esac
    [ "$attempt" -lt 4 ] || return "$rc"
    printf '\nRelease archive interrupted (curl %s); retry %s/3 at the same source.\n' "$rc" "$attempt" >&2
    if [ "$deadline" = 0 ] || [ "$((deadline-SECONDS))" -gt 1 ]; then sleep 1 || return; fi
  done
}
# End self-contained release download policy.

usage() {
  cat <<'HELP'
P2WLAN self-hosted server installer (Linux + systemd)

Usage:
  sudo bash scripts/install-server.sh
  sudo bash install-server.sh --archive p2wlan-server-linux-amd64.tar.gz --interactive
  sudo bash install-server.sh --version server-vX.Y.Z --non-interactive [options]

No arguments opens the guided installer on /dev/tty. It preserves existing
configuration and data. New public deployments can use an existing TLS certificate
and external HTTPS/WSS proxy, or request a certificate with managed host nginx.

Options:
  --interactive               guide installation using the terminal
  --non-interactive           never prompt (suitable for automation)
  --version server-vX.Y.Z     fixed server release tag (never latest)
  --archive FILE              local release archive and adjacent FILE.sha256
  --repo OWNER/REPO           release repository
  --role control|relay|all    systemd services to install (default: all)
  --relay-endpoint URL        tls://host:port for new paired configuration
  --tls-mode auto|files       public automatic ACME or existing files (default: files)
  --tls-domain DOMAIN         auto certificate domain; must equal Relay host
  --tls-email EMAIL           optional ACME account email
  --tls-cert FILE             existing certificate chain covering Relay host
  --tls-key FILE              matching private key (never printed)
  --dev-localhost             isolated loopback test certificate, not public TLS
  --control-port PORT         internal loopback Control port (default: 18080)
  --metrics-port PORT         loopback readiness port (default: 18082)
  --start / --no-start        enable/start and check, or only install
                              (guided default: start; automation default: no-start)
  --install-deps              install missing prerequisites with apt-get/dnf
  --download-timeout SECONDS  optional total archive deadline (0 = no deadline)
  --root DIR --config-dir DIR --data-dir DIR
                              absolute, separate persistent installation paths
  --dry-run                   verify archive/metadata/checksums without installing
  -h, --help                  show this help

For a new public paired deployment, supply --relay-endpoint, --tls-cert and
--tls-key, or --tls-mode auto --start (requires public DNS and TCP 80/443),
or use the wizard. Without these, automation only initializes files
for manual configuration; --start then requires existing complete configuration.
HELP
}
value() { [ "$#" -ge 2 ] && [ -n "$2" ] && [[ "$2" != --* ]] || die "$1 requires a value"; }
prompt() {
  local variable=$1 label=$2 default=${3:-} reply
  printf '%s%s: ' "$label" "${default:+ [$default]}" >&3
  IFS= read -r reply <&3 || die "terminal input ended; installation cancelled"
  reply=${reply%$'\r'}
  case "$reply" in q|Q|quit|QUIT|exit|EXIT|cancel|Cancel|CANCEL|取消) die 'installation cancelled' ;; esac
  printf -v "$variable" '%s' "${reply:-$default}"
}
valid_path() {
  case "$1" in /*) ;; *) die "installation paths must be absolute" ;; esac
  case "$1" in /|*//*|*[!A-Za-z0-9_./-]*|*/../*|*/./*|*/..|*/.) die "unsafe installation path: $1" ;; esac
}
read_admin_secret() {
  python3 - "$1" <<'PY_PASSWORD'
import getpass, signal, sys, warnings

def cancel(*_):
    raise KeyboardInterrupt

for event in (signal.SIGHUP, signal.SIGTERM):
    signal.signal(event, cancel)
warnings.simplefilter('error', getpass.GetPassWarning)
try:
    with open('/dev/tty', 'w', encoding='utf-8') as terminal:
        password = getpass.getpass(sys.argv[1] + ': ', stream=terminal)
except (EOFError, OSError, KeyboardInterrupt, getpass.GetPassWarning):
    sys.exit(1)
sys.stdout.buffer.write(password.encode('utf-8'))
PY_PASSWORD
}
ask_admin_account() {
  local LC_ALL=C confirmation
  while true; do
    prompt ADMIN_USER '管理员账号' admin
    [[ "$ADMIN_USER" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] && break
    printf '账号须以字母或数字开头，可含点、下划线和短横线，最多 64 个字符。\n' >&3
  done
  while true; do
    installer_admin_password=$(read_admin_secret '管理员密码（12–72 个 UTF-8 字节，输入隐藏）') || die 'installation cancelled'
    case "$installer_admin_password" in q|Q|quit|exit|取消) die 'installation cancelled' ;; esac
    if (( ${#installer_admin_password} >= 12 && ${#installer_admin_password} <= 72 )); then
      confirmation=$(read_admin_secret '确认管理员密码') || die 'installation cancelled'
      case "$confirmation" in q|Q|quit|exit|取消) die 'installation cancelled' ;; esac
      [ "$installer_admin_password" != "$confirmation" ] || return 0
    fi
    printf '密码长度不符或两次输入不一致，请重新输入。\n' >&3
  done
}
valid_version() {
  case "$1" in server-v?*) ;; *) die "version must look like server-vX.Y.Z (latest is not supported)" ;; esac
  case "$1" in *[!A-Za-z0-9._-]*) die "invalid version characters" ;; esac
}
validate_paths() {
  local path pair left right
  for path in "$INSTALL_ROOT" "$CONFIG_DIR" "$DATA_DIR"; do valid_path "$path"; done
  INSTALL_ROOT=${INSTALL_ROOT%/}; CONFIG_DIR=${CONFIG_DIR%/}; DATA_DIR=${DATA_DIR%/}
  for pair in "$INSTALL_ROOT:$CONFIG_DIR" "$INSTALL_ROOT:$DATA_DIR" "$CONFIG_DIR:$DATA_DIR"; do
    left=${pair%%:*}; right=${pair#*:}
    [[ "$left/" != "$right/"* && "$right/" != "$left/"* ]] || die 'root, config and data paths must be separate'
  done
}
wizard_paths() {
  local _paths_edit=${1:-0}
  printf '\n[1/7] 原生安装目录\n' >&3
  while true; do
    if [ "$_paths_edit" -eq 1 ] || [ "$ROOT_SET" -eq 0 ]; then prompt INSTALL_ROOT '程序目录' "$INSTALL_ROOT"; fi
    if [ "$_paths_edit" -eq 1 ] || [ "$CONFIG_SET" -eq 0 ]; then prompt CONFIG_DIR '配置目录' "$CONFIG_DIR"; fi
    if [ "$_paths_edit" -eq 1 ] || [ "$DATA_SET" -eq 0 ]; then prompt DATA_DIR '数据目录' "$DATA_DIR"; fi
    if (validate_paths) 2>/dev/null; then validate_paths; break; fi
    printf '目录无效：请输入三个安全、绝对且互不包含的路径。请重试，或输入 q 取消。\n' >&3
    _paths_edit=1
  done
  printf '程序：%s\n配置：%s\n数据：%s\n' "$INSTALL_ROOT" "$CONFIG_DIR" "$DATA_DIR" >&3
}
ask_choice() {
  local _choice_target=$1 _choice_label=$2 _choice_default=$3 _choice_allowed=$4
  while true; do
    prompt "$_choice_target" "$_choice_label" "$_choice_default"
    [[ " $_choice_allowed " == *" ${!_choice_target} "* ]] && return 0
    printf '请选择 %s；输入 q 取消。\n' "$_choice_allowed" >&3
  done
}
check_input() {
  python3 - "$@" <<'PY_INPUT'
import ipaddress, json, os, pathlib, re, sys, urllib.parse
def port(value):
    if not re.fullmatch(r'[0-9]+', value) or not 1 <= int(value) <= 65535:
        raise ValueError()
    return int(value)
def host(value, dev):
    value = value.strip('[]')
    try:
        address = ipaddress.ip_address(value)
    except ValueError:
        if not re.fullmatch(r'(?=.{1,253}$)[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?', value):
            raise ValueError()
        if any(not part or len(part) > 63 or part.startswith('-') or part.endswith('-') for part in value.split('.')):
            raise ValueError()
        if dev and value.lower() != 'localhost':
            raise ValueError()
        return value.lower()
    if address.is_unspecified or (dev and not address.is_loopback):
        raise ValueError()
    return address.compressed
def endpoint(value, dev=False):
    parsed = urllib.parse.urlsplit(value)
    if (parsed.scheme != 'tls' or parsed.username is not None or parsed.password is not None
            or parsed.path or parsed.query or parsed.fragment or '?' in value or '#' in value
            or any(character in value for character in '\r\n\t\x00') or not parsed.hostname or parsed.port is None):
        raise ValueError()
    return host(parsed.hostname, dev), port(str(parsed.port))
def authority(name, number):
    return ('[' + name + ']' if ':' in name else name) + ':' + str(number)
try:
    action, value, *extra = sys.argv[1:]
    if action == 'port':
        number = port(value)
        if number in [port(other) for other in extra]:
            raise ValueError()
        print(number)
    elif action == 'host':
        print(host(value, extra[0] == '1'))
    elif action == 'domain':
        if not re.fullmatch(r'(?=.{1,253}$)(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}', value):
            raise ValueError()
        print(value.lower())
    elif action == 'email':
        if value and not re.fullmatch(r'[^@\s]+@[^@\s]+\.[A-Za-z]{2,}', value):
            raise ValueError()
        print(value)
    elif action == 'file':
        if any(character in value for character in '\r\n\x00'):
            raise ValueError()
        path = pathlib.Path(value).expanduser()
        if not path.is_file() or not os.access(path, os.R_OK):
            raise ValueError()
        print(path.resolve())
    elif action == 'endpoint':
        print(*endpoint(value, extra[0] == '1'))
    elif action == 'public-info':
        control = pathlib.Path(value) / 'control.env'
        fields = {}
        if control.is_file():
            for line in control.read_text().splitlines():
                key, separator, item = line.partition('=')
                if separator and key in ('CONTROL_BIND', 'PORT', 'RELAY_CATALOG_JSON'):
                    fields[key] = item
        if fields:
            bind = fields.get('CONTROL_BIND', '127.0.0.1:' + fields.get('PORT', '18080'))
            name, _, number = bind.rpartition(':')
            name = name.strip('[]')
            if name in ('', '0.0.0.0'): name = '127.0.0.1'
            if name == '::': name = '::1'
            base = 'http://' + authority(host(name, False), port(number))
            print('服务端地址（本机 Control）：' + base)
            print('管理后台地址（本机）：' + base + '/admin/')
        relay = extra[0]
        if fields.get('RELAY_CATALOG_JSON'):
            catalog = json.loads(fields['RELAY_CATALOG_JSON'])
            if isinstance(catalog, list) and catalog and isinstance(catalog[0], dict):
                relay = catalog[0].get('endpoint', '')
        if relay:
            name, number = endpoint(relay)
            print('Relay 地址：tls://' + authority(name, number))
    else:
        raise ValueError()
except (ValueError, OSError, RuntimeError, IndexError, OverflowError, TypeError):
    sys.exit(1)
PY_INPUT
}
ask_input() {
  local _input_target=$1 _input_label=$2 _input_default=$3 _input_action=$4
  shift 4
  while true; do
    prompt "$_input_target" "$_input_label" "$_input_default"
    if check_input "$_input_action" "${!_input_target}" "$@" >/dev/null 2>&1; then
      if [ "$_input_action" = file ] || [ "$_input_action" = host ] || [ "$_input_action" = port ]; then
        printf -v "$_input_target" '%s' "$(check_input "$_input_action" "${!_input_target}" "$@")"
      fi
      return 0
    fi
    printf '输入无效：请检查地址、端口范围/重复或可读取的 PEM 路径；输入 q 取消。\n' >&3
  done
}

# ACME state and executables are kept outside the service-writable configuration.
# The native manager owns the Relay configuration; the nginx site only proxies
# the loopback Control endpoint and serves the Certbot HTTP-01 challenge.
native_tls_secure_dir() {
  valid_path "$1"
  python3 - "$1" <<'PY_DIR'
import os, pathlib, stat, sys
path = pathlib.Path(sys.argv[1])
path.mkdir(mode=0o755, parents=True, exist_ok=True)
info = path.lstat()
if (not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid()
        or info.st_mode & 0o022 or path.resolve() != path):
    sys.exit('unsafe native ACME directory: ' + str(path))
for parent in path.parents:
    parent_info = parent.lstat()
    sticky_root = parent_info.st_uid == 0 and parent_info.st_mode & stat.S_ISVTX
    if (not stat.S_ISDIR(parent_info.st_mode) or parent_info.st_uid not in (0, os.geteuid())
            or (parent_info.st_mode & 0o022 and not sticky_root)):
        sys.exit('unsafe parent of native ACME directory: ' + str(parent))
PY_DIR
}
native_tls_nginx_apply() {
  nginx -t || die 'nginx configuration check failed'
  if systemctl is-active --quiet nginx.service; then
    systemctl reload nginx.service || die 'nginx reload failed'
  else
    systemctl start nginx.service || die 'nginx could not start; check TCP 80/443 occupancy'
    AUTO_NGINX_STARTED=1
  fi
}
native_tls_render() {
  local phase=$1
  cat <<EOF
# Managed by P2WLAN native installer; ACME HTTP-01.
server {
    listen 80;
    listen [::]:80;
    server_name $TLS_DOMAIN;
    location ^~ /.well-known/acme-challenge/ {
        root $AUTO_WEBROOT;
        default_type text/plain;
        try_files \$uri =404;
    }
EOF
  if [ "$phase" = http ]; then
    printf '    location / { return 404; }\n}\n'
    return
  fi
  cat <<EOF
    location / { return 301 https://$TLS_DOMAIN\$request_uri; }
}
map \$http_upgrade \$p2wlan_native_${AUTO_ID}_upgrade {
    default upgrade;
    '' close;
}
server {
    listen 443 ssl;
    listen [::]:443 ssl;
    server_name $TLS_DOMAIN;
    ssl_certificate $TLS_CERT;
    ssl_certificate_key $TLS_KEY;
    ssl_protocols TLSv1.2 TLSv1.3;
    location / {
        proxy_pass http://127.0.0.1:$CONTROL_PORT;
        proxy_http_version 1.1;
        proxy_set_header Host \$http_host;
        proxy_set_header X-Forwarded-Proto https;
        proxy_set_header X-Forwarded-Port 443;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$p2wlan_native_${AUTO_ID}_upgrade;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
    }
}
EOF
}
native_tls_preflight_ports() {
  local port listeners
  for port in 80 443; do
    listeners=$(ss -H -ltnp "sport = :$port") || die "cannot inspect TCP $port"
    [ -n "$listeners" ] || continue
    # A running host nginx can share its own listeners. Any other/unknown
    # listener is a real conflict; never stop another service automatically.
    if systemctl is-active --quiet nginx.service &&
        python3 - "$listeners" <<'PY_SS'
import re, sys
rows = [line for line in sys.argv[1].splitlines() if line.strip()]
owners = [re.findall(r'\("([^"]+)",pid=\d+', line) for line in rows]
sys.exit(0 if owners and all(names and all(name == 'nginx' for name in names) for names in owners) else 1)
PY_SS
    then
      continue
    fi
    printf 'TCP %s 已被其他服务占用：%s\n' "$port" "$listeners" >&2
    die 'native automatic TLS needs 80/443 available to nginx; preserve other services, use existing TLS files/external HTTPS proxy or resolve the conflict'
  done
}
native_tls_prepare() {
  [ "$START" -eq 1 ] || die 'native automatic TLS requires --start; use existing files for --no-start'
  [ "$DEV_LOCALHOST" -eq 0 ] && [ -z "$TLS_CERT$TLS_KEY" ] || die 'automatic TLS cannot use test mode or supplied files'
  [ "$existing" -eq 0 ] || die 'automatic TLS is supported for new native deployments only; existing configuration is preserved'
  local expected candidate dependency answer probe value timer
  expected=$(check_input domain "$RELAY_HOST") || die 'automatic TLS requires a public Relay domain, not an IP'
  TLS_DOMAIN=$(check_input domain "${TLS_DOMAIN:-$expected}") || die 'invalid certificate domain'
  [ "$TLS_DOMAIN" = "$expected" ] || die 'certificate domain must equal Relay host'
  check_input email "$TLS_EMAIL" >/dev/null || die 'invalid ACME account email'
  for value in "$RELAY_PORT" "$CONTROL_PORT" "$METRICS_PORT"; do
    [ "$value" != 80 ] && [ "$value" != 443 ] || die 'automatic TLS reserves TCP 80 and 443 for nginx'
  done
  # Never adopt a conflicting install, even when the application config is empty.
  if [ -e "$CONFIG_DIR" ]; then
    [ -d "$CONFIG_DIR" ] && [ ! -L "$CONFIG_DIR" ] && [ -z "$(ls -A "$CONFIG_DIR")" ] || die 'automatic TLS requires a new or empty configuration directory'
  fi
  command -v timeout >/dev/null 2>&1 || die 'automatic TLS requires GNU timeout (coreutils)'
  if command -v ss >/dev/null 2>&1; then native_tls_preflight_ports; fi
  local -a needed=()
  for dependency in certbot nginx runuser curl ss; do
    command -v "$dependency" >/dev/null 2>&1 || needed+=("$dependency")
  done
  if [ "${#needed[@]}" -gt 0 ]; then
    if [ "$INTERACTIVE" -eq 1 ] && [ "$INSTALL_DEPS" -eq 0 ]; then
      prompt answer "自动 TLS 缺少 ${needed[*]}，允许安装 nginx/certbot？y/n" y
      case "$answer" in y|Y|yes) INSTALL_DEPS=1 ;; *) die 'automatic TLS prerequisites are not installed' ;; esac
    fi
    [ "$INSTALL_DEPS" -eq 1 ] || die "missing automatic TLS prerequisites: ${needed[*]} (use --install-deps)"
    if command -v apt-get >/dev/null 2>&1; then
      timeout 600 apt-get update
      DEBIAN_FRONTEND=noninteractive timeout 600 apt-get install -y nginx certbot coreutils util-linux curl iproute2
    elif command -v dnf >/dev/null 2>&1; then
      timeout 600 dnf install -y nginx certbot coreutils util-linux curl iproute
    else
      die 'install nginx, certbot, timeout, runuser and curl using your package manager'
    fi
    for dependency in "${needed[@]}"; do command -v "$dependency" >/dev/null 2>&1 || die "still missing $dependency"; done
  fi
  native_tls_preflight_ports
  AUTO_TIMER=
  for timer in certbot.timer certbot-renew.timer; do
    if systemctl cat "$timer" >/dev/null 2>&1; then AUTO_TIMER=$timer; break; fi
  done
  [ -n "$AUTO_TIMER" ] || die 'no Certbot systemd renewal timer; install the distribution Certbot timer first'
  AUTO_ID=$(printf '%s\n%s\n' "$CONFIG_DIR" "$TLS_DOMAIN" | sha256sum | cut -c1-16)
  AUTO_ACME_DIR=${P2WLAN_NATIVE_ACME_DIR:-/etc/letsencrypt}
  AUTO_WEBROOT_BASE=${P2WLAN_NATIVE_ACME_WEBROOT:-/var/lib/p2wlan-acme}
  AUTO_WEBROOT="$AUTO_WEBROOT_BASE/$AUTO_ID"
  AUTO_SITE_DIR=${P2WLAN_NATIVE_NGINX_SITE_DIR:-/etc/nginx/conf.d}
  AUTO_LINEAGE="$AUTO_ACME_DIR/live/p2wlan-native-$AUTO_ID"
  for value in "$AUTO_ACME_DIR" "$AUTO_SITE_DIR"; do
    native_tls_secure_dir "$value" || die 'unsafe ACME directory'
  done
  for value in "$AUTO_WEBROOT_BASE" "$AUTO_WEBROOT" "$AUTO_WEBROOT/.well-known" "$AUTO_WEBROOT/.well-known/acme-challenge"; do
    native_tls_secure_dir "$value" || die 'unsafe ACME challenge directory'
    chmod 0755 "$value"
  done
  candidate="$AUTO_SITE_DIR/p2wlan-native-$AUTO_ID.conf"
  [ ! -e "$candidate" ] && [ ! -L "$candidate" ] || die "managed nginx site already exists: $candidate; inspect it before retrying"
  # Reject exact-name collisions before ever touching nginx configuration.
  nginx -T >"$tmp_dir/nginx-before" 2>&1 || die 'existing nginx configuration is invalid'
  python3 - "$tmp_dir/nginx-before" "$TLS_DOMAIN" <<'PY_NGINX'
import pathlib, re, sys
text = pathlib.Path(sys.argv[1]).read_text(errors='replace')
text = re.sub(r'(?m)#.*$', '', text)
domain = sys.argv[2]
for names in re.findall(r'\bserver_name\s+([^;]+);', text):
    for raw in names.split():
        name = raw.strip('"\x27').lower()
        # An exact P2WLAN site must not silently steal a matching wildcard
        # or regular-expression virtual host managed by another application.
        if (name == domain or (name.startswith('*.') and domain.endswith(name[1:]))
                or (name.startswith('.') and (domain == name[1:] or domain.endswith(name)))
                or (name.endswith('.*') and domain.startswith(name[:-1])) or name.startswith('~')):
            sys.exit('nginx already serves or may match this domain; use existing certificate files instead')
PY_NGINX
  # Root-owned directory, unique filename, no overwrite.
  native_tls_render http >"$tmp_dir/acme-http.conf"
  (set -o noclobber; cat "$tmp_dir/acme-http.conf" >"$candidate") || die 'nginx site appeared during setup'
  AUTO_SITE=$candidate
  chmod 0644 "$AUTO_SITE"
  native_tls_nginx_apply
  # Prove the selected site is actually loaded before contacting the CA.
  probe=$(openssl rand -hex 16)
  printf '%s' "$probe" >"$AUTO_WEBROOT/.well-known/acme-challenge/$probe"
  chmod 0644 "$AUTO_WEBROOT/.well-known/acme-challenge/$probe"
  local received= attempt
  for ((attempt=1; attempt<=5; attempt++)); do
    received=$(curl -q --noproxy '*' -fsS --connect-timeout 3 --max-time 5 --resolve "$TLS_DOMAIN:80:127.0.0.1" "http://$TLS_DOMAIN/.well-known/acme-challenge/$probe") || received=
    [ "$received" != "$probe" ] || break
    [ "$attempt" -eq 5 ] || sleep 1
  done
  rm -f "$AUTO_WEBROOT/.well-known/acme-challenge/$probe"
  [ "$received" = "$probe" ] || die 'nginx ACME challenge is not reachable locally; check conf.d include and port 80'
  local -a contact=(--register-unsafely-without-email)
  [ -z "$TLS_EMAIL" ] || contact=(-m "$TLS_EMAIL" --no-eff-email)
  echo "[TLS] Requesting certificate for $TLS_DOMAIN (DNS and inbound TCP 80 must be reachable)"
  timeout 900 certbot certonly --config-dir "$AUTO_ACME_DIR" --webroot -w "$AUTO_WEBROOT" \
    --non-interactive --agree-tos --keep-until-expiring --cert-name "p2wlan-native-$AUTO_ID" \
    -d "$TLS_DOMAIN" "${contact[@]}" || die 'certificate request failed; check public DNS, port 80 and ACME rate limits'
  TLS_CERT="$AUTO_LINEAGE/fullchain.pem"
  TLS_KEY="$AUTO_LINEAGE/privkey.pem"
  [ -f "$TLS_CERT" ] && [ -f "$TLS_KEY" ] || die 'Certbot did not produce the expected certificate/key'
}
native_tls_activate() {
  native_tls_render https >"$tmp_dir/acme-https.conf"
  # Atomically switch from the challenge-only site to HTTPS.
  local next
  next=$(mktemp "$AUTO_SITE_DIR/.p2wlan-native-XXXXXX")
  install -m 0644 "$tmp_dir/acme-https.conf" "$next"
  mv -f -- "$next" "$AUTO_SITE"
  native_tls_nginx_apply
}
native_tls_finish() {
  # Validate the local HTTPS chain and Control health without disabling TLS verification.
  local attempt healthy=0 hooks next
  for ((attempt=1; attempt<=10; attempt++)); do
    if curl -q --noproxy '*' -fsS --connect-timeout 3 --max-time 5 --resolve "$TLS_DOMAIN:443:127.0.0.1" "https://$TLS_DOMAIN/health" >/dev/null; then
      healthy=1; break
    fi
    [ "$attempt" -eq 10 ] || sleep 1
  done
  [ "$healthy" -eq 1 ] || die 'managed HTTPS health check failed; check nginx and the issued certificate'
  hooks="$AUTO_ACME_DIR/renewal-hooks/deploy"
  native_tls_secure_dir "$hooks" || die 'unsafe Certbot deploy-hook directory'
  next=$(mktemp "$hooks/.p2wlan-native-XXXXXX")
  # A deploy hook runs as root for each renewal, but it writes Relay TLS files
  # as the service account. Root never follows app-owned paths to write files.
  {
    printf '#!/bin/bash\nset -euo pipefail\numask 077\n'
    printf 'lineage=%q\nconfig=%q\ndomain=%q\nrelay_port=%q\n' "$AUTO_LINEAGE" "$CONFIG_DIR" "$TLS_DOMAIN" "$RELAY_PORT"
    cat <<'HOOK'
[ "${RENEWED_LINEAGE:-}" = "$lineage" ] || exit 0
# The first certificate was validated by the released configuration generator;
# on renewal, validate trust, name, validity and key matching before publishing.
openssl verify -verify_hostname "$domain" -untrusted "$lineage/fullchain.pem" "$lineage/fullchain.pem" >/dev/null
openssl x509 -in "$lineage/fullchain.pem" -noout -checkend 86400 >/dev/null
stage=$(mktemp -d /tmp/p2wlan-native-renew.XXXXXXXX)
trap 'rm -rf -- "$stage"' EXIT
openssl x509 -in "$lineage/fullchain.pem" -pubkey -noout >"$stage/cert.pub"
openssl pkey -in "$lineage/privkey.pem" -pubout >"$stage/key.pub"
cmp -s "$stage/cert.pub" "$stage/key.pub" || { echo 'renewed certificate and key do not match' >&2; exit 1; }
chmod 0711 "$stage"
install -m 0600 -o p2wlan -g p2wlan "$lineage/fullchain.pem" "$stage/tls.crt"
install -m 0600 -o p2wlan -g p2wlan "$lineage/privkey.pem" "$stage/tls.key"
runuser -u p2wlan -- python3 - "$stage" "$config" <<'PY_RENEW'
import os, pathlib, stat, sys, tempfile
source, directory = map(pathlib.Path, sys.argv[1:])
# Refuse a directory replacement or manually configured certificate path.
if directory.resolve() != directory or directory.stat().st_uid != os.geteuid():
    sys.exit('unsafe Relay configuration directory; refusing certificate renewal')
values = dict(line.split('=', 1) for line in (directory / 'relay.env').read_text().splitlines()
              if line.startswith(('RELAY_TLS_CERT=', 'RELAY_TLS_KEY=')))
if values != {'RELAY_TLS_CERT': str(directory / 'tls.crt'), 'RELAY_TLS_KEY': str(directory / 'tls.key')}:
    sys.exit('Relay certificate paths have changed; refusing automatic replacement')
names = ('tls.crt', 'tls.key')
old, pending = {}, {}
def write(data):
    fd, path = tempfile.mkstemp(prefix='.tls-renew-', dir=directory)
    with os.fdopen(fd, 'wb') as out:
        out.write(data); out.flush(); os.fsync(out.fileno())
    return pathlib.Path(path)
try:
    for name in names:
        target = directory / name
        info = target.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o077:
            sys.exit('unsafe existing TLS file: ' + name)
        old[name] = target.read_bytes()
        pending[name] = write((source / name).read_bytes())
    replaced = []
    try:
        for name in names:
            pending[name].replace(directory / name)
            replaced.append(name)
    except OSError:
        for name in replaced:
            write(old[name]).replace(directory / name)
        raise
finally:
    for path in pending.values():
        path.unlink(missing_ok=True)
PY_RENEW
# Verify the exact certificate actually being served. Do not start intentionally
# stopped services or accept a different active certificate as successful renewal.
expected=$(openssl x509 -in "$lineage/fullchain.pem" -noout -fingerprint -sha256)
verify_served() {
    local address=$1 attempt served
    for ((attempt=1; attempt<=5; attempt++)); do
        served=$(timeout 8 openssl s_client -connect "$address" -servername "$domain" </dev/null 2>/dev/null |
            openssl x509 -noout -fingerprint -sha256) || served=
        [ "$served" != "$expected" ] || return 0
        [ "$attempt" -eq 5 ] || sleep 1
    done
    echo "Renewed certificate is not served on $address" >&2
    return 1
}
failed=0
if systemctl is-active --quiet p2wlan-relay.service; then
    timeout 90 systemctl try-restart p2wlan-relay.service && verify_served "127.0.0.1:$relay_port" || failed=1
fi
if systemctl is-active --quiet nginx.service; then
    nginx -t && timeout 90 systemctl reload nginx.service && verify_served "127.0.0.1:443" || failed=1
fi
exit "$failed"
HOOK
  } >"$next"
  chmod 0700 "$next"
  local target="$hooks/p2wlan-native-$AUTO_ID"
  if [ -e "$target" ] || [ -L "$target" ]; then
    rm -f "$next"
    die 'a managed renewal hook already exists; inspect before retrying'
  fi
  mv -- "$next" "$target"
  AUTO_HOOK=$target
  systemctl enable nginx.service || die 'could not enable nginx at boot'
  systemctl enable --now "$AUTO_TIMER" || die 'could not enable Certbot renewal timer'
  AUTO_COMMITTED=1
  printf '公网 HTTPS/WSS： https://%s/\n管理后台： https://%s/admin/\n自动续期：%s（仅更新本部署证书）\n' "$TLS_DOMAIN" "$TLS_DOMAIN" "$AUTO_TIMER"
}
wizard_new_configuration() {
  local _wizard_edit=${1:-0} _parts= _mode_default=1
  printf '\n[2/7] 部署模式\n  1) 公网部署（自动申请或使用已有可信证书）\n  2) 本机测试（24 小时证书，仅 loopback）\n' >&3
  [ "$DEV_LOCALHOST" -eq 0 ] || _mode_default=2
  if [ "$_wizard_edit" -eq 1 ] || { [ "$DEV_LOCALHOST" -eq 0 ] && [ -z "$ENDPOINT$TLS_CERT$TLS_KEY" ]; }; then
    ask_choice mode_answer '部署模式' "$_mode_default" '1 2'
    case "$mode_answer" in 1) DEV_LOCALHOST=0 ;; 2) DEV_LOCALHOST=1 ;; esac
  elif [ "$_wizard_edit" -eq 0 ] && [ "$DEV_LOCALHOST" -eq 0 ] && { [ -z "$ENDPOINT" ] || [ -z "$TLS_CERT" ] || [ -z "$TLS_KEY" ]; }; then
    ask_choice mode_answer '部署模式' 1 '1 2'
    case "$mode_answer" in 1) DEV_LOCALHOST=0 ;; 2) DEV_LOCALHOST=1 ;; esac
  fi
  printf '\n[3/7] Relay 公告地址\n' >&3
  if [ -n "$ENDPOINT" ]; then _parts=$(check_input endpoint "$ENDPOINT" "$DEV_LOCALHOST" 2>/dev/null) || _parts=; fi
  if [ -n "$_parts" ]; then read -r RELAY_HOST RELAY_PORT <<<"$_parts"; else RELAY_HOST=; RELAY_PORT=18081; fi
  if [ "$_wizard_edit" -eq 1 ] || [ -z "$_parts" ]; then
    if [ -z "$RELAY_HOST" ] && [ "$DEV_LOCALHOST" -eq 1 ]; then RELAY_HOST=localhost; fi
    ask_input RELAY_HOST 'Relay主机（主机名或IP）' "$RELAY_HOST" host "$DEV_LOCALHOST"
    ask_input RELAY_PORT 'Relay端口' "$RELAY_PORT" port
    case "$RELAY_HOST" in *:*) ENDPOINT="tls://[$RELAY_HOST]:$RELAY_PORT" ;; *) ENDPOINT="tls://$RELAY_HOST:$RELAY_PORT" ;; esac
    read -r RELAY_HOST RELAY_PORT <<<"$(check_input endpoint "$ENDPOINT" "$DEV_LOCALHOST")"
    case "$RELAY_HOST" in *:*) ENDPOINT="tls://[$RELAY_HOST]:$RELAY_PORT" ;; *) ENDPOINT="tls://$RELAY_HOST:$RELAY_PORT" ;; esac
  fi
  printf 'Relay 地址：%s\n\n[4/7] TLS 证书\n' "$ENDPOINT" >&3
  if [ "$DEV_LOCALHOST" -eq 1 ]; then
    TLS_CERT=; TLS_KEY=; TLS_MODE=; TLS_DOMAIN=; TLS_EMAIL=
    printf '仅生成本机测试证书；不签发公网证书，不自动配置 HTTPS。\n' >&3
  else
    local tls_default=2
    if check_input domain "$RELAY_HOST" >/dev/null 2>&1 && [ -z "$TLS_CERT$TLS_KEY" ]; then tls_default=1; fi
    [ "$TLS_MODE" != auto ] || tls_default=1
    if [ "$_wizard_edit" -eq 1 ] || { [ -z "$TLS_MODE" ] && [ -z "$TLS_CERT$TLS_KEY" ]; }; then
      while true; do
        printf '  1) 自动申请 Let\x27s Encrypt（宿主机 nginx、域名与 TCP 80/443）\n  2) 使用已有证书（自行配置 HTTPS/WSS 反向代理）\n' >&3
        ask_choice tls_answer '证书来源' "$tls_default" '1 2'
        if [ "$tls_answer" = 1 ]; then
          if ! check_input domain "$RELAY_HOST" >/dev/null 2>&1; then
            printf '自动申请要求 Relay 公网域名，不能使用 IP。请选择已有证书，或重新填写 Relay。\n' >&3
            continue
          fi
          TLS_MODE=auto; TLS_CERT=; TLS_KEY=
        else
          TLS_MODE=files; TLS_DOMAIN=; TLS_EMAIL=
        fi
        break
      done
    fi
    TLS_MODE=${TLS_MODE:-files}
    if [ "$TLS_MODE" = auto ]; then
      local selected_domain
      selected_domain=$(check_input domain "$RELAY_HOST") || die 'automatic TLS requires a public Relay domain'
      if [ -n "$TLS_DOMAIN" ] && [ "$_wizard_edit" -eq 0 ]; then
        [ "$(check_input domain "$TLS_DOMAIN")" = "$selected_domain" ] || die 'certificate domain must equal Relay host'
      fi
      TLS_DOMAIN=$selected_domain
      ask_input TLS_EMAIL 'ACME 邮箱（选填，直接回车跳过）' "$TLS_EMAIL" email
    else
      if [ "$_wizard_edit" -eq 1 ] || ! check_input file "$TLS_CERT" >/dev/null 2>&1; then ask_input TLS_CERT '证书链路径' "$TLS_CERT" file; fi
      if [ "$_wizard_edit" -eq 1 ] || ! check_input file "$TLS_KEY" >/dev/null 2>&1; then ask_input TLS_KEY '私钥路径' "$TLS_KEY" file; fi
      TLS_CERT=$(check_input file "$TLS_CERT"); TLS_KEY=$(check_input file "$TLS_KEY")
    fi
  fi
  printf '\n[5/7] 监听端口\n' >&3
  if [ "$_wizard_edit" -eq 1 ] || [ "$CONTROL_PORT_SET" -eq 0 ] || ! check_input port "$CONTROL_PORT" "$RELAY_PORT" >/dev/null 2>&1; then
    ask_input CONTROL_PORT 'Control端口' "$CONTROL_PORT" port "$RELAY_PORT"
  fi
  if [ "$_wizard_edit" -eq 1 ] || [ "$METRICS_PORT_SET" -eq 0 ] || ! check_input port "$METRICS_PORT" "$RELAY_PORT" "$CONTROL_PORT" >/dev/null 2>&1; then
    ask_input METRICS_PORT 'metrics端口' "$METRICS_PORT" port "$RELAY_PORT" "$CONTROL_PORT"
  fi
  CONTROL_PORT=$(check_input port "$CONTROL_PORT" "$RELAY_PORT")
  METRICS_PORT=$(check_input port "$METRICS_PORT" "$RELAY_PORT" "$CONTROL_PORT")
  if [ "$TLS_MODE" = auto ]; then
    while [ "$RELAY_PORT" = 80 ] || [ "$RELAY_PORT" = 443 ]; do
      ask_input RELAY_PORT 'Relay端口（80/443 保留给 HTTPS）' 18081 port 80 443 "$CONTROL_PORT" "$METRICS_PORT"
      ENDPOINT="tls://$RELAY_HOST:$RELAY_PORT"
    done
    while [ "$CONTROL_PORT" = 80 ] || [ "$CONTROL_PORT" = 443 ]; do
      ask_input CONTROL_PORT 'Control端口（80/443 保留给 HTTPS）' 18080 port 80 443 "$RELAY_PORT" "$METRICS_PORT"
    done
    while [ "$METRICS_PORT" = 80 ] || [ "$METRICS_PORT" = 443 ]; do
      ask_input METRICS_PORT 'metrics端口（80/443 保留给 HTTPS）' 18082 port 80 443 "$CONTROL_PORT" "$RELAY_PORT"
    done
  fi
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --interactive) INTERACTIVE=1; shift ;;
    --non-interactive) INTERACTIVE=0; shift ;;
    --role) value "$@"; ROLE=$2; shift 2 ;;
    --version) value "$@"; VERSION=$2; shift 2 ;;
    --download-timeout) value "$@"; P2WLAN_DOWNLOAD_TIMEOUT=$2; shift 2 ;;
    --archive) value "$@"; ARCHIVE=$2; shift 2 ;;
    --repo) value "$@"; REPO=$2; shift 2 ;;
    --root) value "$@"; INSTALL_ROOT=$2; ROOT_SET=1; shift 2 ;;
    --config-dir) value "$@"; CONFIG_DIR=$2; CONFIG_SET=1; shift 2 ;;
    --data-dir) value "$@"; DATA_DIR=$2; DATA_SET=1; shift 2 ;;
    --relay-endpoint) value "$@"; ENDPOINT=$2; shift 2 ;;
    --tls-mode) value "$@"; TLS_MODE=$2; shift 2 ;;
    --tls-domain) value "$@"; TLS_DOMAIN=$2; shift 2 ;;
    --tls-email) value "$@"; TLS_EMAIL=$2; shift 2 ;;
    --tls-cert) value "$@"; TLS_CERT=$2; shift 2 ;;
    --tls-key) value "$@"; TLS_KEY=$2; shift 2 ;;
    --control-port) value "$@"; CONTROL_PORT=$2; CONTROL_PORT_SET=1; shift 2 ;;
    --metrics-port) value "$@"; METRICS_PORT=$2; METRICS_PORT_SET=1; shift 2 ;;
    --dev-localhost) DEV_LOCALHOST=1; shift ;;
    --install-deps) INSTALL_DEPS=1; shift ;;
    --start) START=1; START_SET=1; shift ;;
    --no-start) START=0; START_SET=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
done
archive_deadline >/dev/null || die 'invalid archive download timeout'
case "$TLS_MODE" in ''|auto|files) ;; *) die 'native --tls-mode must be auto or files' ;; esac
if [ "$TLS_MODE" = auto ]; then
  [ "$DEV_LOCALHOST" -eq 0 ] && [ -z "$TLS_CERT$TLS_KEY" ] || die 'automatic TLS cannot be combined with test mode or TLS files'
else
  [ -z "$TLS_DOMAIN$TLS_EMAIL" ] || die '--tls-domain and --tls-email require --tls-mode auto'
fi
case "$ROLE" in control|relay|all) ;; *) die "role must be control, relay, or all" ;; esac
[[ "$REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "repo must be OWNER/REPO"
if [ "$INTERACTIVE" -eq 0 ]; then validate_paths; fi
[ -z "$VERSION" ] || valid_version "$VERSION"
[ "$(uname -s)" = Linux ] || die "server installation requires Linux + systemd"
arch=$(uname -m)
case "$arch" in x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) die "unsupported architecture: $arch" ;; esac

if [ "$INTERACTIVE" -eq 1 ]; then
  { exec 3<>/dev/tty; } 2>/dev/null || die "interactive installation requires a terminal; use --non-interactive with --version or --archive"
  printf '\nP2WLAN 服务端安装向导 / Server setup\n' >&3
  printf '同机安装 Control + Relay；已有配置和数据会保留。\n' >&3
  if [ -z "$ARCHIVE" ] && [ -z "$VERSION" ]; then
    while true; do
      prompt VERSION '固定服务端版本（server-vX.Y.Z）' "$VERSION"
      if (valid_version "$VERSION") 2>/dev/null; then break; fi
      printf '请输入固定的 server-vX.Y.Z 版本，或输入 q 取消。\n' >&3
    done
  fi
  wizard_paths 0
fi
[ -n "$ARCHIVE" ] || [ -n "$VERSION" ] || die "--version or --archive is required; use --interactive for guided setup"
[ "$DRY_RUN" -eq 1 ] || [ "$(id -u)" -eq 0 ] || die "run with sudo"

missing=()
for dependency in python3 tar; do
  command -v "$dependency" >/dev/null 2>&1 || missing+=("$dependency")
done
if [ -z "$ARCHIVE" ] || [ "$START" -eq 1 ] || [ "$INTERACTIVE" -eq 1 ]; then
  command -v curl >/dev/null 2>&1 || missing+=(curl)
fi
if [ "$DRY_RUN" -eq 0 ]; then
  for dependency in openssl useradd systemctl sha256sum; do
    command -v "$dependency" >/dev/null 2>&1 || missing+=("$dependency")
  done
fi
if [ "${#missing[@]}" -gt 0 ]; then
  if [ "$INTERACTIVE" -eq 1 ] && [ "$INSTALL_DEPS" -eq 0 ] && [ "$DRY_RUN" -eq 0 ]; then
    prompt answer "缺少 ${missing[*]}，使用系统包管理器安装？y/n" y
    case "$answer" in y|Y|yes) INSTALL_DEPS=1 ;; *) die "missing prerequisites: ${missing[*]}" ;; esac
  fi
  [ "$INSTALL_DEPS" -eq 1 ] && [ "$DRY_RUN" -eq 0 ] || die "missing prerequisites: ${missing[*]} (use --install-deps)"
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y python3 curl ca-certificates tar openssl passwd coreutils
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y python3 curl ca-certificates tar openssl shadow-utils coreutils
  else
    die "install prerequisites using your package manager: ${missing[*]}"
  fi
  for dependency in "${missing[@]}"; do command -v "$dependency" >/dev/null 2>&1 || die "still missing $dependency"; done
fi
if [ "$DRY_RUN" -eq 0 ]; then
  [ -d "${P2WLAN_SYSTEMD_DIR:-/run/systemd/system}" ] || die "a running systemd host is required"
fi

tmp_dir=$(mktemp -d /tmp/p2wlan-server-install.XXXXXX)
cleanup() {
  local rc=$?
  if [ "$AUTO_COMMITTED" -eq 0 ] && [ -n "$AUTO_SITE" ]; then
    [ -z "$AUTO_HOOK" ] || rm -f -- "$AUTO_HOOK"
    rm -f -- "$AUTO_SITE"
    if [ "$AUTO_NGINX_STARTED" -eq 1 ]; then
      systemctl stop nginx.service || echo 'Could not stop nginx started by this installer' >&2
    elif systemctl is-active --quiet nginx.service; then
      nginx -t && systemctl reload nginx.service || echo 'Could not restore nginx configuration' >&2
    fi
  fi
  rm -rf "$tmp_dir"
  return "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
if [ -z "$ARCHIVE" ]; then
  ARCHIVE="$tmp_dir/p2wlan-server-linux-$arch.tar.gz"
  base="https://github.com/$REPO/releases/download/$VERSION"
  echo "[1/4] Downloading fixed release $VERSION ($arch)"
  curl -q -fSL --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 30 --max-filesize 1024 -o "$ARCHIVE.sha256" "$base/$(basename "$ARCHIVE").sha256"
  deadline=$(archive_deadline) || die 'invalid archive download timeout'
  download_release_archive "$base/$(basename "$ARCHIVE")" "$ARCHIVE" 268435456 "$deadline" || die "failed to download $VERSION archive"
else
  [ -f "$ARCHIVE" ] || die "archive not found: $ARCHIVE"
  [ -f "$ARCHIVE.sha256" ] || die "missing checksum: $ARCHIVE.sha256"
  # All later verification and installation use this private snapshot, even
  # when the original local download is replaced while the wizard is open.
  mkdir "$tmp_dir/input"
  cp -- "$ARCHIVE" "$tmp_dir/input/$(basename -- "$ARCHIVE")"
  cp -- "$ARCHIVE.sha256" "$tmp_dir/input/$(basename -- "$ARCHIVE").sha256"
  ARCHIVE="$tmp_dir/input/$(basename -- "$ARCHIVE")"
fi
[ -f "$ARCHIVE" ] || die "archive not found: $ARCHIVE"
[ -f "$ARCHIVE.sha256" ] || die "missing checksum: $ARCHIVE.sha256"
stage="$tmp_dir/bundle"
# Verify the actual archive, not a filename supplied by the checksum file. Only
# unique regular release members may be extracted; no tar links or path traversal.
python3 - "$ARCHIVE" "$stage" "$VERSION" "$arch" <<'PY_VERIFY'
import hashlib, pathlib, re, sys, tarfile
archive, output, expected, arch = sys.argv[1:]
try:
    checksum = pathlib.Path(archive + '.sha256').read_text().strip()
    match = re.fullmatch(r'([0-9a-fA-F]{64}) [ *](.+)', checksum)
    if not match or pathlib.Path(match[2]).name != pathlib.Path(archive).name:
        raise ValueError('invalid archive checksum file')
    def digest(path):
        with open(path, 'rb') as stream:
            h = hashlib.sha256()
            for chunk in iter(lambda: stream.read(1024 * 1024), b''):
                h.update(chunk)
            return h.hexdigest()
    if digest(archive) != match[1].lower():
        raise ValueError('archive checksum mismatch')
    binaries = {'p2wlan-control', 'p2wlan-relay', 'p2wlan-config', 'p2wlan-db'}
    executables = binaries | {'p2wlan-server', 'install-server.sh', 'deploy-server.sh'}
    required = executables | {'BUILD-METADATA.txt', 'SHA256SUMS'}
    with tarfile.open(archive, 'r:gz') as bundle:
        members = bundle.getmembers()
        if len(members) != len(required) or {m.name for m in members} != required:
            raise ValueError('archive must contain exactly the required release members')
        if any(not m.isfile() or m.size > 256 * 1024 * 1024 for m in members):
            raise ValueError('archive members must be bounded regular files')
        if any(m.name in executables and not m.mode & 0o111 for m in members):
            raise ValueError('archive contains non-executable release tools')
        metadata = {}
        for line in bundle.extractfile('BUILD-METADATA.txt').read().decode().splitlines():
            if '=' not in line:
                continue
            key, value = line.split('=', 1)
            if key in ('version', 'commit', 'arch') and key in metadata:
                raise ValueError('duplicate archive identity field: ' + key)
            metadata[key] = value
        version = metadata.get('version', '')
        if not re.fullmatch(r'server-(?:v|dev-)[A-Za-z0-9._-]+', version):
            raise ValueError('invalid archive release version')
        if expected and version != expected:
            raise ValueError('archive version does not match requested version')
        if not re.fullmatch(r'[0-9a-f]{40}', metadata.get('commit', '')):
            raise ValueError('archive requires a source commit')
        if metadata.get('arch') != arch:
            raise ValueError('archive architecture does not match host')
        sums = {}
        for line in bundle.extractfile('SHA256SUMS').read().decode().splitlines():
            entry = re.fullmatch(r'([0-9a-fA-F]{64}) [ *]([A-Za-z0-9.-]+)', line)
            if not entry or entry[2] in sums:
                raise ValueError('invalid binary checksum manifest')
            sums[entry[2]] = entry[1].lower()
        if set(sums) != binaries:
            raise ValueError('binary checksum manifest is incomplete')
        destination = pathlib.Path(output)
        destination.mkdir(mode=0o700)
        for member in members:
            data = bundle.extractfile(member).read()
            if member.name in sums and hashlib.sha256(data).hexdigest() != sums[member.name]:
                raise ValueError('binary checksum mismatch: ' + member.name)
            target = destination / member.name
            target.write_bytes(data)
            target.chmod(0o755 if member.name in executables else 0o600)
    print('[1/4] Verified release ' + version + ' commit=' + metadata['commit'] + ' arch=' + arch)
except (OSError, ValueError, tarfile.TarError, UnicodeError) as error:
    sys.exit('install-server: ' + str(error))
PY_VERIFY
if [ "$DRY_RUN" -eq 1 ]; then
  echo "would install root=$INSTALL_ROOT config=$CONFIG_DIR data=$DATA_DIR role=$ROLE start=$START"
  exit 0
fi

# Older server bundles cannot safely defer their first restart or render staged
# configuration paths. Reject those bundles before changing persistent files.
manager_help=$("$stage/p2wlan-server" --help 2>&1) || die "cannot inspect released manager"
[[ "$manager_help" == *--no-restart* ]] || die "release is too old for guided installation; select a bundle supporting update --no-restart"
metadata_version=$(awk -F= '$1 == "version" {print $2; exit}' "$stage/BUILD-METADATA.txt")
metadata_commit=$(awk -F= '$1 == "commit" {print $2; exit}' "$stage/BUILD-METADATA.txt")
for component in control relay; do
  identity=$("$stage/p2wlan-$component" --version) || die "cannot execute $component binary on this host"
  [ "$identity" = "p2wlan-$component $metadata_version ($metadata_commit)" ] || die "$component executable identity does not match archive metadata"
done

existing=0
configured=0
edit_configuration=0
while true; do
  existing=0
  [ ! -e "$INSTALL_ROOT/current" ] || existing=1
  configured=0
  if [ -e "$CONFIG_DIR/control.env" ] || [ -e "$CONFIG_DIR/relay.env" ]; then
    configured=1
    if [ "$ROLE" = all ] && { [ ! -f "$CONFIG_DIR/control.env" ] || [ ! -f "$CONFIG_DIR/relay.env" ]; }; then
      die 'partial existing configuration was preserved; both control.env and relay.env are required for --role all'
    fi
    if [ "$ROLE" != all ] && [ ! -f "$CONFIG_DIR/$ROLE.env" ]; then
      die "partial existing configuration was preserved; --role $ROLE requires $ROLE.env"
    fi
    if [ "$edit_configuration" -eq 0 ]; then
      [ -z "$ENDPOINT$TLS_CERT$TLS_KEY$TLS_MODE$TLS_DOMAIN$TLS_EMAIL" ] && [ "$DEV_LOCALHOST" -eq 0 ] || die "existing configuration is preserved; change certificates/configuration explicitly before reinstalling"
    else
      ENDPOINT=; TLS_CERT=; TLS_KEY=; TLS_MODE=; TLS_DOMAIN=; TLS_EMAIL=; DEV_LOCALHOST=0
    fi
  fi
  [ "$INTERACTIVE" -eq 1 ] || break
  if [ "$configured" -eq 1 ]; then
    printf '\n[2-5/7] 检测到已有配置：保留配置、证书、凭据、数据库与端口，只升级/重装选定版本。\n' >&3
  else
    [ "$ROLE" = all ] || die "guided first setup supports --role all; split hosts require preconfigured matching files"
    wizard_new_configuration "$edit_configuration"
  fi
  printf '\n[6/7] 启动方式\n  1) 安装并启动（等待本机健康检查）\n  2) 只安装，不启动或重启服务\n' >&3
  if [ "$START_SET" -eq 0 ] || [ "$edit_configuration" -eq 1 ]; then
    start_default=1
    if [ "$START" -eq 0 ] && { [ "$START_SET" -eq 1 ] || [ "$edit_configuration" -eq 1 ]; }; then start_default=2; fi
    ask_choice start_answer '启动方式' "$start_default" '1 2'
    case "$start_answer" in 1) START=1 ;; 2) START=0 ;; esac
  fi
  printf '\n[7/7] 部署摘要\n固定版本：%s\n来源提交：%s\n服务：%s\n程序目录：%s\n配置目录：%s\n数据目录：%s\n' \
    "$metadata_version" "$metadata_commit" "$ROLE" "$INSTALL_ROOT" "$CONFIG_DIR" "$DATA_DIR" >&3
  if [ "$configured" -eq 1 ]; then
    printf '模式、Relay、TLS、Control/metrics 端口：沿用现有受保护配置，不轮换秘密。\n' >&3
  else
    mode_label=公网部署
    [ "$DEV_LOCALHOST" -eq 0 ] || mode_label=本机测试
    printf '部署模式：%s\nRelay地址：%s\nRelay端口：%s\nControl端口：%s\nmetrics端口：%s\n' \
      "$mode_label" "$ENDPOINT" "$RELAY_PORT" "$CONTROL_PORT" "$METRICS_PORT" >&3
    if [ "$DEV_LOCALHOST" -eq 1 ]; then
      printf 'TLS：生成仅 loopback 的本机测试证书（24 小时）。\n' >&3
    elif [ "$TLS_MODE" = auto ]; then
      printf 'TLS：自动申请证书并配置宿主机 nginx HTTPS/WSS（%s，TCP 80/443）。\n' "$TLS_DOMAIN" >&3
      printf '将配置证书续期，不修改防火墙、不停止其他 Web 服务。\n' >&3
    else
      printf '证书链路径：%s\n私钥路径：%s\n' "$TLS_CERT" "$TLS_KEY" >&3
    fi
  fi
  printf '安装后启动：%s\n' "$START" >&3
  if [ "$TLS_MODE" = auto ] && [ "$START" -eq 0 ]; then
    printf '自动申请证书需要启动 nginx，请选择安装并启动，或重新填写配置选已有证书。\n' >&3
    ask_choice start_answer '启动方式（自动 TLS 必须启动）' 1 '1'
    START=1
  fi
  [ "$TLS_MODE" = auto ] || printf 'Control 公网仍需可信 HTTPS/WSS 反向代理。\n' >&3
  if [ "$configured" -eq 1 ]; then
    printf '  1) 确认部署  2) 重新选择启动方式  0/q) 取消\n' >&3
  else
    printf '  1) 确认部署  2) 重新填写配置  0/q) 取消\n' >&3
  fi
  ask_choice confirm_answer '确认部署' 1 '1 2 0'
  case "$confirm_answer" in
    0) die 'installation cancelled' ;;
    1) break ;;
    2)
      edit_configuration=1
      if [ "$configured" -eq 0 ]; then wizard_paths 1; fi
      ;;
  esac
done
if [ "$configured" -eq 0 ] && { [ -n "$ENDPOINT$TLS_CERT$TLS_KEY$TLS_MODE" ] || [ "$DEV_LOCALHOST" -eq 1 ]; }; then
  [ "$ROLE" = all ] || die "new paired configuration requires --role all"
  endpoint_parts=$(check_input endpoint "${ENDPOINT:-tls://localhost:18081}" "$DEV_LOCALHOST") || die 'invalid Relay endpoint'
  read -r RELAY_HOST RELAY_PORT <<<"$endpoint_parts"
  case "$RELAY_HOST" in *:*) ENDPOINT="tls://[$RELAY_HOST]:$RELAY_PORT" ;; *) ENDPOINT="tls://$RELAY_HOST:$RELAY_PORT" ;; esac
  CONTROL_PORT=$(check_input port "$CONTROL_PORT" "$RELAY_PORT") || die 'invalid or conflicting Control port'
  METRICS_PORT=$(check_input port "$METRICS_PORT" "$RELAY_PORT" "$CONTROL_PORT") || die 'invalid or conflicting metrics port'
  generator_help=$("$stage/p2wlan-config" --help 2>&1) || die "cannot inspect released configuration generator"
  [[ "$generator_help" == *-config-dir* && "$generator_help" == *-data-dir* ]] || die "release is too old for staged configuration; select a bundle supporting --config-dir and --data-dir"
  generator_args=(--mode native --output "$tmp_dir/config" --config-dir "$CONFIG_DIR" --data-dir "$DATA_DIR"
    --control-port "$CONTROL_PORT" --metrics-port "$METRICS_PORT")
  if [ "$DEV_LOCALHOST" -eq 1 ]; then
    [ -z "$TLS_CERT$TLS_KEY" ] || die "choose TLS files or --dev-localhost, not both"
    ENDPOINT=${ENDPOINT:-tls://localhost:18081}
    generator_args+=(--dev-localhost)
  else
    if [ "$TLS_MODE" = auto ]; then
      native_tls_prepare
    fi
    [ -n "$ENDPOINT" ] && [ -f "$TLS_CERT" ] && [ -f "$TLS_KEY" ] || die "new deployment needs --relay-endpoint, --tls-cert and --tls-key"
    generator_args+=(--tls-cert "$TLS_CERT" --tls-key "$TLS_KEY")
  fi
  generator_args+=(--relay-endpoint "$ENDPOINT")
  if [ "$INTERACTIVE" -eq 1 ]; then
    [[ "$generator_help" == *-admin-user* ]] || die '该版本不支持管理员账号设置。请选择支持账号登录的服务端版本。'
    installer_shell_flags=$-
    set +x
    unset installer_admin_password
    ask_admin_account
    "$stage/p2wlan-config" "${generator_args[@]}" --admin-user "$ADMIN_USER" <<<"$installer_admin_password"
    unset installer_admin_password
    case "$installer_shell_flags" in *x*) set -x ;; esac
  else
    "$stage/p2wlan-config" "${generator_args[@]}"
  fi
  configured=2
fi
[ "$START" -eq 0 ] || [ "$configured" -ne 0 ] || die "--start requires complete configuration; use --interactive or supply TLS configuration"


# Fresh generated configuration is installed before init creates the units.
# Never merge freshly generated secrets into an existing/partial deployment.
if [ "$configured" -eq 2 ]; then
  if [ ! -d "$(dirname "$CONFIG_DIR")" ]; then install -d -m 0755 "$(dirname "$CONFIG_DIR")"; fi
  if [ -d "$CONFIG_DIR" ]; then
    rmdir "$CONFIG_DIR" || die "configuration directory must be empty for first setup"
  fi
  mv "$tmp_dir/config" "$CONFIG_DIR"
fi
echo '[2/4] Installing release and systemd units'
manager_env=(P2WLAN_SERVER_ROOT="$INSTALL_ROOT" P2WLAN_SERVER_CONFIG="$CONFIG_DIR" P2WLAN_SERVER_DATA="$DATA_DIR")
install -d -m 0755 /usr/local/bin
if [ ! -L "$INSTALL_ROOT/current" ]; then
  env "${manager_env[@]}" "$stage/p2wlan-server" init --role "$ROLE"
elif [ -d "${P2WLAN_SYSTEMD_DIR:-/run/systemd/system}" ]; then
  for component in control relay; do
    if { [ "$ROLE" = all ] || [ "$ROLE" = "$component" ]; } && ! systemctl cat "p2wlan-$component.service" > /dev/null 2>&1; then
      env "${manager_env[@]}" "$stage/p2wlan-server" init --role "$component"
    fi
  done
fi
upgrade_active_scope=
if [ "$existing" -eq 1 ] && [ "$START" -eq 1 ] && command -v systemctl >/dev/null 2>&1; then
  for component in control relay; do
    case "$ROLE" in all|"$component") ;; *) continue ;; esac
    if systemctl cat "p2wlan-$component.service" >/dev/null 2>&1 && systemctl is-active --quiet "p2wlan-$component.service"; then
      if [ -z "$upgrade_active_scope" ]; then
        upgrade_active_scope=$component
      elif [ "$upgrade_active_scope" != "$component" ]; then
        upgrade_active_scope=all
      fi
    fi
  done
fi
update_args=(--archive "$ARCHIVE" --service "$ROLE")
if [ "$existing" -ne 1 ] || [ "$START" -eq 0 ]; then update_args+=(--no-restart); fi
env "${manager_env[@]}" "$stage/p2wlan-server" update "${update_args[@]}"
env "${manager_env[@]}" "$stage/p2wlan-server" verify --service "$ROLE"
if [ "$TLS_MODE" = auto ]; then
  native_tls_activate
fi
if [ "$START" -eq 1 ]; then
  if [ "$existing" -eq 1 ]; then
    if [ -z "$upgrade_active_scope" ]; then
      echo '[3/4] No previously active services to restart'
      echo 'P2WLAN server upgraded; previously stopped services remain stopped.'
      healthy=1
    else
      echo "[3/4] Checking previously active services ($upgrade_active_scope)"
      healthy=0
      for ((attempt=1; attempt<=12; attempt++)); do
        if env "${manager_env[@]}" "$stage/p2wlan-server" check --service "$upgrade_active_scope" >"$tmp_dir/health" 2>&1; then
          healthy=1; break
        fi
        [ "$attempt" -eq 12 ] || sleep 2
      done
    fi
  else
    echo '[3/4] Starting services'
    env "${manager_env[@]}" "$stage/p2wlan-server" start --service "$ROLE"
    echo '[4/4] Waiting for local health/readiness'
    healthy=0
    for ((attempt=1; attempt<=12; attempt++)); do
      if env "${manager_env[@]}" "$stage/p2wlan-server" check --service "$ROLE" >"$tmp_dir/health" 2>&1; then
        healthy=1; break
      fi
      [ "$attempt" -eq 12 ] || sleep 2
    done
  fi
  if [ "$healthy" -ne 1 ]; then
    cat "$tmp_dir/health" >&2
    echo '本次部署未通过健康检查。以下为计划地址。' >&2
    check_input public-info "$CONFIG_DIR" "$ENDPOINT" "$START" >&2 || true
    die "service readiness failed; inspect sudo p2wlan-server status --service $ROLE and journalctl -u p2wlan-control -u p2wlan-relay"
  fi
  if [ "$existing" -eq 1 ]; then
    if [ -n "$upgrade_active_scope" ]; then
      echo "P2WLAN server upgraded and previously active services passed local health checks (service=$upgrade_active_scope)."
    fi
  else
    echo "P2WLAN server installed and local health checks passed."
  fi
else
  echo "P2WLAN server installed; services were not started or restarted."
fi
if [ "$TLS_MODE" = auto ]; then
  native_tls_finish
fi
echo "Configuration: $CONFIG_DIR; data: $DATA_DIR"
echo "Status: sudo env P2WLAN_SERVER_ROOT=$INSTALL_ROOT P2WLAN_SERVER_CONFIG=$CONFIG_DIR P2WLAN_SERVER_DATA=$DATA_DIR p2wlan-server status --service $ROLE"
echo "Restart: sudo env P2WLAN_SERVER_ROOT=$INSTALL_ROOT P2WLAN_SERVER_CONFIG=$CONFIG_DIR P2WLAN_SERVER_DATA=$DATA_DIR p2wlan-server restart --service $ROLE"
echo 'Logs: sudo journalctl -u p2wlan-control.service -u p2wlan-relay.service -f'
echo 'Public Control access requires trusted HTTPS/WSS; Relay requires a client-trusted TLS certificate.'
if [ "$DEV_LOCALHOST" -eq 1 ]; then
  echo 'Local test only: the generated certificate expires in 24 hours and is not trusted by public clients.'
fi
if [ -n "$ADMIN_USER" ]; then printf '管理员账号：%s\n' "$ADMIN_USER"; fi
if [ -f "$CONFIG_DIR/control.env" ]; then printf '管理令牌保存在 %s/control.env 的 CONTROL_ADMIN_TOKEN 字段。\n' "$CONFIG_DIR"; fi
if [ "$START" -eq 1 ]; then echo '健康检查通过，访问地址'; else echo '本次未启动服务。计划访问地址'; fi
check_input public-info "$CONFIG_DIR" "$ENDPOINT" "$START" || echo "请检查 $CONFIG_DIR/control.env 中的访问地址。" >&2
