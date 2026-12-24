#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

# Xcode "Bundle ezCORE cores" build phase (iOS).
#
# Apple rejects standalone Mach-O dylibs inside an app bundle (90171) and only
# accepts framework bundles under the app's Frameworks/ directory (90680).
# Each staged libretro core is therefore wrapped in a minimal .framework there.
# The dylib bytes are copied unchanged; the app hashes the shipped framework at
# startup and uses that as the pin for bundled cores. The runtime ships the
# same way. iOS loads neither unless it is signed with the app's identity, and
# Xcode signs only what its own embed phases copy.
set -euo pipefail

SRC="${SRCROOT}/../native/cores-ios-arm64"
APP="${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}"
FWROOT="$APP/Frameworks"
RUNTIME="${SRCROOT}/../runtime/build-ios/libezcore_runtime.dylib"
if [ ! -d "$SRC" ]; then
  echo "warning: no cores in $SRC: this app cannot play games"
  exit 0
fi
# The archive's install size is a product limit, not a build detail: refuse
# before writing anything when the staged set is over the committed budget.
python3 "${SRCROOT}/../scripts/ios_size_budget.py" "$SRC"
mkdir -p "$FWROOT"
rm -rf "$APP/ezcore-cores"

# frame DIR LIBRARY IDENTIFIER NAME: the Info.plist that makes DIR a framework.
frame() {
  printf '%s\n' \
    '<?xml version="1.0" encoding="UTF-8"?>' \
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
    '<plist version="1.0"><dict>' \
    '<key>CFBundlePackageType</key><string>FMWK</string>' \
    "<key>CFBundleExecutable</key><string>$2</string>" \
    "<key>CFBundleIdentifier</key><string>$3</string>" \
    "<key>CFBundleName</key><string>$4</string>" \
    '<key>CFBundleVersion</key><string>1</string>' \
    '<key>CFBundleShortVersionString</key><string>1.0</string>' \
    '<key>MinimumOSVersion</key><string>15.0</string>' \
    '</dict></plist>' > "$1/Info.plist"
}

# The identity Xcode resolved for this build; empty when signing is off.
sign() {
  [ "${CODE_SIGNING_ALLOWED:-NO}" = YES ] || return 0
  [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ] || return 0
  codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" --timestamp=none "$1"
}

if [ -f "$RUNTIME" ]; then
  fw="$FWROOT/ezcore_runtime.framework"
  mkdir -p "$fw"
  cp "$RUNTIME" "$fw/libezcore_runtime.dylib"
  frame "$fw" libezcore_runtime.dylib app.ezcore.runtime ezcore_runtime
  sign "$fw"
  echo "wrapped the runtime"
else
  echo "warning: no runtime at $RUNTIME: this app cannot play games"
fi

for d in "$SRC"/*/; do
  id="$(basename "$d")"
  so="$(find "$d" -maxdepth 1 -name "${id}_libretro.dylib" -print -quit 2>/dev/null || true)"
  [ -n "$so" ] || continue

  fw="$FWROOT/${id}_libretro.framework"
  mkdir -p "$fw"
  cp "$so" "$fw/${id}_libretro.dylib"
  [ -f "$d/SHA256SUMS" ] && cp "$d/SHA256SUMS" "$fw/"
  if [ -d "$d/system" ]; then
    cp -R "$d/system" "$fw/"
    # Apple treats scripts and executable files inside the app bundle as code
    # that must be signed. Core system data is data only: drop scripts and
    # clear executable bits before the framework is signed.
    find "$fw/system" -type f \( -name '*.py' -o -name '*.sh' -o -name '*.bat' \
      -o -name '*.cmd' -o -name '*.exe' -o -name '*.js' \) -delete
    find "$fw/system" -type f -exec chmod a-x {} +
  fi

  frame "$fw" "${id}_libretro.dylib" "app.ezcore.core.${id}" "$id"
  sign "$fw"
  echo "wrapped $id"
done

echo "wrapped $(find "$FWROOT" -name '*_libretro.dylib' | wc -l | tr -d ' ') cores"
