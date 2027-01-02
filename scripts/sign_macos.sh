#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

# Signs an assembled macOS ezCORE.app bundle inside-out with hardened runtime,
# re-pins the bundled core catalog to the signed dylibs, verifies every
# signature, and optionally submits to Apple notarisation and staples.
#
# Usage:
#   scripts/sign_macos.sh <path/to/ezCORE.app> [--zip <out.zip>]
#                         [--app-entitlements FILE]
#                         [--core-host-entitlements FILE]
#
# Environment:
#   EZCORE_CODESIGN_IDENTITY  Signing identity (default "-" for ad-hoc).
#                             Real Developer ID identities enable
#                             --options runtime and --timestamp.
#   EZCORE_NOTARY_PROFILE     Keychain profile for xcrun notarytool submit.
#   EZCORE_NOTARY_APPLE_ID    Apple ID for notarytool (requires TEAM_ID and
#   EZCORE_NOTARY_TEAM_ID     PASSWORD; password is never echoed).
#   EZCORE_NOTARY_PASSWORD
#
# Library validation stays enabled on the app bundle, so every bundled and
# downloaded core dylib must be signed with the same Team ID as the app.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP=""
OUT_ZIP=""
APP_ENTITLEMENTS="$ROOT/macos/Runner/Release.entitlements"
CORE_HOST_ENTITLEMENTS="$ROOT/macos/Runner/CoreHost.entitlements"

usage() {
  echo "usage: sign_macos.sh <ezCORE.app> [--zip out.zip] [--app-entitlements FILE] [--core-host-entitlements FILE]" >&2
  exit 2
}

fail() { echo "sign_macos: ERROR: $*" >&2; exit 1; }
gate() { echo "-- $*"; "$@"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --zip) OUT_ZIP="${2:?--zip needs a path}"; shift 2 ;;
    --app-entitlements) APP_ENTITLEMENTS="${2:?--app-entitlements needs a path}"; shift 2 ;;
    --core-host-entitlements) CORE_HOST_ENTITLEMENTS="${2:?--core-host-entitlements needs a path}"; shift 2 ;;
    -h|--help) usage ;;
    -*) fail "unknown option: $1" ;;
    *) [ -z "$APP" ] || fail "unexpected argument: $1"; APP="$1"; shift ;;
  esac
done

[ -n "$APP" ] || usage
[ -d "$APP" ] || fail "missing app bundle: $APP"
[ -f "$APP_ENTITLEMENTS" ] || fail "missing app entitlements: $APP_ENTITLEMENTS"
[ -f "$CORE_HOST_ENTITLEMENTS" ] || fail "missing core host entitlements: $CORE_HOST_ENTITLEMENTS"

if [ -n "$OUT_ZIP" ]; then
  case "$OUT_ZIP" in
    /*) ;;
    *) OUT_ZIP="$PWD/$OUT_ZIP" ;;
  esac
fi

IDENTITY="${EZCORE_CODESIGN_IDENTITY:--}"
NOTARY_READY=0
if [ -n "${EZCORE_NOTARY_PROFILE:-}" ] || \
   { [ -n "${EZCORE_NOTARY_APPLE_ID:-}" ] && [ -n "${EZCORE_NOTARY_TEAM_ID:-}" ] && [ -n "${EZCORE_NOTARY_PASSWORD:-}" ]; }; then
  NOTARY_READY=1
  [ "$IDENTITY" != "-" ] || fail "notarisation requires a Developer ID in EZCORE_CODESIGN_IDENTITY, not ad-hoc '-'"
fi

macos_sign() { # $1 = path, rest = extra codesign args
  local path="$1"; shift
  local args=(--force)
  [ "$IDENTITY" = "-" ] || args+=(--options runtime --timestamp)
  gate codesign "${args[@]}" -s "$IDENTITY" "$@" "$path"
}

macos_verify() { # $1 = path
  gate codesign --verify --strict "$1"
}

macos_repin_catalog() { # $1 = catalog.json, $2 = cores dir, $3 = platform key, $4 = extension
  gate python3 - "$1" "$2" "$3" "$4" <<'PY'
import hashlib, json, pathlib, sys

catalog_path, cores_dir, key, ext = sys.argv[1:5]
catalog = json.load(open(catalog_path, encoding="utf-8"))
repinned = 0
for core_id, entry in catalog.items():
    lib = pathlib.Path(cores_dir, core_id, f"{core_id}_libretro.{ext}")
    if not lib.is_file():
        continue
    digest = hashlib.sha256(lib.read_bytes()).hexdigest()
    artifacts = entry.setdefault("artifacts", {})
    if artifacts.get(key) != digest:
        artifacts[key] = digest
        repinned += 1
open(catalog_path, "w", encoding="utf-8").write(
    json.dumps(catalog, indent=2, sort_keys=True) + "\n")
print(f"  catalog re-pinned for {repinned} signed core(s) [{key}]")
PY
}

FRAMEWORKS="$APP/Contents/Frameworks"
CORES_DEST="$APP/Contents/Resources/ezcore/cores"
APP_CATALOG="$FRAMEWORKS/App.framework/Resources/flutter_assets/cores/catalog.json"

[ -f "$FRAMEWORKS/libezcore_runtime.dylib" ] || fail "missing runtime: $FRAMEWORKS/libezcore_runtime.dylib"
[ -f "$FRAMEWORKS/ezcore_core_host" ] || fail "missing core host: $FRAMEWORKS/ezcore_core_host"

# Inside-out: cores, helper, runtime, App.framework (after re-pinning its
# bundled catalog), other frameworks, then the app bundle last. No --deep.
if [ -d "$CORES_DEST" ]; then
  shopt -s nullglob
  for d in "$CORES_DEST"/*/; do
    for lib in "$d"*_libretro.dylib; do
      macos_sign "$lib"
    done
  done
  shopt -u nullglob
fi

macos_sign "$FRAMEWORKS/ezcore_core_host" \
  --entitlements "$CORE_HOST_ENTITLEMENTS"
macos_sign "$FRAMEWORKS/libezcore_runtime.dylib"

if [ -f "$APP_CATALOG" ]; then
  macos_repin_catalog "$APP_CATALOG" "$CORES_DEST" macos-arm64 dylib
  macos_sign "$FRAMEWORKS/App.framework"
else
  fail "no bundled core catalog at $APP_CATALOG; cannot re-pin the signed cores"
fi

for framework in "$FRAMEWORKS"/*.framework; do
  [ "$framework" = "$FRAMEWORKS/App.framework" ] || macos_sign "$framework"
done

macos_sign "$APP" --entitlements "$APP_ENTITLEMENTS"

macos_verify "$APP"
if [ -d "$CORES_DEST" ]; then
  shopt -s nullglob
  for d in "$CORES_DEST"/*/; do
    for lib in "$d"*_libretro.dylib; do
      macos_verify "$lib"
    done
  done
  shopt -u nullglob
fi
macos_verify "$FRAMEWORKS/ezcore_core_host"
macos_verify "$FRAMEWORKS/libezcore_runtime.dylib"
for framework in "$FRAMEWORKS"/*.framework; do
  macos_verify "$framework"
done

if [ "$NOTARY_READY" = 1 ]; then
  SUBMIT_ZIP="$OUT_ZIP"
  TMP_DIR=""
  if [ -z "$SUBMIT_ZIP" ]; then
    TMP_DIR="$(mktemp -d)"
    trap 'rm -rf "$TMP_DIR"' EXIT
    SUBMIT_ZIP="$TMP_DIR/$(basename "$APP" .app).zip"
  fi
  (cd "$(dirname "$APP")" && ditto -c -k --sequesterRsrc --keepParent "$(basename "$APP")" "$SUBMIT_ZIP")
  if [ -n "${EZCORE_NOTARY_PROFILE:-}" ]; then
    gate xcrun notarytool submit "$SUBMIT_ZIP" --wait --keychain-profile "$EZCORE_NOTARY_PROFILE"
  else
    echo "-- xcrun notarytool submit $SUBMIT_ZIP --wait (Apple ID; password not shown)"
    xcrun notarytool submit "$SUBMIT_ZIP" --wait \
      --apple-id "$EZCORE_NOTARY_APPLE_ID" --team-id "$EZCORE_NOTARY_TEAM_ID" \
      --password "$EZCORE_NOTARY_PASSWORD" ||
      fail "notarisation failed"
  fi
  gate xcrun stapler staple "$APP"
fi

if [ -n "$OUT_ZIP" ]; then
  (cd "$(dirname "$APP")" && ditto -c -k --sequesterRsrc --keepParent "$(basename "$APP")" "$OUT_ZIP")
fi
