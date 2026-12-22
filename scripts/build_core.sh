#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

# Builds libretro core plugins from upstream source into build/cores/<id>/.
# Usage:
#   scripts/build_core.sh --fetch-headers      # vendor libretro.h (once)
#   scripts/build_core.sh sameboy              # build one core (host macos-arm64)
#   scripts/build_core.sh --tier1              # run-verified macOS set
#   EZCORE_PLATFORM=android scripts/build_core.sh --tier-android
#   EZCORE_PLATFORM=ios scripts/build_core.sh --tier-ios
#   EZCORE_PLATFORM=linux scripts/build_core.sh --tier-desktop   # CI runner
#   EZCORE_PLATFORM=windows scripts/build_core.sh --tier-desktop # CI runner
# Env: EZCORE_PLATFORM (macos|linux|windows|android|ios),
#      EZCORE_ARCH (default per platform), EZCORE_OUT_DIR (staging root),
#      ANDROID_NDK_HOME (android builds).
# Hold cores (citra_hold, switch_hold) refuse to build. This is
# deliberate — see cores/<id>/manifest.json blocked_reason.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# NOTE: never use Flutter's build/ dir — `flutter clean` would wipe cores.
SRC_DIR="$ROOT/native/src"
JOBS="${JOBS_OVERRIDE:-$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)}"

# Platform layer: PLATFORM/ARCH/PLAT_KEY/LIB_SUFFIX/MAKE_PLATFORM/OUT_DIR,
# toolchain setup, iOS interpreter enforcement (see core_platform.sh).
# shellcheck source=core_platform.sh
. "$ROOT/scripts/core_platform.sh"

clone() { # repo dest (shallow, pinned branch/tag when known)
  local repo="$1" dest="$2" ref="${3:-}"
  if [ -d "$dest/.git" ]; then
    echo "-- $dest exists, skipping clone"
    return 0
  fi
  git clone --depth 1 ${ref:+--branch "$ref"} "$repo" "$dest"
}

# The documented environment coverage counts commands in this header, so the
# header must not move by itself.
LIBRETRO_COMMON_PIN=0dba3604873f41c37cd166dfb700a335743cc343

fetch_headers() {
  local dest="$ROOT/runtime/external/libretro-common"
  [ -d "$dest/.git" ] || git init -q "$dest"
  if [ "$(git -C "$dest" rev-parse -q --verify HEAD || true)" != "$LIBRETRO_COMMON_PIN" ]; then
    git -C "$dest" fetch -q --depth 1 \
      https://github.com/libretro/libretro-common.git "$LIBRETRO_COMMON_PIN"
    git -C "$dest" checkout -q --detach FETCH_HEAD
  fi
  test -f "$dest/include/libretro.h"
  echo "OK: libretro.h vendored"
}

stage() { # id file [destname]
  local id="$1" file="$2"
  local dest="${3:-${id}_libretro.$LIB_SUFFIX}"
  mkdir -p "$OUT_DIR/$id"
  cp "$file" "$OUT_DIR/$id/$dest"
  # Strip debug symbols (large cores shrink substantially). Dynamic symbols needed by
  # dlopen are preserved (-x/-g remove debug info only). Pinned bytes are
  # the stripped bytes — dev, pins and bundles all agree.
  case "$PLATFORM" in
    macos|ios) strip -x "$OUT_DIR/$id/$dest" ;;
    linux) "${STRIP:-strip}" -g "$OUT_DIR/$id/$dest" ;;
    android) "${STRIP:?set by android_toolchain}" -g "$OUT_DIR/$id/$dest" ;;
    windows)
      # MinGW strip reads/writes PE; --strip-unneeded keeps the export table
      # (retro_* / retro_get_*) and drops nothing dlopen needs. It also stamps
      # the COFF header with the current time (and the checksum follows),
      # which made two clean builds of one recipe differ. Zero both fields
      # afterwards so a pinned sha256 describes the recipe, not the clock.
      local before after
      before=$(wc -c < "$OUT_DIR/$id/$dest")
      "${STRIP:-strip}" --strip-unneeded "$OUT_DIR/$id/$dest"
      "${PYTHON:-python3}" - "$OUT_DIR/$id/$dest" <<'PY'
import struct
import sys

path = sys.argv[1]
data = bytearray(open(path, "rb").read())
pe = struct.unpack_from("<I", data, 0x3C)[0]
if data[pe:pe + 4] == b"PE\0\0":
    # COFF TimeDateStamp, then the optional header's CheckSum (offset 64).
    struct.pack_into("<I", data, pe + 8, 0)
    struct.pack_into("<I", data, pe + 24 + 64, 0)
    open(path, "wb").write(data)
PY
      after=$(wc -c < "$OUT_DIR/$id/$dest")
      echo "-- stripped $dest: $before -> $after bytes"
      ;;
  esac
  ios_fix_min_version "$OUT_DIR/$id/$dest"
  # macOS: ad-hoc sign at stage time — the pins describe the signed bytes
  # (what actually ships), and the app verifies the bundle against those
  # pins before staging. Signing after pinning rewrites the bytes and
  # breaks the app's verification; never re-sign a pinned artifact.
  case "$PLATFORM" in
    macos) codesign --force -s - "$OUT_DIR/$id/$dest" ;;
  esac
  (cd "$OUT_DIR/$id" && { shasum -a 256 "$dest" 2>/dev/null || sha256sum "$dest"; } | tee SHA256SUMS)
}

stage_system_data() { # id srcdir name — core-owned data for <system>/<name> (core system data)
  local id="$1" src="$2" name="$3"
  local dest="$OUT_DIR/$id/system/$name"
  [ -d "$src" ] || { echo "stage_system_data: $src missing" >&2; return 1; }
  rm -rf "$dest"
  mkdir -p "$(dirname "$dest")"
  cp -R "$src" "$dest"
  # Data only: the app refuses executable bits and links in system data.
  find "$dest" -type l -delete
  find "$dest" -type f -exec chmod a-x {} +
}

# Portable make wrapper: libretro `platform=` value + parallelism.
# Toolchains (android NDK / iOS SDK env) are installed by dispatch.
# One-shot override per call (auto-cleared, never leaks across recipes):
#   MAKE_PLATFORM_OVERRIDE="platform=unix" core_make "$dir"
# MAKEBIN selects the make binary (SameBoy needs GNU make 4+ for realpath).
# Tree lock: concurrent same-tree builds poison each other (verified mac+iOS
# scummvm object race). Serializes per source dir; different cores still
# build in parallel.
core_make() { # dir [make-args...]
  local dir="$1"; shift
  local mp="${MAKE_PLATFORM_OVERRIDE:-$MAKE_PLATFORM}"
  MAKE_PLATFORM_OVERRIDE=""
  # Most libretro makefiles assign CC unconditionally in their iOS block
  # (`CC = clang -arch arm64 -isysroot $(IOSSDK)`), which discards the shared
  # compiler and the deployment floor. A command-line assignment wins over
  # both `=` and `+=` in the makefile, so the source stays unmodified and
  # every iOS make core gets the same compiler, architecture, SDK and floor.
  local iosargs=()
  if [ "$PLATFORM" = ios ]; then
    iosargs=(CC="clang -arch $ARCH -isysroot $IOSSDK -miphoneos-version-min=$IOS_MINOS"
             CXX="clang++ -arch $ARCH -isysroot $IOSSDK -miphoneos-version-min=$IOS_MINOS")
  fi
  local rc
  if command -v flock >/dev/null 2>&1; then
    # shellcheck disable=SC2086
    flock "$dir/.ezcore-make.lock" "${MAKEBIN:-make}" -C "$dir" $mp -j"$JOBS" \
      "$@" ${iosargs[@]+"${iosargs[@]}"}
    rc=$?
  else
    # shellcheck disable=SC2086
    "${MAKEBIN:-make}" -C "$dir" $mp -j"$JOBS" "$@" \
      ${iosargs[@]+"${iosargs[@]}"}
    rc=$?
  fi
  if [ $rc -eq 0 ]; then
    echo "$PLATFORM-$ARCH" > "$dir/.ezcore-build-ok"
  else
    rm -f "$dir/.ezcore-build-ok"
  fi
  return $rc
}

# ---------------- TIER 1: run-verified recipes (macOS arm64) ----------------

# Pristine-checkout reset on platform switches: objects for one OS poison
# another's link (verified both directions). Correctness marker: core_make
# writes .ezcore-build-ok on success; core_reset cleans unless the marker
# matches this platform. A run killed mid-build leaves no (or a stale)
# marker, so the next run cleans instead of resuming poisoned objects.
# Same-platform rebuilds stay incremental. Submodule checkouts survive
# (nested repos untouched).
# EZCORE_NO_RESET=1 skips (iteration only — never for pins/releases).
core_reset() { # srcdir
  [ "${EZCORE_NO_RESET:-0}" = 1 ] && return 0
  local ok="$1/.ezcore-build-ok" want="$PLATFORM-$ARCH"
  if [ -f "$ok" ] && [ "$(cat "$ok")" = "$want" ]; then return 0; fi
  git -C "$1" reset -q --hard
  git -C "$1" clean -fdx -q
  rm -f "$ok" "$1/.ezcore-build-platform"
  # Nested checkouts (e.g. scummvm's deps/ clones): the superproject clean
  # never descends into them, so stale foreign objects survive forever
  # (verified: Sep-11 macOS objects poisoning iOS links). Reset them too.
  while IFS= read -r gitdir; do
    repo="$(dirname "$gitdir")"
    [ "$repo" = "$1" ] && continue
    git -C "$repo" reset -q --hard
    git -C "$repo" clean -fdx -q
  done < <(find "$1" -name .git -print 2>/dev/null | head -n 64)
}

build_pocketbit() {
  clone https://github.com/LIJI32/SameBoy.git "$SRC_DIR/SameBoy"
  core_reset "$SRC_DIR/SameBoy"
  # Windows portability: PE has no ELF symbol visibility, and upstream's
  # -Werror rejects both the visibility attribute and the LP64 assumption in
  # the save-state probe (negated size_t offset: long is 32-bit on LLP64).
  local patch="$ROOT/patches/pocketbit/0001-windows-portability.patch"
  if git -C "$SRC_DIR/SameBoy" apply --reverse --check "$patch" >/dev/null 2>&1; then
    echo "-- patch already applied: $(basename "$patch")"
  else
    git -C "$SRC_DIR/SameBoy" apply "$patch"
  fi
  # GNU make 4+ required: BootROM rules use $(realpath) (make 3.81 lacks it).
  # Serial build: the BootROM pb12 link step races under -j (triplicate
  # link jobs, missing order-only prerequisite upstream).
  # gmake is the explicit GNU-make name (macOS brew); Linux make is already
  # GNU, so accept it when its version is 4+.
  MAKEBIN=""
  if command -v gmake >/dev/null; then
    MAKEBIN="gmake"
  elif command -v make >/dev/null && make --version 2>/dev/null | grep -q "GNU Make [4-9]"; then
    MAKEBIN="make"
  else
    echo "GNU make 4+ required for SameBoy (gmake, or make >= 4)" >&2
    exit 2
  fi
  # GNU make 4+ (realpath) + serial: BootROM pb12 link step races.
  # NATIVE_CC: upstream picks `clang --target=x86_64-pc-windows` for MINGW
  # hosts, and this machine's clang has no MSVC installation to link against.
  # The host tool only has to run here, so build it with the pinned MinGW GCC.
  # CC/CXX: upstream re-expands `CC=$(CC)` through the parent makefile, where
  # a value containing a space (`bash <wrapper>`) is split into separate
  # arguments and reaches the linker as file names. Hand this core the bare
  # compiler and restate the wrapper's shared-link flags; the command-line
  # LDFLAGS also replaces the clang/MSVC options the MINGW branch of the top
  # makefile would leak into the libretro link (--target=,
  # -Wl,/NODEFAULTLIB:, -fuse-ld=lld).
  local wargs=()
  if [ "$PLATFORM" = windows ]; then
    # NATIVE_CC: the boot-ROM compressor is a HOST program (its output is piped
    # into a source file here), so it is built with the host compiler. The
    # cross compiler would name it pb12.exe and produce a PE binary this shell
    # cannot run; upstream looks it up as build/pb12 and would find nothing.
    local native_cc="$REAL_CC"
    [ "${EZCORE_WINDOWS_CROSS:-0}" = 1 ] && native_cc=cc
    wargs=(CC="$REAL_CC" CXX="$REAL_CXX" NATIVE_CC="$native_cc"
           LDFLAGS="-static -Wl,--no-insert-timestamp")
    if [ "${EZCORE_WINDOWS_CROSS:-0}" = 1 ]; then
      # The link runs as `$(LD) ...` with LD = $(CC), so the wrapper's PE-safe
      # link flags only reach it through LD on the command line.
      wargs+=(LD="bash $ROOT/scripts/win-wrappers/cc")
    fi
  fi
  MAKEBIN="$MAKEBIN" JOBS=1 \
    core_make "$SRC_DIR/SameBoy" libretro ${wargs[@]+"${wargs[@]}"}
  if [ "$PLATFORM" = ios ]; then
    stage pocketbit "$SRC_DIR/SameBoy/build/bin/sameboy_libretro_ios.dylib"
  else
    stage pocketbit "$SRC_DIR/SameBoy/build/bin/sameboy_libretro.$LIB_SUFFIX"
  fi
}

build_advancebit() {
  clone https://github.com/libretro/mgba.git "$SRC_DIR/mgba-libretro"
  core_reset "$SRC_DIR/mgba-libretro"
  # The vendored zlib fallback is never linked into the libretro target
  # upstream, so a host without a system zlib (Windows) fails at link on
  # crc32/inflate. See patches/advancebit/.
  local patch="$ROOT/patches/advancebit/0001-link-vendored-zlib.patch"
  if git -C "$SRC_DIR/mgba-libretro" apply --reverse --check "$patch" >/dev/null 2>&1; then
    echo "-- patch already applied: $(basename "$patch")"
  else
    git -C "$SRC_DIR/mgba-libretro" apply "$patch"
  fi
  require_interpreter_ios advancebit
  if [ "$PLATFORM" = android ]; then
    android_toolchain
    # NDK r27 (Clang 18) promotes implicit declarations to errors; mGBA's
    # vendored minizip predates that. Scoped downgrade, C only.
    cmake -S "$SRC_DIR/mgba-libretro" -B "$SRC_DIR/mgba-libretro/build-android" \
      -G Ninja -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_TOOLCHAIN_FILE="$ANDROID_NDK_HOME/build/cmake/android.toolchain.cmake" \
      -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-24 \
      -DCMAKE_C_FLAGS="-Wno-error=implicit-function-declaration -Wno-error=int-conversion" \
      -DBUILD_LIBRETRO=ON -DBUILD_QT=OFF -DBUILD_SDL=OFF -DBUILD_SUITE=OFF \
      -DBUILD_TEST=OFF -DBUILD_PYTHON=OFF -DBUILD_EXAMPLE=OFF \
      -DBUILD_PERF=OFF -DBUILD_CINEMA=OFF -DBUILD_HEADLESS=OFF
    cmake --build "$SRC_DIR/mgba-libretro/build-android" --target mgba_libretro -j"$JOBS"
    stage advancebit "$SRC_DIR/mgba-libretro/build-android/mgba_libretro.so"
    return
  fi
  # Windows has no libepoxy probe here, and CMake refuses to configure unless
  # the frontend library is skipped; the only target this recipe stages is the
  # libretro core. The compiler is named explicitly because the Windows
  # toolchain exports a wrapper (`bash <script>`) for make-based recipes, and
  # CMake takes a compiler as one executable path. Other platforms keep their
  # existing configure.
  local winargs=()
  if [ "$PLATFORM" = windows ]; then
    # CMake needs a Windows path it can stat; the shell's is a MSYS one, and
    # only a Windows shell has cygpath at all (a Linux cross build passes the
    # POSIX paths through).
    local cc="$REAL_CC" cxx="$REAL_CXX"
    if command -v cygpath >/dev/null 2>&1; then
      cc="$(cygpath -w "$REAL_CC")"
      cxx="$(cygpath -w "$REAL_CXX")"
    fi
    winargs=(-DSKIP_LIBRARY=ON -DBUILD_LTO=OFF
             "-DCMAKE_C_COMPILER=$cc"
             "-DCMAKE_CXX_COMPILER=$cxx"
             # A PE target has no RPATH to rewrite at install time, and Ninja
             # refuses to generate the relink step for one; build with the
             # install RPATH instead.
             -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON
             "-DCMAKE_SHARED_LINKER_FLAGS=-static -Wl,--no-insert-timestamp")
    if [ "${EZCORE_WINDOWS_CROSS:-0}" = 1 ]; then
      # A Linux host also has its own zlib, libzip, sqlite and OpenGL headers,
      # and every probe finds them, so the cross compile mixed Linux headers
      # into a PE build. The find root is the MinGW sysroot next to the cross
      # compiler, and an empty pkg-config search path makes pkg-config answer
      # for the target too (the vendored fallbacks are then used). The
      # vendored zlib predates this CMake's policy floor.
      local mingw_root
      mingw_root="$(cd "$(dirname "$(command -v x86_64-w64-mingw32-gcc)")/.." && pwd)"
      mingw_root="$mingw_root/x86_64-w64-mingw32"
      winargs+=(-DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DUSE_LIBZIP=OFF
                -DCMAKE_SYSTEM_NAME=Windows
                "-DCMAKE_RC_COMPILER=x86_64-w64-mingw32-windres"
                "-DCMAKE_FIND_ROOT_PATH=$mingw_root"
                -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY
                -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY
                -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY)
      export PKG_CONFIG_LIBDIR="$(mktemp -d)"
      trap 'rm -rf "$PKG_CONFIG_LIBDIR"' EXIT
    fi
  fi
  # iOS: the libretro target is the only one this recipe stages, and it must
  # be a device dylib (CMAKE_SYSTEM_NAME=iOS is what makes CMake use the
  # iPhoneOS SDK instead of the host macOS one). The deployment floor and the
  # install name come from the shared iOS layer, like every other core.
  local iosargs=()
  if [ "$PLATFORM" = ios ]; then
    iosargs=(-DCMAKE_SYSTEM_NAME=iOS
             "-DCMAKE_OSX_SYSROOT=$IOSSDK"
             "-DCMAKE_OSX_DEPLOYMENT_TARGET=$IOS_MINOS"
             -DCMAKE_OSX_ARCHITECTURES=arm64)
    rm -rf "$SRC_DIR/mgba-libretro/build-$PLATFORM-$ARCH"
  fi
  cmake -S "$SRC_DIR/mgba-libretro" -B "$SRC_DIR/mgba-libretro/build-$PLATFORM-$ARCH" \
    -G Ninja -DCMAKE_BUILD_TYPE=Release ${winargs[@]+"${winargs[@]}"} \
    ${iosargs[@]+"${iosargs[@]}"} \
    -DBUILD_LIBRETRO=ON -DBUILD_QT=OFF -DBUILD_SDL=OFF -DBUILD_SUITE=OFF \
    -DBUILD_TEST=OFF -DBUILD_PYTHON=OFF -DBUILD_EXAMPLE=OFF \
    -DBUILD_PERF=OFF -DBUILD_CINEMA=OFF -DBUILD_HEADLESS=OFF
  cmake --build "$SRC_DIR/mgba-libretro/build-$PLATFORM-$ARCH" --target mgba_libretro -j"$JOBS"
  stage advancebit "$SRC_DIR/mgba-libretro/build-$PLATFORM-$ARCH/mgba_libretro.$LIB_SUFFIX"
}

build_realmode() {
  clone https://github.com/libretro/dosbox-pure.git "$SRC_DIR/dosbox-pure"
  core_reset "$SRC_DIR/dosbox-pure"
  # Android NDK has no libpthread (bionic libc covers it). ISMAC= defeats
  # the host sniff (/Applications wildcard) so the generic unix branch
  # (OUTNAME .so, env CXX honored) is used instead of the macOS one.
  # STRIP comes from android_toolchain (llvm-strip; host strip can't ELF).
  extra=""
  # LDLIBS= drops -lpthread (bionic libc covers it); the static C++ runtime
  # replaces libc++_shared.so, which nothing on Android provides.
  [ "$PLATFORM" = android ] && extra="LDLIBS=-static-libstdc++ ISMAC="
  # shellcheck disable=SC2086
  core_make "$SRC_DIR/dosbox-pure" $extra
  out="dosbox_pure_libretro.$LIB_SUFFIX"
  [ "$PLATFORM" = ios ] && out="dosbox_pure_libretro_ios.dylib"
  stage realmode "$SRC_DIR/dosbox-pure/$out"
}

# SNES: bsnes (bsnes-emu/bsnes), the maintained accuracy-focused emulator with
# an in-tree libretro target. Its platform detection has no Android branch, so
# an Android build is made as platform=unix with the NDK clang, plus one patch
# giving that platform a link rule; the desktop build keeps platform=linux.
BSNES_SHA=11fa5e7608b6cc887d900541feef38a5947a8c6f
build_bsnes() {
  clone https://github.com/bsnes-emu/bsnes.git "$SRC_DIR/bsnes"
  core_reset "$SRC_DIR/bsnes"
  git -C "$SRC_DIR/bsnes" cat-file -e "$BSNES_SHA^{commit}" 2>/dev/null \
    || git -C "$SRC_DIR/bsnes" fetch --depth 1 origin "$BSNES_SHA"
  git -C "$SRC_DIR/bsnes" checkout -q --detach "$BSNES_SHA"
  local patch="$ROOT/patches/bsnes/0001-libretro-unix-link.patch"
  if git -C "$SRC_DIR/bsnes" apply --reverse --check "$patch" >/dev/null 2>&1; then
    echo "-- patch already applied: $(basename "$patch")"
  else
    git -C "$SRC_DIR/bsnes" apply "$patch"
  fi
  local plat="$MAKE_PLATFORM"
  [ "$PLATFORM" = android ] && plat="platform=unix"
  MAKE_PLATFORM_OVERRIDE="$plat" \
    core_make "$SRC_DIR/bsnes/bsnes" target=libretro local=false
  # The libretro target names its output bsnes_libretro.<ext> on every
  # platform; iOS appends _ios to the dylib name.
  out="bsnes_libretro.$LIB_SUFFIX"
  [ "$PLATFORM" = ios ] && out="bsnes_libretro_ios.dylib"
  stage bsnes "$SRC_DIR/bsnes/bsnes/out/$out"
}

# ------------- TIER 2: scripted, awaiting first verified run -------------
# Each exits 3 until its recipe has produced a dylib once on this machine.
unverified() { echo "UNVERIFIED recipe: $1 — see script source"; exit 3; }

build_geometry1() {
  clone https://github.com/libretro/swanstation.git "$SRC_DIR/swanstation"
  core_reset "$SRC_DIR/swanstation"
  require_interpreter_ios geometry1
  # This makefile passes BUILD_DATE (a value with a space) through its own
  # quote-heavy recipe. With the Windows wrapper as CC (`bash <script>`) the
  # define reached the compiler malformed; the bare compiler is used here.
  # On a Linux cross build the linker is the wrapper's business: the makefile
  # adds an ELF version script to the shared link, which lld rejects, so the
  # link goes through the wrapper (`-Wl` flags are dropped there) while the
  # compile stays bare.
  # LDFLAGS goes in the environment, not on the make command line: a
  # command-line value would replace the makefile's own `-shared` and link an
  # executable, while an environment value is only the starting point.
  # BUILD_DATE defaults to `date`, so two builds of the same commit embedded
  # different bytes; use the commit date instead so a pin describes the source.
  if [ "$PLATFORM" = windows ]; then
    local build_date margs=()
    build_date="$(TZ=UTC git -C "$SRC_DIR/swanstation" log -1 \
      --date=format-local:'%Y-%m-%d %H:%M:%S' --format=%cd)"
    if [ "${EZCORE_WINDOWS_CROSS:-0}" = 1 ]; then
      # LD is a makefile assignment (`LD = $(CXX)`), so only a command-line
      # value reaches the link.
      margs=(LD="bash $ROOT/scripts/win-wrappers/cc --cxx")
    fi
    CC="$REAL_CC" CXX="$REAL_CXX" \
      LDFLAGS="-static -Wl,--no-insert-timestamp" \
      BUILD_DATE="$build_date" \
      core_make "$SRC_DIR/swanstation" -f Makefile.libretro \
        ${margs[@]+"${margs[@]}"}
  elif [ "$PLATFORM" = android ]; then
    # The makefile guesses CPU_ARCH from the build computer (`uname -m`,
    # x86_64 here), so it compiled the x64 recompiler against the arm64
    # compiler. State the target: aarch64 selects the vixl include paths
    # and the arm64 recompiler sources. PTHREAD_FLAGS= drops -lpthread,
    # which the NDK does not have (bionic libc covers it).
    core_make "$SRC_DIR/swanstation" -f Makefile.libretro CPU_ARCH=aarch64 \
      PTHREAD_FLAGS=
  else
    core_make "$SRC_DIR/swanstation" -f Makefile.libretro
  fi
  stage geometry1 "$SRC_DIR/swanstation/swanstation_libretro.$LIB_SUFFIX"
}

# Capitalised-spelling header shim for MinGW cross builds. Sources spell
# Windows.h, Winsock2.h, D3Dcommon.h and friends with capitals, which resolve
# only on the case-insensitive Windows filesystem; the MinGW sysroot's headers
# are lowercase. Prints the directory holding one-liner headers of each
# capitalised spelling that include the real one. Outside the repository.
win_case_shim() {
  local shim="$HOME/.cache/ezcore-work/win-case-shim"
  mkdir -p "$shim"
  local caps=(
    AclAPI D3Dcommon D3Dcompiler DirectXMath Errors InitGuid Inspectable
    SDKDDKVer ShlObj Uxtheme Vssym32 Wbemidl Windows Wincrypt WinInet
    Windowsx WindowsX WinError Winsock2 WinSock2 WinUser WS2tcpip
    Ws2ipdef Ws2tcpip XAudio2 XInput
  )
  local cap
  for cap in "${caps[@]}"; do
    printf '#include <%s.h>\n' "$(echo "$cap" | tr 'A-Z' 'a-z')" > "$shim/$cap.h"
  done
  echo "$shim"
}

# FFmpeg static libraries for a MinGW Windows x64 link, built from the FFmpeg
# source the ppsspp tree already carries (a submodule) with the feature lists
# its own linux_x86-64.sh asks for. The tree's prebuilt Windows import
# libraries are MSVC archives, which lld cannot link against the MinGW
# runtime. Out-of-tree, into a prefix outside any core checkout: core_reset
# cleans the checkout, the reuse survives. Returns 2 when the source tree has
# no FFmpeg (submodules not fetched).
build_ppsspp_ffmpeg_mingw() { # ffmpeg-src-dir prefix
  local src="$1" prefix="$2"
  [ -f "$src/configure" ] || return 2
  # Already built: the prefix holds one core's worth of static libraries, and
  # a rebuild would only re-run configure over them.
  [ -f "$prefix/lib/libavcodec.a" ] && return 0
  local jobs="${JOBS:-4}"
  mkdir -p "$prefix/build"
  (
    cd "$prefix/build"
    "$src/configure" --prefix="$prefix" --arch=x86_64 --target-os=mingw32 \
      --cross-prefix=x86_64-w64-mingw32- --enable-cross-compile \
      --cc="$REAL_CC" --cxx="$REAL_CXX" \
      --disable-shared --enable-static \
      --disable-avdevice --disable-filters --disable-programs \
      --disable-network --disable-avfilter --disable-postproc \
      --disable-encoders --disable-doc --disable-ffplay --disable-ffprobe \
      --disable-ffserver --disable-ffmpeg --disable-everything \
      --enable-decoder=h264 --enable-decoder=mpeg4 --enable-decoder=h263 \
      --enable-decoder=h263p --enable-decoder=mpeg2video \
      --enable-decoder=mjpeg --enable-decoder=mjpegb \
      --enable-decoder=aac --enable-decoder=aac_latm \
      --enable-decoder=atrac3 --enable-decoder=atrac3p \
      --enable-decoder=mp3 --enable-decoder=pcm_s16le \
      --enable-decoder=pcm_s8 \
      --enable-demuxer=h264 --enable-demuxer=h263 --enable-demuxer=m4v \
      --enable-demuxer=mpegps --enable-demuxer=mpegvideo \
      --enable-demuxer=avi --enable-demuxer=mp3 --enable-demuxer=aac \
      --enable-demuxer=pmp --enable-demuxer=oma \
      --enable-demuxer=pcm_s16le --enable-demuxer=pcm_s8 \
      --enable-demuxer=wav \
      --enable-encoder=ffv1 --enable-encoder=huffyuv \
      --enable-encoder=mpeg4 --enable-encoder=pcm_s16le \
      --enable-muxer=avi \
      --enable-parser=h264 --enable-parser=mpeg4video \
      --enable-parser=mpegvideo --enable-parser=aac \
      --enable-parser=aac_latm --enable-parser=mpegaudio \
      --enable-protocol=file --enable-pic --disable-yasm \
      --extra-cflags="-D__STDC_CONSTANT_MACROS -O2"
    make -j"$jobs"
    make install
  )
}

build_portcomp() {
  clone https://github.com/hrydgard/ppsspp.git "$SRC_DIR/ppsspp"
  core_reset "$SRC_DIR/ppsspp"
  (cd "$SRC_DIR/ppsspp" && git submodule update --init --depth 1 --recursive)
  # macOS-arm64 adaptation (Android-only adrenotools, dlfcn probe):
  # scripts/apply_ppsspp_macos_fix.py is idempotent and refuses loudly
  # when upstream drifts.
  python3 "$ROOT/scripts/apply_ppsspp_macos_fix.py" "$SRC_DIR/ppsspp"
  if [ "$PLATFORM" = ios ]; then
    # Upstream Makefile.common is included before the platform block sets
    # PLATFORM_EXT=darwin, so the generic branch adds the X11 Vulkan define
    # even for iOS. Remove it; iOS has no X11 and uses GLES/OpenGLES.
    # Upstream tests the generic `arm64` platform branch before the `ios`
    # branch, so `ios-arm64` is misdetected as a host arm64 build (GNU ld
    # flags, .so target). Exclude it from the generic branch.
    mk="$SRC_DIR/ppsspp/libretro/Makefile"
    MINOS="$IOS_MINOS" python3 - "$mk" <<'PY'
import os
import re
import sys
p = sys.argv[1]
MINOS = os.environ["MINOS"]
s = open(p).read()
s, n = re.subn(
    r"else ifneq \(,\$\(findstring arm64,\$\(platform\)\)\)",
    "else ifneq (,$(findstring arm64,$(filter-out %ios-arm64,$(platform))))",
    s, count=1)
if n != 1:
    raise SystemExit("PPSSPP arm64 platform guard not found; refusing stale patch")
# Upstream's iOS min-version is 5.0/8.0; our floor is the toolchain pin and thread_local
# needs the modern target.
s = s.replace("-miphoneos-version-min=5.0", "-miphoneos-version-min=" + MINOS)
s = s.replace("-miphoneos-version-min=8.0", "-miphoneos-version-min=" + MINOS)
# The generic branch adds a GNU ld flag that Apple's linker rejects.
s = s.replace("LDFLAGS += -Wl,--gc-sections", "")
open(p, "w").write(s)
PY
    # iOS has no system(3); this call only opens an editor for ini files.
    fu="$SRC_DIR/ppsspp/Common/File/FileUtil.cpp"
    python3 - "$fu" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
needle = "int retval = system(iniFile.c_str());"
if needle in s:
    open(p, "w").write(s.replace(needle, 'int retval = -1; (void)iniFile;  // ezCORE: no system(3) on iOS', 1))
PY
    lua="$SRC_DIR/ppsspp/ext/lua/loslib.c"
    python3 - "$lua" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
needle = "#define l_system(cmd)\tsystem(cmd)"
if needle in s:
    open(p, "w").write(s.replace(needle, "#define l_system(cmd) ((cmd) == NULL ? 0 : -1)", 1))
PY
    common="$SRC_DIR/ppsspp/libretro/Makefile.common"
    python3 - "$common" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
needle = "COREFLAGS += -DVK_USE_PLATFORM_XLIB_KHR\n"
if needle in s:
    open(p, "w").write(s.replace(needle, "", 1))
# The osx-arm64 workaround disables libpng runtime NEON; iOS arm64 has the
# same missing asm wiring, so apply it there too.
s = s.replace("ifneq (,$(findstring osx,$(platform)))\nCPUFLAGS += -DPNG_ARM_NEON_OPT=0",
              "ifneq (,$(filter osx ios-arm64,$(platform)))\nCPUFLAGS += -DPNG_ARM_NEON_OPT=0")
open(p, "w").write(s)
PY
    # A stale generated config can still define HAVE_STRONG_GETAUXVAL from a
    # previous host build; iOS has no <sys/auxv.h>. Guard that branch.
    hw="$SRC_DIR/ppsspp/ext/cpu_features/src/hwcaps.c"
    python3 - "$hw" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
s = s.replace("#if defined(HAVE_STRONG_GETAUXVAL)\n#include <sys/auxv.h>",
              "#if defined(HAVE_STRONG_GETAUXVAL) && !defined(__APPLE__)\n#include <sys/auxv.h>", 1)
s = s.replace('#else\n#error "This platform does not provide hardware capabilities."',
              '#elif defined(__APPLE__)\nstatic unsigned long GetElfHwcapFromGetauxval(uint32_t hwcap_type) {\n  (void)hwcap_type;\n  return 0;\n}\n#else\n#error "This platform does not provide hardware capabilities."', 1)
open(p, "w").write(s)
PY
  fi
  # PPSSPP's libretro port starts with CPUCore::INTERPRETER on platforms
  # without JIT capability and exposes a runtime CPU-core option. For the iOS
  # bundle pin that option's default to Interpreter so no shipped default
  # selects the dynarec (App Review 2.5.2/4.7).
  require_interpreter_ios portcomp "runtime CPUCore::INTERPRETER default"
  if [ "$PLATFORM" = ios ]; then
    opts="$SRC_DIR/ppsspp/libretro/libretro_core_options.h"
    python3 - "$opts" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
needle = '         "JIT"\n   },\n   {\n      "ppsspp_fast_memory",'
if needle in s:
    open(p, "w").write(s.replace(needle, '         "Interpreter"\n   },\n   {\n      "ppsspp_fast_memory",', 1))
PY
  fi
  # TARGET_ARCH=arm64 (macOS only): the Makefile misdetects arm64
  # (contains "64") as x86_64 and injects -msse/-msse2. Override wins.
  local extra=()
  case "$PLATFORM" in
    macos|ios) extra=(TARGET_ARCH=arm64) ;;
    # The unix branch injects -DVK_USE_PLATFORM_XLIB_KHR and includes
    # <X11/Xlib.h>, which Android does not have; PLATFORM_EXT=android
    # replaces that (the makefile assigns it, so the override is on the
    # command line). -DANDROID is what the VR headers test to pull in
    # <jni.h>; the makefile's own android branch is the only place it is set
    # and that branch is unreachable for arm64. A command-line COREFLAGS
    # replaces the makefile's, so repeat its definitions.
    # The FFmpeg flags point the link at the Android arm64 static libraries
    # that ship in the ppsspp tree (the unix branch would name the desktop
    # ones), and PTHREAD_FLAGS= drops -lpthread (bionic libc covers it).
    # LDFLAGS replaces the makefile's own link line (the arm64 branch builds
    # it with +=), so it is restated here with the NDK libraries only: -llog
    # for the log calls, -lGLESv2 -lEGL for the GLES renderer, and neither
    # -lpthread nor -lrt (bionic libc covers both).
    android) extra=(TARGET_ARCH=arm64 platform=android-arm64-gles PLATFORM_EXT=android
      HAVE_NEON=0
      "LDFLAGS=-shared -Wl,--version-script=link.T -Wl,--no-undefined -llog -lGLESv2 -lEGL -static-libstdc++"
      PTHREAD_FLAGS= FFMPEGINCFLAGS=-I../ffmpeg/android/arm64/include
      FFMPEGLIBDIR=../ffmpeg/android/arm64/lib
      "FFMPEGLDFLAGS=-L../ffmpeg/android/arm64/lib -lavformat -lavcodec -lavutil -lswresample -lswscale"
      "COREFLAGS=-DANDROID -D__LIBRETRO__ -DPPSSPP -DWITH_UPNP -DGLEW_STATIC -DGLEW_NO_GLU -DMINIUPNP_STATICLIB -DZ7_ST -DHTTPS_NOT_AVAILABLE -DSTACK_LINE_READER_BUFFER_SIZE=1024 -DARMIPS_USE_STD_FILESYSTEM -DRC_DISABLE_LUA -DHAVE_DLFCN_H -DPNG_ARM_NEON_OPT=0") ;;
  esac
  if [ "${EZCORE_WINDOWS_CROSS:-0}" = 1 ]; then
    # The Windows branch assigns CC = gcc and CXX = g++ unconditionally, so
    # the cross compiler only reaches it as a command-line value. The link
    # also adds an ELF version script, which lld rejects, so LD goes through
    # the wrapper while the compile keeps the bare compiler.
    #
    # Windows.h, Winsock2.h, D3Dcommon.h and friends are spelled with capitals
    # in the sources, and resolve only on the case-insensitive Windows
    # filesystem; the MinGW sysroot's headers are lowercase. win_case_shim
    # makes one-liner headers of each capitalised spelling that include the
    # real one, outside the repository.
    local shim
    shim="$(win_case_shim)"
    # The prebuilt FFmpeg import libraries the libretro Windows branch names
    # are MSVC archives, which lld cannot link against the MinGW runtime, so
    # FFmpeg is built for MinGW from the tree's own FFmpeg source instead (once
    # per prefix; the configure/make is a no-op when nothing changed) and the
    # branch's FFMPEGINCFLAGS/FFMPEGLDFLAGS point at it. A tree without that
    # submodule keeps the old empty flags: the link then fails on the FFmpeg
    # symbols instead of silently building a core without media decoding.
    local ffprefix="$HOME/.cache/ezcore-work/ffmpeg-win/ppsspp"
    local ffsrc="$SRC_DIR/ppsspp/ffmpeg"
    local ffargs=() ffld="" ffinc=""
    if [ -f "$ffsrc/configure" ] && build_ppsspp_ffmpeg_mingw "$ffsrc" "$ffprefix"; then
      ffinc="-I$ffprefix/include"
      ffld="-L$ffprefix/lib -lavformat -lavcodec -lavutil -lswresample -lswscale"
    fi
    # MinGW's import libraries the libretro win32 branch does not name:
    # version.lib for Common/OSVersion.cpp (the #pragma comment is MSVC-only)
    # and iphlpapi.lib for miniupnpc's adapter discovery. Exported, not a make
    # argument: a command-line LDFLAGS would replace the makefile's own
    # -shared link line, while an environment value is only the starting point
    # the makefile appends to (it is placed after the objects, so the import
    # libraries resolve in order).
    export LDFLAGS="${LDFLAGS:-} -lversion -liphlpapi"
    # zstd's x86-64 Huffman asm is GAS source that the win32 branch of
    # Makefile.common never assembles, but huf_decompress.c still selects the
    # asm loop whenever __GNUC__ and _WIN32 are both defined (clang is GCC-like,
    # MSVC is not): the two loop symbols would stay undefined. Turn the asm
    # path off; zstd falls back to its C loops.
    extra=("CC=$REAL_CC -I$shim -Wno-incompatible-function-pointer-types -DZSTD_DISABLE_ASM"
           "CXX=$REAL_CXX -I$shim -DZSTD_DISABLE_ASM"
           "LD=bash $ROOT/scripts/win-wrappers/cc --cxx"
           "FFMPEGINCFLAGS=$ffinc" "FFMPEGLDFLAGS=$ffld")
  fi
  core_make "$SRC_DIR/ppsspp/libretro" ${extra[@]+"${extra[@]}"}
  out="ppsspp_libretro.$LIB_SUFFIX"
  [ "$PLATFORM" = ios ] && out="ppsspp_libretro_ios.dylib"
  stage portcomp "$SRC_DIR/ppsspp/libretro/$out"
  stage_system_data portcomp "$SRC_DIR/ppsspp/assets" PPSSPP
}

NESBYTE_SHA=0102910c39ad1a62bc3f784466f3f67ca9eae335
build_nesbyte() {
  clone https://github.com/libretro/Mesen.git "$SRC_DIR/Mesen"
  core_reset "$SRC_DIR/Mesen"
  # Pin the checkout: the clone's HEAD moves, the recipe pin does not.
  git -C "$SRC_DIR/Mesen" cat-file -e "$NESBYTE_SHA^{commit}" 2>/dev/null \
    || git -C "$SRC_DIR/Mesen" fetch --depth 1 origin "$NESBYTE_SHA"
  git -C "$SRC_DIR/Mesen" checkout -q --detach "$NESBYTE_SHA"
  # Android ships no C++ runtime of its own: link it statically so the core
  # does not depend on libc++_shared.so, which nothing provides there. In the
  # linker flags, not on the make command line, which would replace the
  # makefile's own $(SHARED).
  local extra=()
  if [ "$PLATFORM" = android ]; then
    export LDFLAGS="${LDFLAGS:-} -static-libstdc++"
    extra=(LDFLAGS="$LDFLAGS")
  fi
  core_make "$SRC_DIR/Mesen/Libretro" ${extra[@]+"${extra[@]}"}
  out="mesen_libretro.$LIB_SUFFIX"
  [ "$PLATFORM" = ios ] && out="mesen_libretro_ios.dylib"
  stage nesbyte "$SRC_DIR/Mesen/Libretro/$out"
}

# The libretro melonDS source is mirrored under several retired names; this
# repository builds from the live upstream and checks out the exact revision
# the shipped core was built from.
DUALSCREEN_SHA=4081e8358e66f1ea11879560be6b813dfeaab75a
build_dualscreen() {
  clone https://github.com/libretro/melonDS.git "$SRC_DIR/melonDS"
  core_reset "$SRC_DIR/melonDS"
  git -C "$SRC_DIR/melonDS" cat-file -e "$DUALSCREEN_SHA^{commit}" 2>/dev/null \
    || git -C "$SRC_DIR/melonDS" fetch --depth 1 origin "$DUALSCREEN_SHA"
  git -C "$SRC_DIR/melonDS" checkout -q --detach "$DUALSCREEN_SHA"
  require_interpreter_ios dualscreen
  local margs=()
  if [ "${EZCORE_WINDOWS_CROSS:-0}" = 1 ]; then
    # melonDS defines FILE as its VFS RFILE type before including C++ headers.
    # libc++'s <list> then reaches MinGW's wchar.h, which declares
    # __acrt_iob_func with whatever FILE means at that point, and the C++
    # stdio.h has already declared it with the real one: a conflicting
    # declaration, not a missing symbol. Including wchar.h first fixes the
    # order, and only the cross build needs it (it is the only one using
    # libc++ and the mingw headers together). It rides on the compiler value,
    # not CXXFLAGS, which a command-line value would replace wholesale.
    margs=("CXX=bash $ROOT/scripts/win-wrappers/cc --cxx -include wchar.h"
           "MELONDS_VERSION=$(sed -n 's/^MELONDS_VERSION *= *"\(.*\)"/\1/p' \
             "$SRC_DIR/melonDS/Makefile.common")")
  elif [ "$PLATFORM" = android ]; then
    # The makefile picks its JIT backend from `uname -m` of the build
    # computer, so an x86_64 host built the x64 JIT against the arm64
    # compiler (and omitted the arm64 JIT sources). ARCH=arm64 selects the
    # aarch64 recompiler; the ARM64XEmitter's cache-flush asm is arm64-only.
    # LIBS= empties the unix branch's -lpthread -lrt (no such NDK libraries;
    # bionic libc covers both) after its -lGL probe, which is skipped for a
    # non-x86 ARCH, and adds a static C++ runtime: Android ships none.
    margs=(ARCH=arm64 LIBS="-static-libstdc++")
  fi
  core_make "$SRC_DIR/melonDS" ${margs[@]+"${margs[@]}"}
  out="melonds_libretro.$LIB_SUFFIX"
  [ "$PLATFORM" = ios ] && out="melonds_libretro_ios.dylib"
  stage dualscreen "$SRC_DIR/melonDS/$out"
}

build_joystick() {
  clone https://github.com/libretro/stella2023.git "$SRC_DIR/stella2023"
  core_reset "$SRC_DIR/stella2023"
  # A numbered snapshot copy carries its index after the file type. The shim
  # passes that whole name to the engine, which reads the final extension to
  # classify the cartridge; drop the index so those copies load like any other
  # file of the same type. Idempotent across incremental rebuilds.
  local patch="$ROOT/patches/joystick/0001-libretro-copy-index.patch"
  if git -C "$SRC_DIR/stella2023" apply --reverse --check "$patch" >/dev/null 2>&1; then
    echo "-- patch already applied: $(basename "$patch")"
  else
    git -C "$SRC_DIR/stella2023" apply "$patch"
  fi
  # Android NDK has no libpthread (pthread lives in bionic libc).
  extra=""
  [ "$PLATFORM" = android ] && extra="PTHREAD_FLAGS="
  # shellcheck disable=SC2086
  core_make "$SRC_DIR/stella2023/src/os/libretro" $extra
  out="stella2023_libretro.$LIB_SUFFIX"
  [ "$PLATFORM" = ios ] && out="stella2023_libretro_ios.dylib"
  stage joystick "$SRC_DIR/stella2023/src/os/libretro/$out"
}

build_cardcon() {
  clone https://github.com/libretro/beetle-pce-fast-libretro.git "$SRC_DIR/beetle-pce"
  core_reset "$SRC_DIR/beetle-pce"
  # SYSTEM_ZLIB=1: vendored zlib-1.2.11 does not compile against the Xcode 27
  # SDK (_stdio.h collision); macOS system zlib is API-compatible.
  # Same posture as beetle-saturn's osx block.
  # Android NDK has no librt (realtime funcs live in bionic libc): satisfy
  # -lrt with a linker-script stub via LIBRARY_PATH. A CLI LDFLAGS wipe is
  # NOT safe here — this makefile accumulates $(fpic) $(SHARED) into
  # LDFLAGS, and wiping it produced an executable link (missing _start).
  extra="SYSTEM_ZLIB=1"
  if [ "${EZCORE_WINDOWS_CROSS:-0}" = 1 ]; then
    # A cross build links against the llvm-mingw sysroot, which has no zlib
    # library or header, so the vendored copy is used as it is on Apple
    # targets. pkg-config describes this Linux host, not the PE target.
    extra=""
  fi
  if [ "$PLATFORM" = android ]; then
    export LIBRARY_PATH="$ROOT/scripts/android-stubs${LIBRARY_PATH:+:$LIBRARY_PATH}"
    # The NDK sysroot has no zlib.pc, so pkg-config returns nothing and the
    # link misses zlib; name it directly (libz.so ships with Android).
    extra="$extra LIBS=-lz"
    # Android ships no C++ runtime of its own: linking it statically keeps
    # the core free of a libc++_shared.so dependency nothing provides. In the
    # linker flags rather than on the make command line, which would replace
    # this makefile's own $(SHARED) (an executable link, missing _start).
    export LDFLAGS="${LDFLAGS:-} -static-libstdc++"
  fi
  # shellcheck disable=SC2086
  core_make "$SRC_DIR/beetle-pce" $extra
  out="mednafen_pce_fast_libretro.$LIB_SUFFIX"
  [ "$PLATFORM" = ios ] && out="mednafen_pce_fast_libretro_ios.dylib"
  stage cardcon "$SRC_DIR/beetle-pce/$out"
}

build_twinsh() {
  clone https://github.com/libretro/beetle-saturn-libretro.git "$SRC_DIR/beetle-saturn"
  core_reset "$SRC_DIR/beetle-saturn"
  # Android ships no C++ runtime of its own: link it statically so the core
  # does not depend on libc++_shared.so, which nothing provides there.
  if [ "$PLATFORM" = android ]; then
    LDFLAGS="${LDFLAGS:-} -static-libstdc++" core_make "$SRC_DIR/beetle-saturn"
  else
    core_make "$SRC_DIR/beetle-saturn"
  fi
  out="mednafen_saturn_libretro.$LIB_SUFFIX"
  [ "$PLATFORM" = ios ] && out="mednafen_saturn_libretro_ios.dylib"
  stage twinsh "$SRC_DIR/beetle-saturn/$out"
}

build_rcp64() {
  clone https://github.com/libretro/mupen64plus-libretro-nx.git "$SRC_DIR/mupen64plus-nx"
  # The software-renderer flags below change which objects exist, and make
  # does not rebuild on a flag change -- so a tree last built with other
  # flags is reset instead of relinked into a core missing Angrylion.
  local flags_mark="$SRC_DIR/mupen64plus-nx/.ezcore-rcp64-flags" flags_want="sw-v1"
  if [ ! -f "$flags_mark" ] || [ "$(cat "$flags_mark")" != "$flags_want" ]; then
    rm -f "$SRC_DIR/mupen64plus-nx/.ezcore-build-ok"
  fi
  core_reset "$SRC_DIR/mupen64plus-nx"
  # AI DMA address masking: upstream stores the 32-bit KSEG1 pointer a game
  # writes into AI_DRAM_ADDR and indexes RDRAM with it, so any game whose
  # audio buffer is at a nonzero offset crashes the core on the first AI
  # interrupt. See patches/rcp64/.
  local patch="$ROOT/patches/rcp64/0001-mask-ai-dma-address.patch"
  if git -C "$SRC_DIR/mupen64plus-nx" apply --reverse --check "$patch" >/dev/null 2>&1; then
    echo "-- patch already applied: $(basename "$patch")"
  else
    git -C "$SRC_DIR/mupen64plus-nx" apply "$patch"
  fi
  # SYSTEM_LIBPNG/ZLIB: vendored libpng hits the TARGET_OS_MAC/fp.h SDK rot
  # and vendored zlib-1.2.11 hits the _stdio.h rot (same as beetle-pce).
  require_interpreter_ios rcp64
  # Software rendering: the core offers the Angrylion RDP as an option, but
  # upstream's Makefile only compiles it (and the LLE RSP it requires) for
  # osx/ios/rpi5 and a few others -- not for unix or windows. Asking a build
  # without it for angrylion dereferences a NULL plugin pointer
  # (plugin_start_gfx) and crashes. With these flags N64 renders on the CPU,
  # with no GL context, which is the only path ezCORE has until P8.
  local sw=()
  case "$PLATFORM" in
    linux|windows) sw=(HAVE_THR_AL=1 HAVE_PARALLEL_RSP=1 LLE=1) ;;
  esac
  # System libraries where the host provides them (Homebrew on macOS, dev
  # packages on Linux). Windows has neither, so the vendored copies are used —
  # SYSTEM_ZLIB=1 would only add an empty pkg-config result and leave zlib.h
  # missing from the GLideN64 translation units.
  # MSYSTEM: upstream only recognises MINGW64/MINGW32 as the 64-bit Windows
  # host. This machine's Git Bash reports UCRT64, so the x64 dynarec block was
  # skipped (empty ASFLAGS: nasm defaulted to raw binary and rejected every
  # external reference). CC/CXX are already set, so the block's ?= defaults
  # do not replace the pinned MinGW compiler.
  local sys=()
  [ "$PLATFORM" = windows ] && export MSYSTEM=MINGW64
  case "$PLATFORM" in
    macos|linux|ios) sys=(SYSTEM_LIBPNG=1 SYSTEM_ZLIB=1) ;;
  esac
  # Android: the makefile's unix branch would detect this x86_64 build
  # computer and pass -msse/-msse2 for the x86 dynarec. ARCH=aarch64 and
  # WITH_DYNAREC=aarch64 select the arm64 recompiler instead (the target
  # Makefile has no android branch for arm64: its `android` block pins the
  # 32-bit ARMv7 gcc). FORCE_GLES3 gives the GLES3 GL loader the Android
  # makefile uses. LDFLAGS replaces the makefile's own link line, so it
  # restates the shared-link flags and links only NDK libraries: no
  # -lpthread (bionic libc covers it), GLESv3 for the GL entry points, and
  # a static C++ runtime because Android ships none of its own.
  local andr=()
  if [ "$PLATFORM" = android ]; then
    andr=(ARCH=aarch64 WITH_DYNAREC=aarch64 FORCE_GLES3=1 STRINGS=llvm-strings
      LDFLAGS="-shared -Wl,--version-script=$SRC_DIR/mupen64plus-nx/libretro/link.T -Wl,--no-undefined -Wl,--warn-common -llog -lEGL -lGLESv3 -static-libstdc++")
  fi
  core_make "$SRC_DIR/mupen64plus-nx" ${sys[@]+"${sys[@]}"} ${sw[@]+"${sw[@]}"} ${andr[@]+"${andr[@]}"}
  echo "$flags_want" > "$flags_mark"
  out="mupen64plus_next_libretro.$LIB_SUFFIX"
  [ "$PLATFORM" = ios ] && out="mupen64plus_next_libretro_ios.dylib"
  stage rcp64 "$SRC_DIR/mupen64plus-nx/$out"
}

build_dreamarc() {
  clone https://github.com/flyinghead/flycast.git "$SRC_DIR/flycast"
  core_reset "$SRC_DIR/flycast"
  (cd "$SRC_DIR/flycast" && git submodule update --init --depth 1 --recursive)
  # Flycast's libretro build has no compile-time JIT switch in its CMake
  # options; the interpreter/JIT choice is a documented runtime setting. The
  # explicit argument records that this iOS bundle must use the interpreter.
  require_interpreter_ios dreamarc "runtime interpreter setting; no JIT flag exposed upstream"
  # Thin arm64 on macOS: upstream defaults to universal (x86_64 slice wasted).
  extra=""
  [ "$PLATFORM" = macos ] && extra="-DCMAKE_OSX_ARCHITECTURES=arm64"
  if [ "$PLATFORM" = android ]; then
    # Without the NDK toolchain file CMake configures a desktop build with
    # the host compiler, and the core fails on a missing desktop GL header.
    # The toolchain file is what defines ANDROID, which selects the GLES
    # sources and the static C++ runtime here.
    rm -rf "$SRC_DIR/flycast/build-$PLATFORM-$ARCH"
    extra="-DCMAKE_TOOLCHAIN_FILE=$ANDROID_NDK_HOME/build/cmake/android.toolchain.cmake -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-24 -DUSE_GLES=ON -DUSE_VULKAN=OFF"
  fi
  if [ "$PLATFORM" = ios ]; then
    # Without CMAKE_SYSTEM_NAME CMake uses the host macOS SDK and produces a
    # MACOS dylib that the App Store rejects.
    export CFLAGS="-DIOS -DHAVE_OPENGLES3"
    export CXXFLAGS="-DIOS -DHAVE_OPENGLES3"
    extra="-DIOS=ON -DUSE_GLES=ON -DUSE_VULKAN=OFF -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=$IOSSDK -DCMAKE_OSX_DEPLOYMENT_TARGET=$IOS_MINOS -DCMAKE_OSX_ARCHITECTURES=arm64"
    rm -rf "$SRC_DIR/flycast/build-$PLATFORM-$ARCH"
  fi
  if [ "$PLATFORM" = windows ]; then
    # CMAKE_SYSTEM_NAME makes the target Windows even on a Linux host (where
    # CMake would otherwise configure a Linux build with the host compiler
    # and its libzip type-size probes). The compiler is named explicitly
    # because this recipe's CC is the shared-link wrapper (`bash <script>`),
    # which CMake cannot use as an executable.
    local cc="$REAL_CC" cxx="$REAL_CXX"
    # CMake needs a Windows path it can stat; only a Windows shell has
    # cygpath at all (a Linux cross build passes the POSIX paths through).
    if command -v cygpath >/dev/null 2>&1; then
      cc="$(cygpath -w "$REAL_CC")"
      cxx="$(cygpath -w "$REAL_CXX")"
    fi
    extra="-DCMAKE_SYSTEM_NAME=Windows -DCMAKE_SYSTEM_PROCESSOR=x86_64 -DCMAKE_C_COMPILER=$cc -DCMAKE_CXX_COMPILER=$cxx"
    if command -v x86_64-w64-mingw32-windres >/dev/null 2>&1; then
      extra="$extra -DCMAKE_RC_COMPILER=x86_64-w64-mingw32-windres"
    fi
    # A fresh configure: a build directory configured for another target
    # keeps its cached compiler and never re-probes.
    rm -rf "$SRC_DIR/flycast/build-$PLATFORM-$ARCH"
    if [ "${EZCORE_WINDOWS_CROSS:-0}" = 1 ]; then
      # The find root is the MinGW sysroot next to the cross compiler, so
      # the probes cannot pick this Linux host's headers and libraries, and
      # pkg-config answers for the target too.
      local mingw_root
      mingw_root="$(cd "$(dirname "$(command -v x86_64-w64-mingw32-gcc)")/.." && pwd)/x86_64-w64-mingw32"
      extra="$extra -DCMAKE_FIND_ROOT_PATH=$mingw_root -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY"
      # OpenMP is dropped: llvm-mingw ships libomp only as a DLL import
      # library, and the core links -static, so -lomp cannot resolve. The
      # win32 link then also loses the -lpthread that flycast adds inside its
      # OpenMP branch, while asio still calls pthread_* (MinGW's winpthreads
      # header is in the sysroot): name it in the trailing standard libraries
      # so it comes after the objects, and -static picks libwinpthread.a.
      extra="$extra -DUSE_OPENMP=OFF -DCMAKE_CXX_STANDARD_LIBRARIES=-lpthread"
      # The core's own link line is a plain CMake shared link, so it does not
      # pass through the win-wrappers/cc that makes every other Windows core
      # -static: without this the DLL imports libc++.dll, libunwind.dll and
      # libwinpthread-1.dll, which nothing ships for Windows. CMake seeds the
      # shared-linker flags from the LDFLAGS environment, and flycast appends
      # -Wl,--no-undefined to that value rather than replacing it.
      export LDFLAGS="${LDFLAGS:-} -static"
      export PKG_CONFIG_LIBDIR="$(mktemp -d)"
      trap 'rm -rf "$PKG_CONFIG_LIBDIR"' EXIT
    fi
  fi
  # shellcheck disable=SC2086
  cmake -S "$SRC_DIR/flycast" -B "$SRC_DIR/flycast/build-$PLATFORM-$ARCH" \
    -G Ninja -DCMAKE_BUILD_TYPE=Release -DLIBRETRO=ON $extra
  cmake --build "$SRC_DIR/flycast/build-$PLATFORM-$ARCH" -j"$JOBS"
  stage dreamarc "$SRC_DIR/flycast/build-$PLATFORM-$ARCH/flycast_libretro.$LIB_SUFFIX"
}

build_pointclick() {
  clone https://github.com/scummvm/scummvm.git "$SRC_DIR/scummvm"
  core_reset "$SRC_DIR/scummvm"
  # Linux libretro build: Makefile.common:344 generates shared_modules.mk by
  # sed-blanking the `-include engines/engines.mk` line, but that line is
  # wrapped in ifeq/endif — the blanking orphans the `endif`, so make fails
  # with "extraneous 'endif'". Drop the wrapper, keep the include: the sed
  # then produces a valid file. Idempotent; restored by core_reset.
  scumm_common="$SRC_DIR/scummvm/Makefile.common"
  if grep -q 'ifeq (,$(filter updatepot,$(MAKECMDGOALS)))' "$scumm_common" 2>/dev/null; then
    python3 - "$scumm_common" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1]); s = p.read_text()
s = s.replace('ifeq (,$(filter updatepot,$(MAKECMDGOALS)))\n-include engines/engines.mk\nendif',
              '-include engines/engines.mk')
p.write_text(s)
PY
  fi
  # configure_engines.sh generates config.h.engines/config.mk.engines with the
  # enabled engine components, but the libretro port does NOT merge the header
  # into its static include/config.h — instead it curates its own -DUSE_* list
  # in backends/platform/libretro/Makefile.common. That list drifted behind
  # config.h.engines: components like sjis and coktel_decoder are enabled on
  # the make side (their .o files build) but never defined for C++, so engine
  # code that uses their classes unconditionally fails with "incomplete type"
  # (e.g. Graphics::FontSJIS in scumm/charset.cpp, Video::CoktelDecoder in
  # gob/videoplayer.cpp). Enable every component from config.h.engines that
  # the curated list omits, the same way the existing ones are enabled.
  # Idempotent; restored by core_reset.
  lrc_common="$SRC_DIR/scummvm/backends/platform/libretro/Makefile.common"
  if grep -q '^USE_FAAD          = 1' "$lrc_common" 2>/dev/null && ! grep -q '^USE_SJIS' "$lrc_common" 2>/dev/null; then
    python3 - "$lrc_common" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1]); s = p.read_text()
anchor = 'USE_FAAD          = 1\n'
assert s.count(anchor) == 1, "unexpected USE_FAAD anchor count"
add = anchor + '''
# ezCORE: components enabled by configure_engines.sh (config.h.engines) but
# missing from the libretro curated -DUSE_* list. Engine code uses their
# classes unconditionally; without these defines the headers gate them out.
USE_SJIS             = 1
USE_COKTEL_DECODER   = 1
USE_HMI_AUDIO        = 1
USE_MACTOOLBOX       = 1
USE_MFC              = 1
USE_MSMPEG4          = 1
USE_QDM2             = 1
USE_SVQ1             = 1
USE_UNIVERSALTRACKER = 1
USE_UNP64            = 1
DEFINES += -DUSE_SJIS -DUSE_COKTEL_DECODER -DUSE_HMI_AUDIO -DUSE_MACTOOLBOX \\
           -DUSE_MFC -DUSE_MSMPEG4 -DUSE_QDM2 -DUSE_SVQ1 \\
           -DUSE_UNIVERSALTRACKER -DUSE_UNP64
'''
p.write_text(s.replace(anchor, add))
PY
  fi
  # USE_SYSTEM_mad=1: vendored libmad ships an extensionless `version` stamp
  # file that hijacks libc++'s <version> header (Xcode 27 libc++ includes it
  # from <limits>). USE_SYSTEM_png=1: vendored libpng hits the
  # TARGET_OS_MAC/fp.h rot (same as mupen64plus-nx). Requires:
  # brew install mad libpng. LIBRARY_PATH/CPATH let the system-lib
  # probes find Homebrew libs on Apple Silicon.
  # Vendored freetype zlib copy skips `typedef unsigned char Byte` on any
  # Apple target (ancient MacTypes assumption), but nothing defines Byte
  # anymore -> hard error under Xcode 27 libc++ on macOS AND iOS. The
  # typedef is identical everywhere (unsigned char), so making it
  # unconditional is safe. Idempotent; restored by core_reset on switches.
  fzconf="$SRC_DIR/scummvm/backends/platform/libretro/deps/libretro-deps/freetype/src/gzip/zconf.h"
  if grep -q '!defined(MACOS) && !defined(TARGET_OS_MAC)' "$fzconf" 2>/dev/null; then
    sed -i.bak 's/#if !defined(MACOS) \&\& !defined(TARGET_OS_MAC)/#if 1 \/* ezCORE: Byte is identical (unsigned char) on all targets *\//' "$fzconf" && rm -f "$fzconf.bak"
  fi
  if [ "$PLATFORM" = macos ]; then
    # DEBUG_ALLOW_DIRTY_SUBMODULES=1: same reason as the mobile branch —
    # their configure_submodules.sh git-reset --hard's any dirty dep at
    # make-parse time, which silently reverted the zconf.h patch above
    # (that's why macOS never got past freetype's gzip).
    LIBRARY_PATH="$(brew --prefix)/lib" CPATH="$(brew --prefix)/include" \
    core_make "$SRC_DIR/scummvm/backends/platform/libretro" \
      USE_SYSTEM_mad=1 USE_SYSTEM_png=1 DEBUG_ALLOW_DIRTY_SUBMODULES=1
  else
    # Xcode 27 SDK rot, two parts (both predate it upstream):
    # 1. The pinned libretro-deps mirror ships deps/.../libmad/VERSION,
    #    which shadows C++20 <version> on case-insensitive filesystems
    #    through the vendored -I path. Unreferenced by the build; remove.
    #    DEBUG_ALLOW_DIRTY_SUBMODULES=1 stops their configure script from
    #    git-reset --hard restoring it mid-build.
    # 2. Vendored libpng tests defined(TARGET_OS_MAC) (true on every Apple
    #    OS) and includes <fp.h> (Mac OS 9 era, gone). Mirror upstream's
    #    scoping to non-iPhone targets. Idempotent; restored by core_reset.
    rm -f "$SRC_DIR/scummvm/backends/platform/libretro/deps/libretro-deps/libmad/version" \
      "$SRC_DIR/scummvm/backends/platform/libretro/deps/libretro-deps/libmad/VERSION"
    pngpriv="$SRC_DIR/scummvm/backends/platform/libretro/deps/libretro-deps/libpng/pngpriv.h"
    if grep -q "defined(TARGET_OS_MAC)" "$pngpriv" 2>/dev/null && ! grep -q "TARGET_OS_IPHONE" "$pngpriv" 2>/dev/null; then
      sed -i.bak 's/defined(TARGET_OS_MAC)/(defined(TARGET_OS_MAC) \&\& !defined(TARGET_OS_IPHONE))/g' "$pngpriv" && rm -f "$pngpriv.bak"
    fi
    # Android ships no C++ runtime of its own: link it statically. The
    # makefile assigns LDFLAGS itself (discarding the environment), so the
    # value goes on the command line and repeats the unix branch's own flags.
    if [ "$PLATFORM" = android ]; then
      core_make "$SRC_DIR/scummvm/backends/platform/libretro" \
        DEBUG_ALLOW_DIRTY_SUBMODULES=1 \
        "LDFLAGS=-shared -Wl,--version-script=$SRC_DIR/scummvm/backends/platform/libretro/link.T -fPIC -static-libstdc++"
    else
      core_make "$SRC_DIR/scummvm/backends/platform/libretro" \
        DEBUG_ALLOW_DIRTY_SUBMODULES=1
    fi
  fi
  out="scummvm_libretro.$LIB_SUFFIX"
  [ "$PLATFORM" = ios ] && out="scummvm_libretro_ios.dylib"
  stage pointclick "$SRC_DIR/scummvm/backends/platform/libretro/$out"
}

build_powercube() {
  clone https://github.com/libretro/dolphin.git "$SRC_DIR/dolphin-libretro"
  core_reset "$SRC_DIR/dolphin-libretro"
  (cd "$SRC_DIR/dolphin-libretro" && git submodule update --init --depth 1 --recursive)
  # Dolphin has no JIT backend on iOS at all (manifest execution.ios is
  # unset); the platform's dynarec is simply not compiled in this build.
  require_interpreter_ios powercube "no JIT backend on iOS"
  # Deployment target 27.0 (macOS only): bundled curl calls pipe2()
  # (27+ SDK API) and the build sets -Werror=unguarded-availability.
  # Artifact requires macOS 27+; revisit with an @available-guarded curl
  # patch for wider distribution.
  extra=""
  [ "$PLATFORM" = macos ] && extra="-DCMAKE_OSX_DEPLOYMENT_TARGET=27.0"
  # iOS: bundled curl detects pipe2 and then trips -Werror on the SDK
  # availability annotation. Downgrade that one warning so the core builds;
  # pipe2 exists on our iOS 15 deployment target.
  if [ "$PLATFORM" = ios ]; then
    # iOS forbids Mach exception ports; Dolphin's sigaction path avoids them.
    export CFLAGS="-Wno-error=unguarded-availability-new -DUSE_SIGACTION_ON_APPLE -DTARGET_OS_IPHONE=1 -march=armv8-a+crc+aes+sha2"
    # With the sigaction path the Mach thread-state macros are unused; skip
    # their definition block so a generic (JIT-less) build does not trip the
    # "Unsupported architecture" error or reference JitArm64 symbols.
    mt="$SRC_DIR/dolphin-libretro/Source/Core/Core/MemTools.cpp"
    python3 - "$mt" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
needle = "#if defined(__APPLE__)\n#include <TargetConditionals.h>"
if needle in s:
    open(p, "w").write(s.replace(needle, "#if defined(__APPLE__) && !defined(USE_SIGACTION_ON_APPLE)\n#include <TargetConditionals.h>", 1))
PY
    export CXXFLAGS="$CFLAGS"
    extra="-DCMAKE_SYSTEM_NAME=iOS -DCMAKE_SYSTEM_PROCESSOR=arm64 -DENABLE_GENERIC=ON -DCMAKE_OSX_SYSROOT=$IOSSDK -DCMAKE_OSX_DEPLOYMENT_TARGET=$IOS_MINOS -DCMAKE_OSX_ARCHITECTURES=arm64"
    # The CURL CMake probe enables pipe2, but the SDK availability annotation
    # is enforced as an error after our warning override. Use plain pipe() on
    # iOS instead, which is available at our deployment target.
    sp="$SRC_DIR/dolphin-libretro/Externals/curl/curl/lib/socketpair.c"
    python3 - "$sp" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
needle = "#ifdef HAVE_PIPE2\n"
if needle in s and "#undef HAVE_PIPE2 /* ezCORE iOS */" not in s:
    open(p, "w").write(s.replace(needle, "#ifdef __APPLE__\n#undef HAVE_PIPE2 /* ezCORE iOS */\n#endif\n" + needle, 1))
PY
    rm -rf "$SRC_DIR/dolphin-libretro/build-$PLATFORM-$ARCH"
  fi
  if [ "$PLATFORM" = android ]; then
    # Without the NDK toolchain file CMake keeps the host's processor, and
    # Dolphin reads that as x86_64: it compiles x86 intrinsics (__m64) that
    # the arm64 compiler rejects. The toolchain file sets
    # CMAKE_SYSTEM_PROCESSOR=aarch64, which selects the ARM64 path.
    rm -rf "$SRC_DIR/dolphin-libretro/build-$PLATFORM-$ARCH"
    # Two upstream headers hold a unique_ptr whose type they only
    # forward-declare (BlobReader in VolumeWad.h, PCAP in
    # DSPCaptureLogger.h); libc++ rejects the destructor instantiation
    # (incomplete type) where the macOS libstdc++ build accepted it. Shim
    # headers earlier on the include path pull in the definition and then
    # the real header with include_next -- generated files in the build
    # tree, not upstream edits. -include cannot be used: it runs in CMake's
    # compiler check, before the project include paths exist. -iquote, not
    # -I: a quoted include searches -iquote dirs before any -I dir, whatever
    # their order on the command line (CMake puts the project includes first).
    local shim="$SRC_DIR/dolphin-libretro/build-$PLATFORM-$ARCH/shim"
    mkdir -p "$shim/DiscIO" "$shim/Core/DSP"
    printf '%s\n' '#pragma once' '#include "DiscIO/Blob.h"' \
      '#include_next "DiscIO/VolumeWad.h"' > "$shim/DiscIO/VolumeWad.h"
    printf '%s\n' '#pragma once' '#include "Common/PcapFile.h"' \
      '#include_next "Core/DSP/DSPCaptureLogger.h"' > "$shim/Core/DSP/DSPCaptureLogger.h"
    extra="-DCMAKE_TOOLCHAIN_FILE=$ANDROID_NDK_HOME/build/cmake/android.toolchain.cmake -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-24 -DCMAKE_SYSTEM_PROCESSOR=aarch64 -DCMAKE_CXX_FLAGS=-iquote$SRC_DIR/dolphin-libretro/build-$PLATFORM-$ARCH/shim"
  fi
  if [ "$PLATFORM" = windows ]; then
    # CMAKE_SYSTEM_NAME makes the target Windows even on a Linux host. The
    # compiler is named explicitly: this recipe's CC is the shared-link
    # wrapper (`bash <script>`), which CMake runs but whose compiler probe
    # leaves CMAKE_SIZEOF_VOID_P empty, and Dolphin then refuses the
    # platform as "x86_64 with -byte pointers".
    local cc="$REAL_CC" cxx="$REAL_CXX"
    # CMake needs a Windows path it can stat; only a Windows shell has
    # cygpath at all (a Linux cross build passes the POSIX paths through).
    if command -v cygpath >/dev/null 2>&1; then
      cc="$(cygpath -w "$REAL_CC")"
      cxx="$(cygpath -w "$REAL_CXX")"
    fi
    extra="-DCMAKE_SYSTEM_NAME=Windows -DCMAKE_SYSTEM_PROCESSOR=x86_64 -DCMAKE_C_COMPILER=$cc -DCMAKE_CXX_COMPILER=$cxx"
    if command -v x86_64-w64-mingw32-windres >/dev/null 2>&1; then
      extra="$extra -DCMAKE_RC_COMPILER=x86_64-w64-mingw32-windres"
    fi
    # A fresh configure: a build directory configured for another target
    # keeps its cached compiler and never re-probes.
    rm -rf "$SRC_DIR/dolphin-libretro/build-$PLATFORM-$ARCH"
    if [ "${EZCORE_WINDOWS_CROSS:-0}" = 1 ]; then
      # The find root is the MinGW sysroot next to the cross compiler, so
      # the probes cannot pick this Linux host's headers and libraries, and
      # pkg-config answers for the target too.
      local mingw_root
      mingw_root="$(cd "$(dirname "$(command -v x86_64-w64-mingw32-gcc)")/.." && pwd)/x86_64-w64-mingw32"
      extra="$extra -DCMAKE_FIND_ROOT_PATH=$mingw_root -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY"
      # The D3D backend (compiled for a Windows target) initialises a
      # D3D11_BOX with expressions of a wider type than its UINT fields;
      # MSVC and GCC accept it, clang makes list narrowing an error by
      # default. Keep the code, downgrade the diagnostic.
      # The MinGW winsock2.h declares its functions __declspec(dllimport), and
      # clang refuses the address of a dllimport function as a constant
      # expression (Dolphin's Socket.cpp stores &WSAGetLastError in a
      # constexpr pointer). MSVC and GCC accept it. An empty
      # WINSOCK_API_LINKAGE keeps the declarations plain, and MinGW's
      # auto-import links the calls anyway (checked by running a probe exe
      # under Wine).
      # -fexceptions is on for every C++ translation unit: the build passes
      # -fno-exceptions globally, but Externals/watcher propagates
      # -fexceptions to whoever links it (common), and clang tags libc++
      # inline symbols differently with exceptions off ([abi:nn...] vs
      # [abi:ne...]), so InputCommon's Common::LoadPNG reference did not
      # match Common's definition (undefined symbol at link). GCC mangles
      # the same either way, which is why only a clang cross build sees it.
      # A compiler launcher appends the flag after all others (a launcher
      # file, not an executable bit: a Windows checkout has none).
      # Through the environment: CMake seeds CMAKE_CXX_FLAGS from CXXFLAGS
      # with the value kept whole, while $extra is word-split and the flags
      # contain a space.
      export CXXFLAGS="${CXXFLAGS:-} -Wno-c++11-narrowing -DWINSOCK_API_LINKAGE="
      extra="$extra -DCMAKE_CXX_COMPILER_LAUNCHER=bash;$ROOT/scripts/win-wrappers/fexceptions"
      export PKG_CONFIG_LIBDIR="$(mktemp -d)"
      trap 'rm -rf "$PKG_CONFIG_LIBDIR"' EXIT
    fi
  fi
  # shellcheck disable=SC2086
  cmake -S "$SRC_DIR/dolphin-libretro" -B "$SRC_DIR/dolphin-libretro/build-$PLATFORM-$ARCH" \
    -G Ninja -DCMAKE_BUILD_TYPE=Release -DLIBRETRO=ON $extra
  cmake --build "$SRC_DIR/dolphin-libretro/build-$PLATFORM-$ARCH" -j"$JOBS"
  out="dolphin_libretro.$LIB_SUFFIX"
  [ "$PLATFORM" = ios ] && out="dolphin_libretro_ios.dylib"
  # The Android build appends upstream's SUFFIX (_android.so).
  [ "$PLATFORM" = android ] && out="dolphin_libretro_android.$LIB_SUFFIX"
  [ -f "$SRC_DIR/dolphin-libretro/build-$PLATFORM-$ARCH/$out" ] || out="dolphin_libretro.$LIB_SUFFIX"
  # A Windows build sets RUNTIME_OUTPUT_DIRECTORY, so the DLL lands in
  # Binaries/ rather than the build root.
  [ -f "$SRC_DIR/dolphin-libretro/build-$PLATFORM-$ARCH/$out" ] || out="Binaries/$out"
  stage powercube "$SRC_DIR/dolphin-libretro/build-$PLATFORM-$ARCH/$out"
  stage_system_data powercube "$SRC_DIR/dolphin-libretro/Data/Sys" dolphin-emu/Sys
}

# LRPS2 — the maintained libretro port of PCSX2. Not in the tier lists: only
# linux-x64 is verified (manifest delivery: download); macOS/Windows have no
# kernel GL context backend yet and Android/iOS need separate packaging.
build_lrps2() {
  clone https://github.com/libretro/ps2.git "$SRC_DIR/lrps2"
  core_reset "$SRC_DIR/lrps2"
  (cd "$SRC_DIR/lrps2" && git submodule update --init --depth 1 --recursive)
  # IS_X86=1: the Makefile infers x86 from `uname -p`, which prints
  # "unknown" on distros that omit processor info (Arch). Without the
  # override the SSE4.1 baseline flags are never applied and GCC rejects
  # PCSX2's intrinsics ("target specific option mismatch" on _mm_min_epu32).
  # The arm64 backend is selected from `uname -m` and is unaffected.
  x86flag="IS_X86=1"
  [ "$PLATFORM" = ios ] && x86flag="IS_X86=0"
  # Android arm64 is the target here, not this x86_64 build computer.
  # arch=aarch64 selects the arm64 recompilers and clears IS_X86 (upstream's
  # own comment: a cross build would otherwise keep the x86 SIMD baseline
  # and pass -msse/-msse4.1 to an aarch64 compiler); IS_X86= must also be
  # emptied on the command line, since a command-line value wins over the
  # makefile's clear. platform=unix-gles picks the GLESv2 GL library, and
  # PTHREAD_FLAGS= drops -lpthread (bionic libc covers it).
  if [ "$PLATFORM" = android ]; then
    x86flag="arch=aarch64 IS_X86="
    MAKE_PLATFORM_OVERRIDE="platform=unix-gles" core_make "$SRC_DIR/lrps2" \
      $x86flag PTHREAD_FLAGS=
  else
    # shellcheck disable=SC2086
    core_make "$SRC_DIR/lrps2" $x86flag
  fi
  out="pcsx2_libretro.$LIB_SUFFIX"
  [ "$PLATFORM" = ios ] && out="pcsx2_libretro_ios.dylib"
  stage lrps2 "$SRC_DIR/lrps2/$out"
}

# DualVU — Play! (jpd002/Play-) ui_libretro, the BIOS-free PS2 path. BSD-2-Clause.
# Pinned commit: the libretro target exists upstream but is not exercised by
# Play!'s own CI; d44bfa1 is the commit this recipe was built and smoke-tested at.
# Play! needs its nested Dependencies submodules (zstd/xxHash/zlib), so the
# recursive submodule init is mandatory. CMake target `play_libretro`.
DUALVU_SHA=d44bfa1814b729d4a3ed3c6c3a945432d5ee5bbe
build_dualvu() {
  clone https://github.com/jpd002/Play-.git "$SRC_DIR/play"
  core_reset "$SRC_DIR/play"
  git -C "$SRC_DIR/play" cat-file -e "$DUALVU_SHA^{commit}" 2>/dev/null \
    || git -C "$SRC_DIR/play" fetch --depth 1 origin "$DUALVU_SHA"
  git -C "$SRC_DIR/play" checkout -q --detach "$DUALVU_SHA"
  (cd "$SRC_DIR/play" && git submodule update --init --depth 1 --recursive)
  # Local fixes (all BSD-2-compatible, see patches/play/): libretro teardown
  # (drain the GS mailbox instead of Release()ing GL objects under the emu
  # thread; let Destroy() tear handlers down in-thread) + an IPU PACK null
  # slot guard, and a direct hex parser in Framework's lexical_cast_ex.h
  # (GCC 16 miscompiles the iostream extraction for "FFFFFFFF", which
  # corrupted restored save-state registers).
  apply_dualvu_patch() { # repo patch
    local repo="$1" patch="$2"
    if git -C "$repo" apply --reverse --check "$patch" >/dev/null 2>&1; then
      echo "-- patch already applied: $(basename "$patch")"
    else
      git -C "$repo" apply "$patch"
    fi
  }
  apply_dualvu_patch "$SRC_DIR/play" "$ROOT/patches/play/0001-libretro-teardown-and-ipu-guard.patch"
  apply_dualvu_patch "$SRC_DIR/play/deps/Framework" "$ROOT/patches/play/0002-framework-hex-parse.patch"
  # Only a MinGW cross build needs this one: Framework's AlignedAlloc.h
  # branches on _MSC_VER for Windows and otherwise takes the POSIX path,
  # whose sysconf(_SC_PAGESIZE) MinGW's unistd.h does not have.
  if [ "$PLATFORM" = windows ]; then
    apply_dualvu_patch "$SRC_DIR/play/deps/Framework" "$ROOT/patches/play/0003-framework-mingw-pagesize.patch"
    apply_dualvu_patch "$SRC_DIR/play" "$ROOT/patches/play/0004-gsh-opengl-ssse3-mingw.patch"
    apply_dualvu_patch "$SRC_DIR/play" "$ROOT/patches/play/0005-fputils-float-h-mingw.patch"
    apply_dualvu_patch "$SRC_DIR/play" "$ROOT/patches/play/0006-volumestream-std-mingw.patch"
    apply_dualvu_patch "$SRC_DIR/play/deps/Framework" "$ROOT/patches/play/0007-framework-wfopen-mingw.patch"
  fi
  # -j2 by default: each PlayCore translation unit is large and the target
  # machine is RAM-bound (the brief pins this). Raise only with RAM free.
  ioscmake=""
  if [ "$PLATFORM" = ios ]; then
    ioscmake="-DTARGET_IOS=ON -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=$IOSSDK -DCMAKE_OSX_DEPLOYMENT_TARGET=$IOS_MINOS -DCMAKE_OSX_ARCHITECTURES=arm64"
    rm -rf "$SRC_DIR/play/build-libretro"
  fi
  if [ "$PLATFORM" = android ]; then
    # The NDK ships no ICU, and Framework's find_package(ICUUC) would
    # otherwise find this build computer's copy (it searches /usr/include)
    # and compile a desktop-only branch. Pointed at the NDK sysroot it is
    # not found, and the source falls back to its no-ICU stub.
    rm -rf "$SRC_DIR/play/build-libretro"
    ioscmake="-DCMAKE_TOOLCHAIN_FILE=$ANDROID_NDK_HOME/build/cmake/android.toolchain.cmake -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-24 -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY"
  fi
  if [ "$PLATFORM" = windows ]; then
    # CMAKE_SYSTEM_NAME makes the target Windows on a Linux host too, and the
    # compilers are named explicitly: this recipe's CC is the shared-link
    # wrapper (`bash <script>`), which CMake can run but cannot probe, so
    # CMAKE_SIZEOF_VOID_P stayed empty and the vendored libzip/zlib type-size
    # checks failed. A fresh configure: a build directory configured for
    # another target keeps its cached compiler.
    rm -rf "$SRC_DIR/play/build-libretro"
    local cc="$REAL_CC" cxx="$REAL_CXX"
    # CMake needs a Windows path it can stat; only a Windows shell has
    # cygpath at all (a Linux cross build passes the POSIX paths through).
    if command -v cygpath >/dev/null 2>&1; then
      cc="$(cygpath -w "$REAL_CC")"
      cxx="$(cygpath -w "$REAL_CXX")"
    fi
    ioscmake="-DCMAKE_SYSTEM_NAME=Windows -DCMAKE_SYSTEM_PROCESSOR=x86_64 -DCMAKE_C_COMPILER=$cc -DCMAKE_CXX_COMPILER=$cxx"
    if command -v x86_64-w64-mingw32-windres >/dev/null 2>&1; then
      ioscmake="$ioscmake -DCMAKE_RC_COMPILER=x86_64-w64-mingw32-windres"
    fi
    if [ "${EZCORE_WINDOWS_CROSS:-0}" = 1 ]; then
      # The find root is the MinGW sysroot next to the cross compiler, so
      # the probes cannot pick this Linux host's headers and libraries
      # (ICU among them), and pkg-config answers for the target too.
      local mingw_root
      mingw_root="$(cd "$(dirname "$(command -v x86_64-w64-mingw32-gcc)")/.." && pwd)/x86_64-w64-mingw32"
      ioscmake="$ioscmake -DCMAKE_FIND_ROOT_PATH=$mingw_root -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY"
      # Framework includes <Windows.h> and <Wincrypt.h> with capitals, which
      # only resolve on a case-insensitive filesystem; the shim directory
      # holds lowercase-including one-liners. winapifamily.h is pre-included:
      # PathUtils.cpp tests WINAPI_FAMILY_ONE_PARTITION before including
      # shlobj.h (the only header that pulls it in here), which works on MSVC
      # because windows.h already defines it. Through the environment:
      # CMake seeds CMAKE_CXX_FLAGS from CXXFLAGS with the value kept whole,
      # while $ioscmake is word-split and the flags contain spaces.
      export CXXFLAGS="${CXXFLAGS:-} -I$(win_case_shim) -include winapifamily.h"
      # Play!'s Dependencies Header.cmake appends MSVC-only /EHsc /MP to
      # CMAKE_CXX_FLAGS whenever the target is Windows, whatever the
      # compiler; the launcher drops them (a launcher file, not an
      # executable bit: a Windows checkout has none).
      ioscmake="$ioscmake -DCMAKE_CXX_COMPILER_LAUNCHER=bash;$ROOT/scripts/win-wrappers/msvc-flags"
      # The flags also reach the link line, which a compiler launcher does
      # not wrap.
      ioscmake="$ioscmake -DCMAKE_CXX_LINKER_LAUNCHER=bash;$ROOT/scripts/win-wrappers/msvc-flags"
      # The core's link line is a plain CMake shared link (not the
      # win-wrappers/cc every make core goes through), so without this the
      # DLL imports libc++.dll and libunwind.dll, which nothing ships for
      # Windows. CMake seeds the linker flags from LDFLAGS.
      export LDFLAGS="${LDFLAGS:-} -static"
      export PKG_CONFIG_LIBDIR="$(mktemp -d)"
      trap 'rm -rf "$PKG_CONFIG_LIBDIR"' EXIT
    fi
  fi
  # shellcheck disable=SC2086
  cmake -S "$SRC_DIR/play" -B "$SRC_DIR/play/build-libretro" \
    -DCMAKE_BUILD_TYPE=Release $ioscmake \
    -DBUILD_LIBRETRO_CORE=ON -DBUILD_PLAY=OFF -DBUILD_TESTS=OFF -DBUILD_PSFPLAYER=OFF
  cmake --build "$SRC_DIR/play/build-libretro" --target play_libretro \
    -j"${DUALVU_JOBS:-2}"
  out="play_libretro.$LIB_SUFFIX"
  [ "$PLATFORM" = ios ] && out="play_libretro_ios.dylib"
  # Upstream suffixes the Android artifact too (CMakeLists SUFFIX rule).
  [ "$PLATFORM" = android ] && out="play_libretro_android.$LIB_SUFFIX"
  stage dualvu "$SRC_DIR/play/build-libretro/Source/ui_libretro/$out"
}

# ---------------- New verified-license cores ----------------
# Each is pinned to the exact upstream commit the artifact was built from.
# Both are pure interpreters with no required firmware:
#   potator  — Unlicense (public domain), Watara Supervision
#   gw       — zlib/libpng, LCD handhelds (upstream: libretro/gw-libretro)
# Product names and system ids in the manifests are ezCORE-invented; the
# upstream project names are recorded as provenance only.

POTATOR_SHA=227c5f6f3ce74d32e9002ce24c1420288559a860
build_potator() {
  clone https://github.com/libretro/potator.git "$SRC_DIR/potator"
  core_reset "$SRC_DIR/potator"
  git -C "$SRC_DIR/potator" cat-file -e "$POTATOR_SHA^{commit}" 2>/dev/null \
    || git -C "$SRC_DIR/potator" fetch --depth 1 origin "$POTATOR_SHA"
  git -C "$SRC_DIR/potator" checkout -q --detach "$POTATOR_SHA"
  core_make "$SRC_DIR/potator/platform/libretro"
  out="potator_libretro.$LIB_SUFFIX"
  [ "$PLATFORM" = ios ] && out="potator_libretro_ios.dylib"
  stage potator "$SRC_DIR/potator/platform/libretro/$out"
}

GW_SHA=91d599b951e7bfe7e040347f58667cba20074adc
build_gw() {
  clone https://github.com/libretro/gw-libretro.git "$SRC_DIR/gw-libretro"
  core_reset "$SRC_DIR/gw-libretro"
  git -C "$SRC_DIR/gw-libretro" cat-file -e "$GW_SHA^{commit}" 2>/dev/null \
    || git -C "$SRC_DIR/gw-libretro" fetch --depth 1 origin "$GW_SHA"
  git -C "$SRC_DIR/gw-libretro" checkout -q --detach "$GW_SHA"
  core_make "$SRC_DIR/gw-libretro"
  # Makefile.libretro sets TARGET_NAME := gw; unix builds emit gw_libretro.so.
  out="gw_libretro.$LIB_SUFFIX"
  [ "$PLATFORM" = ios ] && out="gw_libretro_ios.dylib"
  stage gw "$SRC_DIR/gw-libretro/$out"
}

# Genesis-family cores. Both upstreams build with their own libretro
# makefile on every platform; the Android build uses platform=unix with the
# NDK compiler, like the other make cores.
#
# Product names are ezCORE's own. The upstream project names appear only in
# provenance: never in a product name, because they are someone else's mark.
#
# HexDrive is on hold: its licence obliges a source offer this release does
# not carry, so nothing is built, pinned or shipped for it (see
# cores/hexdrive/manifest.json blocked_reason). The recipe stays here as the
# architecture slot the hold policy records, exactly like the _hold cores.
CLOWNMDEMU_SHA=a4e557c73258e890fd94542d88c6249d8d98ed75
build_hexdrive() {
  hold "HexDrive is on hold: AGPL-3.0-or-later needs a source offer we do not carry (see cores/hexdrive/manifest.json)"
  clone https://github.com/Clownacy/clownmdemu-libretro.git "$SRC_DIR/clownmdemu"
  core_reset "$SRC_DIR/clownmdemu"
  git -C "$SRC_DIR/clownmdemu" cat-file -e "$CLOWNMDEMU_SHA^{commit}" 2>/dev/null \
    || git -C "$SRC_DIR/clownmdemu" fetch --depth 1 origin "$CLOWNMDEMU_SHA"
  git -C "$SRC_DIR/clownmdemu" checkout -q --detach "$CLOWNMDEMU_SHA"
  # The libretro glue is built from the common/ and libretro-common/
  # submodules; a shallow clone has neither until they are checked out.
  git -C "$SRC_DIR/clownmdemu" submodule update --init --recursive --depth 1
  core_make "$SRC_DIR/clownmdemu"
  # The makefile names its output after the upstream project, on every
  # platform; iOS appends _ios to the dylib's name.
  out="clownmdemu_libretro.$LIB_SUFFIX"
  [ "$PLATFORM" = ios ] && out="clownmdemu_libretro_ios.dylib"
  stage hexdrive "$SRC_DIR/clownmdemu/$out"
}

GEARSYSTEM_SHA=68274737200a1a1af361c74a433731edc3bd6dad
build_zigzag() {
  clone https://github.com/drhelius/Gearsystem.git "$SRC_DIR/Gearsystem"
  core_reset "$SRC_DIR/Gearsystem"
  git -C "$SRC_DIR/Gearsystem" cat-file -e "$GEARSYSTEM_SHA^{commit}" 2>/dev/null \
    || git -C "$SRC_DIR/Gearsystem" fetch --depth 1 origin "$GEARSYSTEM_SHA"
  git -C "$SRC_DIR/Gearsystem" checkout -q --detach "$GEARSYSTEM_SHA"
  # Android ships no C++ runtime of its own: linking it statically keeps the
  # core free of a libc++_shared.so dependency nothing provides. The
  # makefile passes LDFLAGS to its C++ link, so the flag goes there rather
  # than on the make command line, which would replace its own link rule.
  [ "$PLATFORM" = android ] && export LDFLAGS="${LDFLAGS:-} -static-libstdc++"
  # The library version is embedded from `git rev-parse --short HEAD`, which
  # makes two builds of one commit differ when the checkout's HEAD moves; the
  # pinned commit is passed instead so the artifact describes the source.
  core_make "$SRC_DIR/Gearsystem/platforms/libretro" \
    GIT_VERSION="\" $GEARSYSTEM_SHA\""
  # The makefile names its output after the upstream project; iOS appends
  # _ios to the dylib's name.
  out="gearsystem_libretro.$LIB_SUFFIX"
  [ "$PLATFORM" = ios ] && out="gearsystem_libretro_ios.dylib"
  stage zigzag "$SRC_DIR/Gearsystem/platforms/libretro/$out"
}

# ---------------- Hold cores: always refuse ----------------
hold() { echo "REFUSED: $1"; exit 4; }
build_citra_hold()  { hold "3DS core is on hold (see cores/citra_hold/manifest.json)"; }
build_switch_hold() { hold "Switch core is on hold (see cores/switch_hold/manifest.json)"; }

TIER1="pocketbit advancebit realmode"

# Platform tiers (docs/MATRIX.md records per-core results).
# Android: dynarec allowed; software + JIT-capable make/cmake cores.
TIER_ANDROID="pocketbit advancebit nesbyte joystick cardcon realmode pointclick"
# iOS: pure-interpreter make cores only. mgba/melonds/JIT-default cores stay
# out until an explicit interpreter flag is verified (manifest rule).
TIER_IOS="pocketbit nesbyte joystick cardcon realmode pointclick"
# Desktop (linux/windows native): everything shippable.
TIER_DESKTOP="pocketbit advancebit nesbyte joystick cardcon twinsh pointclick realmode geometry1 rcp64 dualscreen portcomp dreamarc powercube"

cmd="${1:-}"
case "$PLATFORM" in
  android) android_toolchain ;;
  ios) ios_toolchain ;;
  windows) windows_toolchain ;;
esac
case "$cmd" in
  --fetch-headers) fetch_headers ;;
  --tier1) for c in $TIER1; do "build_${c}"; done ;;
  --tier-android) for c in $TIER_ANDROID; do "build_${c}"; done ;;
  --tier-ios) for c in $TIER_IOS; do "build_${c}"; done ;;
  --tier-desktop) for c in $TIER_DESKTOP; do "build_${c}"; done ;;
  ""|--help|-h) sed -n '2,9p' "$0" ;;
  *) "build_${cmd//-/_}" ;;
esac
