#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

# Assembles a shippable ezCORE release for one platform, or prints the release
# notes planned for the next one.
# Usage: scripts/release.sh <macos|windows|linux|android|ios> [--out dist/]
#        scripts/release.sh --notes
# Env:   EZCORE_VERSION (default: pubspec version),
#        EZCORE_CODESIGN_IDENTITY (macOS; default ad-hoc "-"),
#        EZCORE_NOTARY_PROFILE or EZCORE_NOTARY_APPLE_ID +
#          EZCORE_NOTARY_TEAM_ID + EZCORE_NOTARY_PASSWORD (macOS; opt in to
#          notarisation after signing; never printed),
#        EZCORE_KEYSTORE_* (Android; see android signing config),
#        EZCORE_IOS_SIGNING_IDENTITY (iOS; NOT wired to a signed archive
#          path in this script — see the iOS note below),
#        EZCORE_UNSIGNED_IOS=1 (iOS; opt in to a NON-shippable compile
#          check only; never produces a release artifact).
#
# Pipeline per platform:
#   1. data gates (manifests, artwork provenance/pins, catalog fresh)
#   2. native gates (runtime builds; staged cores match committed pins)
#   3. flutter build --release (or --no-codesign for the iOS compile check)
# 4. bundle runtime + tier cores next to the app (desktop), jniLibs
#      (Android). iOS has no bundle/sign/archive stage here.
# 5. sign + archive + banned-content scan (desktop/Android only)
#
# iOS note: cores ship as versioned .framework bundles embedded via the
# Xcode project (scripts/ios_frameworks.sh, run once per core set — NOT
# per release), and the runtime is built by scripts/build_runtime.sh ios
# and linked in Runner.xcodeproj. There is no signed archive/.ipa path in
# this script, so iOS cannot produce a shippable release here. A default
# `release.sh ios` fails fast instead of claiming success. Setting
# EZCORE_UNSIGNED_IOS=1 runs the old --no-codesign compile check, labels it
# INCOMPLETE and still exits non-zero: no archive, no .ipa, no signing.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# Print the Unreleased section as draft release notes. The release workflow
# reads the same section when it opens a draft, so this is the one place to
# check what a release will say before the tag is made.
if [ "${1:-}" = "--notes" ]; then
  python3 - "$ROOT/CHANGELOG.md" <<'PY'
import sys

lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
start = next((i for i, l in enumerate(lines)
              if l.strip() == "## [Unreleased]"), None)
if start is None:
    sys.exit("release: CHANGELOG.md has no ## [Unreleased] section")
end = next((i for i in range(start + 1, len(lines))
            if lines[i].startswith("## [")), len(lines))
print("\n".join(lines[start + 1:end]).strip())
PY
  exit 0
fi

PLATFORM="${1:-}"
OUT="${3:-$ROOT/dist}"
VERSION="${EZCORE_VERSION:-$(grep '^version:' "$ROOT/pubspec.yaml" | cut -d' ' -f2 | cut -d+ -f1)}"

[ -z "$PLATFORM" ] && { echo "usage: release.sh <macos|windows|linux|android|ios> [--out dist/]" >&2; exit 2; }
if [ "${2:-}" = "--out" ] && [ -n "${3:-}" ]; then OUT="$3"; fi
mkdir -p "$OUT"
# Normalize to an absolute path: bundle steps cd into build dirs before
# writing $OUT, so a relative --out would land in the wrong place.
OUT="$(cd "$OUT" && pwd)"

gate() { echo "-- $*"; "$@"; }
fail() { echo "release: ERROR: $*" >&2; exit 1; }

# Prints the ids whose manifest promises this OS a bundled artifact.
# release.sh ships exactly the delivery map — a core that is staged but
# marked absent for this OS (e.g. fbneo, held pending review) stays out
# of the bundle even though its artifact is present locally.
bundled_ids() { # $1 = os key
  python3 - "$1" "$ROOT" <<'PY'
import glob, json, os, sys
osname, root = sys.argv[1], sys.argv[2]
for f in sorted(glob.glob(os.path.join(root, "cores", "*", "manifest.json"))):
    m = json.load(open(f))
    if m.get("delivery", {}).get(osname) == "bundled":
        print(m["id"])
PY
}

stage_bundled() { # $1 = cores_out dir, $2 = os key, $3 = dest dir
  local out="$1" os="$2" dest="$3" id
  for id in $(bundled_ids "$os"); do
    [ -d "$out/$id" ] || fail "delivery promises $os bundle for $id but it is not staged"
    gate cp -R "$out/$id" "$dest/"
  done
  echo "  bundled for $os: $(bundled_ids "$os" | tr '\n' ' ')"
}

# ---- macOS signing -------------------------------------------------------
# Signing rewrites a binary's bytes, and the app refuses any core whose
# bytes differ from its pin (core_discovery.dart verifiedPath). So the
# bundle's catalog.json is re-pinned to the signed libraries before the
# app seal, and a core changed afterwards still fails the check.
MACOS_APP_ENTITLEMENTS="$ROOT/macos/Runner/Release.entitlements"
MACOS_CORE_HOST_ENTITLEMENTS="$ROOT/macos/Runner/CoreHost.entitlements"

# Nested code gets a plain signature; only the app and the helper carry
# entitlements. The hardened runtime (and --timestamp, which needs Apple's
# network service) is for a real identity: with an ad-hoc signature there is
# no team for library validation to match, so it would refuse the app's own
# cores, and an ad-hoc build cannot be notarised anyway.
macos_sign() { # $1 = path, rest = extra codesign args
  local path="$1"; shift
  local id="${EZCORE_CODESIGN_IDENTITY:--}"
  local args=(--force)
  [ "$id" = "-" ] || args+=(--options runtime --timestamp)
  gate codesign "${args[@]}" -s "$id" "$@" "$path"
}

macos_verify() { # $1 = path
  gate codesign --verify --strict "$1"
}

# Rewrites the bundle's own catalog so each bundled core's pin is the
# sha256 of the library as signed, not as built. Everything else in the
# catalog is kept byte for byte.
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

echo "== ezCORE $VERSION for $PLATFORM =="

# 1. data gates
gate python3 "$ROOT/scripts/fill_manifest_data.py" --check
gate python3 "$ROOT/scripts/build_catalog.py"
gate python3 "$ROOT/scripts/license_audit.py"
gate python3 "$ROOT/scripts/verify_core_art.py"
gate flutter test --no-pub test/hardware_art_test.dart
gate bash "$ROOT/scripts/banned_content_scan.sh"

# 2. native gates
case "$PLATFORM" in
  macos)   PA=macos-arm64;   RUNTIME_OUT="$ROOT/runtime/build-macos"; CORES_OUT="$ROOT/native/cores" ;;
  windows) PA=windows-x64;   RUNTIME_OUT="$ROOT/runtime/build-windows"; CORES_OUT="$ROOT/native/cores-windows-x64" ;;
  linux)   PA=linux-x64;     RUNTIME_OUT="$ROOT/runtime/build-linux"; CORES_OUT="$ROOT/native/cores-linux-x64" ;;
  android) PA=android-arm64; RUNTIME_OUT="$ROOT/runtime/build-android"; CORES_OUT="$ROOT/native/cores-android-arm64-v8a" ;;
  ios)     PA=ios-arm64;     RUNTIME_OUT="$ROOT/runtime/build-ios"; CORES_OUT="$ROOT/native/cores-ios-arm64" ;;
  *) fail "unknown platform $PLATFORM" ;;
esac
gate scripts/build_runtime.sh "$PLATFORM"
gate python3 "$ROOT/scripts/pin_artifacts.py" "$PA" --out "$CORES_OUT" --check
[ -d "$CORES_OUT" ] || fail "no staged cores at $CORES_OUT (run build_core.sh tiers first)"

# 3. flutter build
case "$PLATFORM" in
  macos) gate flutter build macos --release ;;
  windows) gate flutter build windows --release ;;
  linux) gate flutter build linux --release ;;
  android)
    # jniLibs BEFORE the Gradle build: flat <abi>/ dirs (dlopen by
    # absolute nativeLibraryDir path; names need no lib prefix).
    gate mkdir -p "$ROOT/android/app/src/main/jniLibs/arm64-v8a"
    gate cp "$RUNTIME_OUT/libezcore_runtime.so" \
      "$ROOT/android/app/src/main/jniLibs/arm64-v8a/"
    for d in "$CORES_OUT"/*/; do
      id="$(basename "$d")"
      case " $(bundled_ids android | tr '\n' ' ') " in
        *" $id "*) gate cp "$d"*_libretro.so \
          "$ROOT/android/app/src/main/jniLibs/arm64-v8a/" 2>/dev/null || true ;;
        *) echo "  skip $id (not promised for android)" ;;
      esac
    done
    [ -z "${EZCORE_KEYSTORE_FILE:-}" ] && echo "WARN: no keystore env; debug-signed APK (not for stores)"
    # arm64-only: the cores are arm64-v8a; a fat APK would claim 32-bit and
    # x86_64 device support it cannot deliver (no cores for those ABIs).
    # This APK is downloaded, not sold: it links to the sponsorship page.
    gate flutter build apk --release --target-platform android-arm64 --dart-define=EZCORE_BUILD=direct
    gate python3 "$ROOT/scripts/check_android_cores.py" \
      "$ROOT/build/app/outputs/flutter-apk/app-release.apk"
    ;;
  ios)
    # No signed iOS release path exists here: no archive, no .ipa and no
    # identity wired to an export step. An unsigned --no-codesign build is
    # a compile check, not a shippable artifact, so it must never be
    # reported as an OK release (audit finding F4). Never fall through to
    # the desktop bundle stage either: it would produce no valid iOS
    # artifact.
    if [ -n "${EZCORE_IOS_SIGNING_IDENTITY:-}" ]; then
      fail "EZCORE_IOS_SIGNING_IDENTITY is set but this script has no signed iOS archive/.ipa pipeline; cannot produce a release"
    fi
    if [ "${EZCORE_UNSIGNED_IOS:-}" != "1" ]; then
      fail "cannot produce a signed iOS release without EZCORE_IOS_SIGNING_IDENTITY (set EZCORE_UNSIGNED_IOS=1 only for a non-shippable compile check)"
    fi
    echo "INCOMPLETE: unsigned iOS compile check only (no archive, no .ipa, no signing); this is not a release"
    gate flutter build ios --no-codesign
    echo "INCOMPLETE: iOS compile check passed but no shippable artifact was produced"
    exit 1
    ;;
esac

# 4. bundle natives next to the app
case "$PLATFORM" in
  macos)
    APP="$ROOT/build/macos/Build/Products/Release/ezCORE.app"
    [ -d "$APP" ] || fail "missing $APP"
    FRAMEWORKS="$APP/Contents/Frameworks"
    CORES_DEST="$APP/Contents/Resources/ezcore/cores"
    # pubspec bundles cores/ as an asset, so catalog.json ships inside
    # App.framework rather than next to the core libraries.
    APP_CATALOG="$FRAMEWORKS/App.framework/Resources/flutter_assets/cores/catalog.json"
    gate cp "$RUNTIME_OUT/libezcore_runtime.dylib" "$FRAMEWORKS/"
    # The crash-containment helper is looked for beside the runtime
    # (runtime_loader.dart resolveCoreHostPath); without it here, turning
    # crash protection on in a shipped app fails to find it.
    gate cp "$RUNTIME_OUT/ezcore_core_host" "$FRAMEWORKS/"
    gate mkdir -p "$CORES_DEST"
    stage_bundled "$CORES_OUT" macos "$CORES_DEST"

    # Inside-out: cores, helper, runtime, the framework that holds the
    # catalog, then the app that contains them all. No --deep: it signs
    # nested code with the app's own settings instead of each one's own.
    for d in "$CORES_DEST"/*/; do
      lib="$(ls "$d"*_libretro.dylib)"
      macos_sign "$lib"
    done
    macos_sign "$FRAMEWORKS/ezcore_core_host" \
      --entitlements "$MACOS_CORE_HOST_ENTITLEMENTS"
    macos_sign "$FRAMEWORKS/libezcore_runtime.dylib"
    # Signing changed the cores' bytes, so the pins the app checks before
    # loading them must become the signed ones. The catalog is a bundled
    # asset inside App.framework, so that framework is re-sealed after the
    # rewrite; a core changed after this still fails the check.
    if [ -f "$APP_CATALOG" ]; then
      macos_repin_catalog "$APP_CATALOG" "$CORES_DEST" macos-arm64 dylib
      macos_sign "$FRAMEWORKS/App.framework"
    else
      fail "no bundled core catalog at $APP_CATALOG; cannot re-pin the signed cores"
    fi
    # Flutter's own framework and the plugins need the same identity: the
    # hardened runtime refuses a library from another team, at launch.
    for framework in "$FRAMEWORKS"/*.framework; do
      [ "$framework" = "$FRAMEWORKS/App.framework" ] || macos_sign "$framework"
    done
    macos_sign "$APP" --entitlements "$MACOS_APP_ENTITLEMENTS"

    macos_verify "$APP"
    for d in "$CORES_DEST"/*/; do
      macos_verify "$(ls "$d"*_libretro.dylib)"
    done
    macos_verify "$FRAMEWORKS/ezcore_core_host"
    macos_verify "$FRAMEWORKS/libezcore_runtime.dylib"
    for framework in "$FRAMEWORKS"/*.framework; do
      macos_verify "$framework"
    done

    # Notarisation is a separate step with its own credentials: it runs
    # only when its variables are set. A keychain profile keeps the secret
    # out of this script entirely; with an Apple ID the password is passed
    # through without being echoed.
    if [ -n "${EZCORE_NOTARY_PROFILE:-}" ] || \
       { [ -n "${EZCORE_NOTARY_APPLE_ID:-}" ] && [ -n "${EZCORE_NOTARY_TEAM_ID:-}" ] && [ -n "${EZCORE_NOTARY_PASSWORD:-}" ]; }; then
      ZIP="$OUT/ezcore-$VERSION-macos-arm64.zip"
      (cd "$(dirname "$APP")" && ditto -c -k --sequesterRsrc --keepParent "$(basename "$APP")" "$ZIP")
      if [ -n "${EZCORE_NOTARY_PROFILE:-}" ]; then
        gate xcrun notarytool submit "$ZIP" --wait --keychain-profile "$EZCORE_NOTARY_PROFILE"
      else
        echo "-- xcrun notarytool submit $ZIP --wait (Apple ID; password not shown)"
        xcrun notarytool submit "$ZIP" --wait \
          --apple-id "$EZCORE_NOTARY_APPLE_ID" --team-id "$EZCORE_NOTARY_TEAM_ID" \
          --password "$EZCORE_NOTARY_PASSWORD" ||
          fail "notarisation failed"
      fi
      gate xcrun stapler staple "$APP"
    fi
    (cd "$(dirname "$APP")" && ditto -c -k --sequesterRsrc --keepParent "$(basename "$APP")" "$OUT/ezcore-$VERSION-macos-arm64.zip")
    ;;
  windows)
    DIST="$ROOT/build/windows/x64/runner/Release"
    [ -d "$DIST" ] || fail "missing $DIST"
    # libezcore_runtime.dll, ezcore_core_host.exe and any core already staged
    # come from the CMake build (cmake/ezcore_bundle.cmake). The freshly built
    # cores are staged here, then the whole Release folder is archived.
    gate mkdir -p "$DIST/cores" && stage_bundled "$CORES_OUT" windows "$DIST/cores"
    (cd "$ROOT/build/windows/x64/runner" && zip -qr "$OUT/ezcore-$VERSION-windows-x64.zip" Release)
    ;;
  linux)
    DIST="$ROOT/build/linux/x64/release/bundle"
    [ -d "$DIST" ] || fail "missing $DIST"
    # Runtime (.so) and core host come from the CMake build, like the cores.
    gate mkdir -p "$DIST/cores" && stage_bundled "$CORES_OUT" linux "$DIST/cores"
    (cd "$ROOT/build/linux/x64/release" && tar -czf "$OUT/ezcore-$VERSION-linux-x64.tar.gz" bundle)
    ;;
  android)
    APK="$ROOT/build/app/outputs/flutter-apk/app-release.apk"
    [ -f "$APK" ] || fail "missing $APK (jniLibs staging: see docs/MATRIX.md)"
    gate cp "$APK" "$OUT/ezcore-$VERSION-android-arm64.apk"
    ;;
esac

# 5. final scan of what ships (bundle content, not just the repo)
gate python3 "$ROOT/scripts/license_audit.py"
gate python3 "$ROOT/scripts/verify_core_art.py"
gate bash "$ROOT/scripts/banned_content_scan.sh"
echo "OK: $OUT"
