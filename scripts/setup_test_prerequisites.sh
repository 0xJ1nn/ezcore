#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

# Provisions the two native inputs the Dart suite needs but a fresh clone does
# not carry: the pinned libretro header and the host runtime library. Both are
# build outputs, never repository content.
#
# Usage:
#   scripts/setup_test_prerequisites.sh             # fetch, build, verify
#   scripts/setup_test_prerequisites.sh --fetch-header  # header only
#   scripts/setup_test_prerequisites.sh --check      # verify only, no network
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

die() { printf '%s\n' "$1" >&2; exit 1; }

host_platform() {
  case "$(uname -s)" in
    Linux) echo linux ;;
    Darwin) echo macos ;;
    MINGW* | MSYS* | CYGWIN*) echo windows ;;
    *) die "unsupported host: $(uname -s)" ;;
  esac
}

# The pin and the checkout live in scripts/fetch_headers.py, so this header is
# the same commit as every build path's.
fetch_header() {
  python3 "$ROOT/scripts/fetch_headers.py"
}

build_runtime() {
  local platform ext staged
  platform="$(host_platform)"
  case "$platform" in
    linux) ext=so ;;
    macos) ext=dylib ;;
    windows) ext=dll ;;
  esac
  echo "Building the $platform host runtime"
  bash "$ROOT/scripts/build_runtime.sh" "$platform"

  # The test path policy treats any runtime/build-<platform> directory as a
  # built bridge and runs the staged-core tests against it. Stage only the
  # library at the host path those tests read, and drop the build tree.
  staged="runtime/build-host/libezcore_runtime.$ext"
  mkdir -p "$ROOT/runtime/build-host"
  cp "$ROOT/runtime/build-$platform/libezcore_runtime.$ext" "$ROOT/$staged"
  rm -rf "$ROOT/runtime/build-$platform"
  echo "OK: host runtime staged at $staged"
}

check() {
  python3 "$ROOT/scripts/fetch_headers.py" --check ||
    die "missing or unpinned libretro.h; run scripts/setup_test_prerequisites.sh"

  local platform ext lib
  platform="$(host_platform)"
  case "$platform" in
    linux) ext=so ;;
    macos) ext=dylib ;;
    windows) ext=dll ;;
  esac
  lib="runtime/build-host/libezcore_runtime.$ext"
  [ -f "$ROOT/$lib" ] || die "missing built runtime at $lib; run scripts/setup_test_prerequisites.sh"
  echo "OK: test prerequisites are provisioned (libretro.h, $lib)"
}

case "${1:-}" in
  --fetch-header) fetch_header ;;
  --check) check ;;
  "") fetch_header && build_runtime && check ;;
  *) die "unknown argument: $1" ;;
esac
