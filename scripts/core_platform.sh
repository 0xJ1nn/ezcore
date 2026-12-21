#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

# Platform layer for scripts/build_core.sh (sourced, not executed).
#
#   EZCORE_PLATFORM: macos | linux | windows | android | ios (default macos)
#   EZCORE_ARCH:     arch per platform (defaults: macos arm64, linux x64,
#                    windows x64, android arm64-v8a, ios arm64)
#   EZCORE_OUT_DIR:  staging root override (default native/cores-<plat>-<arch>
#                    for cross builds, native/cores for macos host default)
#
# Provides: PLATFORM, ARCH, PLAT_KEY (manifest artifacts key, e.g.
# android-arm64), LIB_SUFFIX, MAKE_PLATFORM (libretro `platform=` value or
# empty for native make), toolchain env setup, and interpreter enforcement
# for iOS (manifest rule: ios must never resolve to dynarec).
# shellcheck disable=SC2034

PLATFORM="${EZCORE_PLATFORM:-macos}"

# One NDK for every Android build. build_core.sh sets ROOT before sourcing this
# file; the fallback keeps direct sourcing usable. The pin itself lives in
# toolchain.json, so a workflow and a local shell cannot quietly disagree.
: "${ROOT:=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
if command -v python3 >/dev/null 2>&1; then
  _pin_python=python3
else
  _pin_python=python
fi
NDK_VERSION="$("$_pin_python" "$ROOT/scripts/toolchain_pin.py" get ndk)"
export NDK_VERSION

default_arch() {
  case "$PLATFORM" in
    macos) echo arm64 ;;
    linux) echo x64 ;;
    windows) echo x64 ;;
    android) echo arm64-v8a ;;
    ios) echo arm64 ;;
  esac
}

ARCH="${EZCORE_ARCH:-$(default_arch)}"

case "$PLATFORM" in
  macos)   LIB_SUFFIX=dylib; MAKE_PLATFORM="";         PLAT_KEY="macos-$ARCH" ;;
  linux)   LIB_SUFFIX=so;    MAKE_PLATFORM="platform=unix"; PLAT_KEY="linux-$ARCH" ;;
  windows) LIB_SUFFIX=dll;   MAKE_PLATFORM="platform=windows"; PLAT_KEY="windows-$ARCH" ;;
  # Android make builds use plain `platform=unix` + the NDK clang from
  # android_toolchain: per-core `platform=android` branches are 32-bit
  # ARMv7-era (stella falls through to windows; mupen64plus and ppsspp
  # pin arm-linux-androideabi-gcc). CMake cores (mgba) use the
  # NDK toolchain file instead and ignore MAKE_PLATFORM.
  android) LIB_SUFFIX=so;    MAKE_PLATFORM="platform=unix"; PLAT_KEY="android-arm64" ;;
  # iOS defaults to ios-arm64: plain `platform=ios` means armv7 in every
  # libretro makefile in our matrix (swanstation excepted, and it is
  # refused on iOS before make runs).
  ios)     LIB_SUFFIX=dylib; MAKE_PLATFORM="platform=ios-arm64"; PLAT_KEY="ios-arm64" ;;
  *) echo "unknown EZCORE_PLATFORM: $PLATFORM" >&2; exit 2 ;;
esac

if [ -n "${EZCORE_OUT_DIR:-}" ]; then
  OUT_DIR="$EZCORE_OUT_DIR"
elif [ "$PLATFORM" = macos ] && [ "$ARCH" = arm64 ]; then
  OUT_DIR="$ROOT/native/cores"
else
  OUT_DIR="$ROOT/native/cores-$PLATFORM-$ARCH"
fi

# iOS interpreter enforcement: JIT-capable cores refuse here unless the
# recipe passes an explicit interpreter-forcing flag (audit trail in MATRIX).
require_interpreter_ios() { # id flag-description...
  local id="$1"; shift
  if [ "$PLATFORM" = ios ] && [ "$#" -eq 0 ]; then
    echo "REFUSED: $id needs an explicit interpreter flag for iOS (manifest execution.ios=interpreter)" >&2
    exit 5
  fi
}

# Boot-ROM builders (SameBoy) invoke $(PYTHON); make it explicit everywhere.
export PYTHON="${PYTHON:-python3}"

# iOS min-version repair: core makefiles set -miphoneos-version-min for
# compiles but rarely for the link, leaving minos == SDK (uninstallable on
# older devices, rejected next to the app target). Rewrites LC_BUILD_VERSION
# in place; unsigned at this stage so no signature is disturbed.
# The floor is the one pin every build leg reads (toolchain.json), so the app,
# the cores and the Podfile cannot quietly disagree.
IOS_MINOS="$(python3 "$ROOT/scripts/toolchain_pin.py" get ios_deployment_target)"
ios_fix_min_version() { # file
  [ "$PLATFORM" = ios ] || return 0
  local sdk
  sdk="$(xcrun --sdk iphoneos --show-sdk-version)"
  xcrun vtool -arch "$ARCH" -set-build-version ios "$IOS_MINOS" "$sdk" \
    -output "$1.fixed" "$1" && mv "$1.fixed" "$1"
  local minos
  minos="$(vtool -show-build "$1" | grep -A3 LC_BUILD_VERSION | grep minos | head -n 1)"
  echo "-- minos check: $minos"
  case "$minos" in
    *"$IOS_MINOS"*) ;;
    *) echo "REFUSED: minos repair failed for $1" >&2; return 1 ;;
  esac
}

android_toolchain() {
  : "${ANDROID_NDK_HOME:?set ANDROID_NDK_HOME (sdkmanager ndk bundle)}"
  case "$ANDROID_NDK_HOME" in
    */"$NDK_VERSION") ;;
    *)
      echo "REFUSED: ANDROID_NDK_HOME is $ANDROID_NDK_HOME; toolchain.json pins NDK $NDK_VERSION" >&2
      return 1
      ;;
  esac
  local tc="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/darwin-x86_64/bin"
  [ -d "$tc" ] || tc="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin"
  export PATH="$tc:$PATH"
  # Compiler goes through a wrapper that drops -lrt (no librt in the NDK;
  # bionic libc covers it). Several upstream makefiles add -lrt
  # unconditionally; argv is otherwise preserved byte-exact.
  # API 24 is the app's minimum (android/app build.gradle minSdk, docs/INSTALL.md):
  # compiling cores against a lower level hides symbols the app can use
  # (getifaddrs, for one) and produces undefined references at link time.
  export REAL_CC="$tc/aarch64-linux-android24-clang"
  export REAL_CXX="$tc/aarch64-linux-android24-clang++"
  export CC="$ROOT/scripts/android-wrappers/clang"
  export CXX="$ROOT/scripts/android-wrappers/clang++"
  export AR="llvm-ar" RANLIB="llvm-ranlib"
  # Host strip cannot read ELF: point STRIP at llvm-strip (dosbox-pure and
  # friends honor $(STRIP) with fallback to host strip).
  export STRIP="$tc/llvm-strip"
  # pkg-config searches the build computer by default, so CMake cores picked up
  # its libraries (minizip for one) and then failed on headers Android lacks.
  export PKG_CONFIG_LIBDIR="$tc/../sysroot/usr/lib/pkgconfig"
}

ios_toolchain() {
  # libretro `platform=ios` fragments add -arch/-isysroot themselves from
  # IOSSDK; CC must stay a plain compiler or sub-makes misparse it.
  export IOSSDK
  IOSSDK="$(xcrun --sdk iphoneos --show-sdk-path)"
  export CC="clang"
  export CXX="clang++"
}

windows_toolchain() {
  # GNU make's built-in CC/CXX defaults are `cc`/`g++`, and `cc` only exists
  # on the POSIX hosts. Every libretro makefile either inherits that default
  # (`CC ?= gcc` never fires because CC is already set) or sniffs the host;
  # state the compiler explicitly so one recipe serves every Windows shell.
  # GCC (MinGW-w64) is the pinned compiler: toolchain.json "mingw".
  local wrap="$ROOT/scripts/win-wrappers/cc"
  # A Linux host has no Windows shell, so it cross-compiles for the same PE
  # target with llvm-mingw (toolchain.json "llvm_mingw"). Everything else --
  # the wrapper, the flags, the artifact names -- stays identical: the wrapper's
  # GNU-ld-only options are chosen by the compiler it drives, and upstream's
  # host sniffing all lands in the same `platform=windows` branch because the
  # shell reports Linux, not MINGW.
  local host
  host="$(uname -s)"
  local cross=0
  case "$host" in
    MINGW*|MSYS*|CYGWIN*) ;;
    *) [ -n "$(command -v x86_64-w64-mingw32-gcc)" ] && [ -z "${REAL_CC:-}" ] && cross=1 ;;
  esac
  if [ "$cross" = 1 ]; then
    EZCORE_WINDOWS_CROSS=1
    export EZCORE_WINDOWS_CROSS
    # The cross tools, not this host's Linux compiler: they take the same
    # flags and link against the MinGW sysroot's import libraries.
    REAL_CC="$(command -v x86_64-w64-mingw32-gcc)"
    REAL_CXX="$(command -v x86_64-w64-mingw32-g++)"
    AR="${AR:-$(command -v x86_64-w64-mingw32-ar)}"
    RANLIB="${RANLIB:-$(command -v x86_64-w64-mingw32-ranlib)}"
  fi
  # Absolute compiler paths: the wrapper may be reached through a sub-make
  # whose environment is not the one this shell exported.
  REAL_CC="${REAL_CC:-$(command -v gcc)}"
  REAL_CXX="${REAL_CXX:-$(command -v g++)}"
  export REAL_CC REAL_CXX
  # No MinGW runtime DLL and no PE timestamp in the shipped artifact: the
  # wrapper appends `-static` and `-Wl,--no-insert-timestamp` at every
  # shared-link call, even when a makefile replaces LDFLAGS (Mesen does).
  # `bash` in front keeps the wrapper usable on a checkout that has no
  # executable bit (Windows).
  export CC="bash $wrap" CXX="bash $wrap --cxx"
  export AR="${AR:-ar}" RANLIB="${RANLIB:-ranlib}"
  # Host strip reads/writes PE; declared here so build_core.sh's stage step
  # cannot pick up a toolchain strip that cannot read the artifact.
  export STRIP="${STRIP:-strip}"
}
