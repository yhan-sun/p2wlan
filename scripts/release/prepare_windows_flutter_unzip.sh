#!/usr/bin/env bash
# Git for Windows can omit unzip (actions/runner-images#15504). The pinned
# Flutter action uses only unzip -q -o ARCHIVE -d DIRECTORY. Keep the native
# unzip when present; otherwise use Windows' built-in BSD tar ZIP reader.
set -euo pipefail

system_tar() {
  local root
  root="$(cygpath -u "${SystemRoot:-${SYSTEMROOT:?missing Windows system root}}")"
  local executable="$root/System32/tar.exe"
  [[ -x "$executable" ]] || { echo 'Windows built-in tar.exe is unavailable' >&2; return 1; }
  printf '%s\n' "$executable"
}

if [[ ${1:-} == --install ]]; then
  [[ $# == 1 && ${RUNNER_OS:-} == Windows ]] || exit 2
  if command -v unzip >/dev/null 2>&1; then
    echo 'Native unzip available; no compatibility shim needed.'
    exit 0
  fi
  system_tar >/dev/null
  shim_dir="$(mktemp -d "$(cygpath -u "${RUNNER_TEMP:?}")/p2wlan-flutter-unzip.XXXXXX")"
  cp "$0" "$shim_dir/unzip"
  chmod +x "$shim_dir/unzip"
  # Verify actual ZIP extraction and replacement on this Windows runner,
  # including spaces, before exposing the fallback to the Flutter action.
  probe="$(mktemp -d "$shim_dir/probe.XXXXXX")"
  mkdir -p "$probe/in dir" "$probe/out dir"
  printf 'flutter zip probe\n' > "$probe/in dir/probe.txt"
  printf 'old content\n' > "$probe/out dir/probe.txt"
  MSYS2_ARG_CONV_EXCL='*' "$(system_tar)" -a -cf "$(cygpath -w "$probe/fixture file.zip")" -C "$(cygpath -w "$probe/in dir")" probe.txt
  "$shim_dir/unzip" -q -o "$probe/fixture file.zip" -d "$probe/out dir"
  cmp "$probe/in dir/probe.txt" "$probe/out dir/probe.txt"
  rm -r "$probe"
  printf '%s\n' "$(cygpath -w "$shim_dir")" >> "${GITHUB_PATH:?}"
  echo 'Windows tar-backed Flutter ZIP compatibility shim verified.'
  exit 0
fi

# Deliberately accept only the pinned action's exact extraction contract.
# Unknown future invocation shapes fail closed rather than misinterpreting flags.
if [[ $# != 5 || $1 != -q || $2 != -o || $4 != -d ]]; then
  echo 'Unsupported unzip arguments; expected -q -o ARCHIVE -d DIRECTORY' >&2
  exit 2
fi
[[ -f "$3" && -d "$5" ]] || { echo 'ZIP archive or extraction directory is missing' >&2; exit 2; }
export MSYS2_ARG_CONV_EXCL='*'
exec "$(system_tar)" -xf "$(cygpath -w "$3")" -C "$(cygpath -w "$5")"
