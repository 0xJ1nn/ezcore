#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

# Behavioural suite for the macOS signing stage of scripts/release.sh, run
# with stub tools so no Mac, Xcode or Apple identity is needed.
#
# The script runs for real up to the signing stage: flutter, the data gates,
# the runtime build and the core pin check are stubbed, and codesign, ditto
# and xcrun record what they were asked to do. Each case asserts one property
# a player would feel: signing order, entitlements on the right files, a pin
# that follows the signed bytes, a stop on failure, a secret that never
# reaches the output.
#
# Usage: test/release_macos_sign_test.sh [path to release.sh]
set -uo pipefail

SCRIPT="${1:-scripts/release.sh}"
ROOT="$(cd "$(dirname "$SCRIPT")/.." && pwd)"
SCRIPT="$(cd "$(dirname "$SCRIPT")" && pwd)/$(basename "$SCRIPT")"
REAL_PYTHON="$(python3 -c 'import sys; print(sys.executable)')"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# macOS has no sha256sum before version 15.
sha256() { "$REAL_PYTHON" -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$1"; }

pass=0
fail=0
ok()  { printf '  ok   %s\n' "$1"; pass=$((pass+1)); }
bad() { printf '  FAIL %s\n     %s\n' "$1" "${2:-}"; fail=$((fail+1)); }

# ---- a fake repository and its stubs -------------------------------------
new_fixture() { # <name> -> prints the fixture path
  local d="$WORK/$1"
  rm -rf "$d"
  mkdir -p "$d/scripts" "$d/macos/Runner" "$d/bin" "$d/native/cores" \
    "$d/runtime/build-macos" "$d/log"
  cp "$SCRIPT" "$d/scripts/release.sh"
  cp "$(dirname "$SCRIPT")/sign_macos.sh" "$d/scripts/sign_macos.sh" 2>/dev/null || true
  cp "$ROOT/macos/Runner/Release.entitlements" "$d/macos/Runner/"
  cp "$ROOT/macos/Runner/CoreHost.entitlements" "$d/macos/Runner/"
  printf 'version: 9.9.9+1\n' > "$d/pubspec.yaml"
  # The data gates check the repository, not signing. `python3 -` is the
  # script's own inline helper (bundled ids, catalog re-pin), so it runs.
  cat > "$d/bin/python3" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = "-" ]; then exec "$REAL_PYTHON" "\$@"; fi
printf '%s\n' "\$*" >> "\$STUB_LOG/python"
case "\$1" in
  *build_catalog.py) cp "\$PWD/cores/catalog.source.json" "\$PWD/cores/catalog.json" ;;
esac
exit 0
SH
  : > "$d/CHANGELOG.md"

  local id
  for id in advancebit nesbyte; do
    mkdir -p "$d/native/cores/$id" "$d/cores/$id"
    printf 'unsigned %s bytes\n' "$id" > "$d/native/cores/$id/${id}_libretro.dylib"
    printf '{"id":"%s","name":"%s","version":"1.0","license":"GPL-3.0",' "$id" "$id" > "$d/cores/$id/manifest.json"
    printf '"systems":["test"],"delivery":{"macos":"bundled"},"execution":{"macos":"%s"},' \
      "$([ "$id" = advancebit ] && echo dynarec || echo interpreter)" >> "$d/cores/$id/manifest.json"
    printf '"artifacts":{"macos-arm64":"%064d"}}\n' 0 >> "$d/cores/$id/manifest.json"
  done
  # The stubbed build_catalog.py copies this to cores/catalog.json, the way
  # the real generator writes the merged catalog the bundle carries.
  python3 - "$d" <<'PY'
import json, sys
d = sys.argv[1]
catalog = {i: {"id": i, "artifacts": {"macos-arm64": "0" * 64}}
           for i in ("advancebit", "nesbyte")}
json.dump(catalog, open(f"{d}/cores/catalog.source.json", "w"), indent=2, sort_keys=True)
PY
  printf 'runtime bytes\n' > "$d/runtime/build-macos/libezcore_runtime.dylib"
  printf 'helper bytes\n'  > "$d/runtime/build-macos/ezcore_core_host"

  # The built app, shaped like Flutter's Release output.
  local app="$d/build/macos/Build/Products/Release/ezCORE.app"
  mkdir -p "$app/Contents/MacOS" \
    "$app/Contents/Frameworks/App.framework/Resources/flutter_assets/cores"
  printf 'app binary\n' > "$app/Contents/MacOS/ezCORE"
  printf 'framework binary\n' > "$app/Contents/Frameworks/App.framework/App"
  local other
  for other in FlutterMacOS desktop_drop; do
    mkdir -p "$app/Contents/Frameworks/$other.framework"
    printf 'framework binary\n' > "$app/Contents/Frameworks/$other.framework/$other"
  done
  printf '{"advancebit":{"id":"advancebit","artifacts":{"macos-arm64":"%064d"}},"nesbyte":{"id":"nesbyte","artifacts":{"macos-arm64":"%064d"}}}\n' 0 0 \
    > "$app/Contents/Frameworks/App.framework/Resources/flutter_assets/cores/catalog.json"

  # Stub codesign: records the call and "signs" by appending a marker, so a
  # later --verify sees whether the bytes it covers are still the signed ones.
  # A path listed in log/broken-sign (or broken-verify) fails that call.
  cat > "$d/bin/codesign" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG/codesign"
args=("$@")
path="${args[${#args[@]}-1]}"
target=""
for ((i = 0; i < ${#args[@]}; i++)); do
  [ "${args[i]}" = "--entitlements" ] && target="${args[i+1]}"
done
# A bundle is signed through its main binary, as codesign does.
if [ -d "$path" ]; then
  case "$path" in
    *.app) bin="$path/Contents/MacOS/$(basename "$path" .app)" ;;
    *.framework) bin="$path/$(basename "$path" .framework)" ;;
    *) echo "codesign: $path: bundle kind unknown" >&2; exit 1 ;;
  esac
else
  bin="$path"
fi
case " $* " in
  *" --verify "*)
    [ -f "$STUB_LOG/broken-verify" ] && grep -qxF "$path" "$STUB_LOG/broken-verify" && {
      echo "codesign: $path: invalid signature" >&2; exit 1; }
    sig="$(sed -n 's/^signed //p' "$bin" 2>/dev/null)"
    [ "$sig" = "$(grep -v '^signed ' "$bin" 2>/dev/null | cksum | cut -d' ' -f1)" ] || {
      echo "codesign: $path: code object is not signed" >&2; exit 1; }
    ;;
  *)
    [ -f "$STUB_LOG/broken-sign" ] && grep -qxF "$path" "$STUB_LOG/broken-sign" && {
      echo "codesign: $path: unable to sign" >&2; exit 1; }
    [ -f "$bin" ] || { echo "codesign: $path: no such file" >&2; exit 1; }
    grep -v '^signed ' "$bin" > "$bin.tmp" && mv "$bin.tmp" "$bin"
    printf 'signed %s\n' "$(cksum < "$bin" | cut -d' ' -f1)" >> "$bin"
    [ -n "$target" ] && cp "$target" "$path.entitlements"
    ;;
esac
exit 0
SH
  # Stub ditto (records the archive step), xcrun (notarytool/stapler) and
  # flutter (the app fixture stands for its build output).
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "$STUB_LOG/ditto"\nexit 0\n' > "$d/bin/ditto"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "$STUB_LOG/xcrun"\nexit 0\n' > "$d/bin/xcrun"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "$STUB_LOG/flutter"\nexit 0\n' > "$d/bin/flutter"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$d/scripts/build_runtime.sh"
  chmod +x "$d/scripts/build_runtime.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$d/scripts/banned_content_scan.sh"
  chmod +x "$d/bin"/*
  printf '%s\n' "$d"
}

# Runs the script with the stubs first on PATH, from the fixture root (the
# script calls scripts/build_runtime.sh relatively). Extra arguments are
# VAR=value pairs for env. Output in $out, status in $rc.
run() { # <fixture> [VAR=value...]
  local d="$1"; shift
  out="$(cd "$d" && env -i HOME="$HOME" PATH="$d/bin:$PATH" STUB_LOG="$d/log" \
    REAL_PYTHON="$REAL_PYTHON" "$@" \
    bash "$d/scripts/release.sh" macos --out "$d/dist" 2>&1)"
  rc=$?
}

APP_OF() { printf '%s/build/macos/Build/Products/Release/ezCORE.app' "$1"; }

echo "== a signed macOS release signs inside-out and keeps its grants =="
d="$(new_fixture happy)"
run "$d"
[ "$rc" -eq 0 ] && ok "the script completes" \
  || bad "script exits 0" "rc=$rc output=$(printf '%s' "$out" | tr '\n' ' ' | tail -c 900)"
printf '%s' "$out" | grep -q '^OK:' && ok "it reports the output folder" || bad "OK summary" "$out"

sign_lines="$(grep -v -- '--verify' "$d/log/codesign")"
app_line="$(printf '%s\n' "$sign_lines" | grep -n 'ezCORE.app$' | cut -d: -f1)"
if [ -n "$app_line" ] && [ "$(printf '%s\n' "$sign_lines" | grep -c 'ezCORE.app$')" = 1 ]; then
  ok "the app is signed exactly once"
else
  bad "app signed once" "$(printf '%s' "$sign_lines" | tr '\n' ' ')"
fi
for nested in advancebit_libretro.dylib nesbyte_libretro.dylib ezcore_core_host \
  libezcore_runtime.dylib App.framework FlutterMacOS.framework desktop_drop.framework; do
  n="$(printf '%s\n' "$sign_lines" | grep -n "$nested" | head -1 | cut -d: -f1)"
  if [ -n "$n" ] && [ -n "$app_line" ] && [ "$n" -lt "$app_line" ]; then
    ok "$nested is signed before the app"
  else
    bad "$nested signed before the app" "line=$n app=$app_line"
  fi
done
printf '%s\n' "$sign_lines" | grep -q -- '--deep' && bad "no --deep" "used" || ok "no --deep"
printf '%s\n' "$sign_lines" | grep -q -- '--options runtime' \
  && bad "ad-hoc signing cannot use the hardened runtime" "used" \
  || ok "ad-hoc signing leaves the hardened runtime off (no team to validate against)"
printf '%s\n' "$sign_lines" | grep -q -- '--timestamp' \
  && bad "ad-hoc signing needs no timestamp" "used" || ok "ad-hoc signing skips --timestamp"
[ -f "$(APP_OF "$d")/Contents/Frameworks/ezcore_core_host" ] \
  && ok "the core helper is in the bundle" || bad "core helper copied" "absent"

echo
echo "== entitlements land on the app and the helper, nowhere else =="
grep -q 'ezCORE.app$' "$d/log/codesign" && \
  [ "$(grep 'ezCORE.app$' "$d/log/codesign" | grep -c 'Release.entitlements')" = 1 ] \
  && ok "the app is signed with Release.entitlements" || bad "app entitlements" "not exactly once"
[ "$(grep 'ezcore_core_host' "$d/log/codesign" | grep -c 'CoreHost.entitlements')" = 1 ] \
  && ok "the helper is signed with CoreHost.entitlements" || bad "helper entitlements" "not exactly once"
[ "$(grep -v 'ezCORE.app$' "$d/log/codesign" | grep -v 'ezcore_core_host' | grep -c -- '--entitlements')" = 0 ] \
  && ok "cores and runtime carry no entitlements" || bad "nested entitlements" "some core has one"
grep -q 'allow-jit' "$d/macos/Runner/Release.entitlements" \
  && ok "the release grants the JIT a recompiler core needs" || bad "JIT entitlement" "missing"
grep -rq 'disable-library-validation' "$d/macos/Runner/" \
  && bad "no disable-library-validation" "granted" || ok "no disable-library-validation"
grep -q 'user-selected.read-write' "$d/macos/Runner/Release.entitlements" \
  && ok "a picked location is writable (cheat export writes there)" || bad "read-write grant" "read-only"
host_ent="$(cat "$(APP_OF "$d")/Contents/Frameworks/ezcore_core_host.entitlements" 2>/dev/null || true)"
if printf '%s' "$host_ent" | grep -q 'inherit' && printf '%s' "$host_ent" | grep -q 'app-sandbox' \
    && printf '%s' "$host_ent" | grep -q '<key>com.apple.security.cs.allow-jit</key>' \
    && [ "$(printf '%s' "$host_ent" | grep -c '<key>')" = 3 ]; then
  ok "the helper gets app-sandbox, inherit and the JIT grant, no more"
else
  bad "helper entitlements content" "$host_ent"
fi

echo
echo "== the pin follows the signed core, and a changed core is refused =="
cat="/$(APP_OF "$d")/Contents/Frameworks/App.framework/Resources/flutter_assets/cores/catalog.json"
pin="$(python3 - "${cat#/}" <<'PY'
import json, sys
print(json.load(open(sys.argv[1]))["advancebit"]["artifacts"]["macos-arm64"])
PY
)"
lib="$(APP_OF "$d")/Contents/Resources/ezcore/cores/advancebit/advancebit_libretro.dylib"
real="$(sha256 "$lib")"
[ "$pin" = "$real" ] && ok "the catalog pin is the signed library's hash" \
  || bad "catalog pin" "catalog=$pin signed=$real"
printf 'tampered\n' >> "$lib"
[ "$pin" != "$(sha256 "$lib")" ] \
  && ok "a core changed after signing no longer matches its pin" || bad "tamper detection" "pin still matches"

echo
echo "== a failed signature stops the release before the app is sealed =="
d="$(new_fixture broken-sign)"
printf '%s\n' "$(APP_OF "$d")/Contents/Resources/ezcore/cores/advancebit/advancebit_libretro.dylib" \
  > "$d/log/broken-sign"
run "$d"
[ "$rc" -ne 0 ] && ok "a failing codesign exits non-zero" || bad "stop on failure" "rc=0"
grep -q 'ezCORE.app$' "$d/log/codesign" && bad "stops before the app" "app was signed" \
  || ok "the app is never sealed over a failed nested signature"
[ -f "$d/log/ditto" ] && bad "no artifact on failure" "archive step ran" || ok "no artifact on failure"

echo
echo "== a failed verification stops the release =="
d="$(new_fixture broken-verify)"
printf '%s\n' "$(APP_OF "$d")" > "$d/log/broken-verify"
run "$d"
[ "$rc" -ne 0 ] && ok "a failing codesign --verify exits non-zero" || bad "verify failure" "rc=0"
printf '%s' "$out" | grep -q 'codesign: .*ezCORE.app: invalid signature' \
  && ok "the verify failure is reported, not hidden" || bad "verify report" "$out"

echo
echo "== notarisation is opt-in and never prints its secret =="
d="$(new_fixture notary)"
run "$d"
[ -f "$d/log/xcrun" ] && bad "no notarisation by default" "$(cat "$d/log/xcrun")" \
  || ok "no notarisation without its variables"
d="$(new_fixture notary-on)"
run "$d" EZCORE_CODESIGN_IDENTITY="Developer ID Application: Test (T1)" \
  EZCORE_NOTARY_PROFILE="ezcore-notary"
grep -q 'notarytool submit .*--wait.*ezcore-notary' "$d/log/xcrun" \
  && grep -q 'stapler staple' "$d/log/xcrun" \
  && ok "notarytool submit --wait, then stapler staple" \
  || bad "notarisation steps" "$(cat "$d/log/xcrun" 2>/dev/null)"
grep -q -- '--options runtime' "$d/log/codesign" && grep -q -- '--timestamp' "$d/log/codesign" \
  && ok "a real identity signs with the hardened runtime and a timestamp" || bad "hardened identity" "missing"
SECRET='hunter2-not-a-real-secret'
run "$d" EZCORE_CODESIGN_IDENTITY="Developer ID Application: Test (T1)" \
  EZCORE_NOTARY_APPLE_ID="dev@example.invalid" EZCORE_NOTARY_TEAM_ID="T1" \
  EZCORE_NOTARY_PASSWORD="$SECRET"
printf '%s' "$out" | grep -qF "$SECRET" \
  && bad "the notary password stays out of the output" "printed" \
  || ok "the notary password never appears in the output"

echo
echo "== standalone scripts/sign_macos.sh signs, notarises and guards bad inputs =="
SIGN_SCRIPT="$(dirname "$SCRIPT")/sign_macos.sh"
[ -x "$SIGN_SCRIPT" ] && ok "scripts/sign_macos.sh exists and is executable" \
  || bad "scripts/sign_macos.sh executable" "missing or not executable: $SIGN_SCRIPT"

d="$(new_fixture standalone)"
app="$(APP_OF "$d")"
cp "$d/runtime/build-macos/libezcore_runtime.dylib" "$app/Contents/Frameworks/"
cp "$d/runtime/build-macos/ezcore_core_host" "$app/Contents/Frameworks/"
mkdir -p "$app/Contents/Resources/ezcore/cores"
cp -R "$d/native/cores/advancebit" "$app/Contents/Resources/ezcore/cores/"
cp -R "$d/native/cores/nesbyte" "$app/Contents/Resources/ezcore/cores/"
mkdir -p "$d/dist"
out="$(cd "$d" && env -i HOME="$HOME" PATH="$d/bin:$PATH" STUB_LOG="$d/log" \
  REAL_PYTHON="$REAL_PYTHON" \
  EZCORE_CODESIGN_IDENTITY="Developer ID Application: Test (T1)" \
  EZCORE_NOTARY_PROFILE="ezcore-notary" \
  bash "$d/scripts/sign_macos.sh" "$app" --zip "$d/dist/signed.zip" 2>&1)"
rc=$?
[ "$rc" -eq 0 ] && ok "standalone sign_macos.sh succeeds on an assembled app" \
  || bad "standalone sign_macos.sh" "rc=$rc output=$(printf '%s' "$out" | tr '\n' ' ' | tail -c 600)"
grep -q 'notarytool submit .*--wait.*ezcore-notary' "$d/log/xcrun" 2>/dev/null \
  && grep -q 'stapler staple' "$d/log/xcrun" 2>/dev/null \
  && ok "standalone sign_macos.sh submits to notarytool and staples" \
  || bad "standalone notarisation" "$(cat "$d/log/xcrun" 2>/dev/null)"
grep -q 'signed.zip' "$d/log/ditto" 2>/dev/null \
  && ok "standalone sign_macos.sh writes the requested zip archive" \
  || bad "standalone zip" "$(cat "$d/log/ditto" 2>/dev/null)"

rm -f "$d/log/ditto" "$d/log/xcrun"
out="$(cd "$d" && env -i HOME="$HOME" PATH="$d/bin:$PATH" STUB_LOG="$d/log" \
  REAL_PYTHON="$REAL_PYTHON" \
  EZCORE_CODESIGN_IDENTITY="Developer ID Application: Test (T1)" \
  EZCORE_NOTARY_PROFILE="ezcore-notary" \
  bash "$d/scripts/sign_macos.sh" "$app" --zip dist/relative-signed.zip 2>&1)"
rc=$?
[ "$rc" -eq 0 ] \
  && grep -qF "$d/dist/relative-signed.zip" "$d/log/ditto" 2>/dev/null \
  && grep -qF "$d/dist/relative-signed.zip" "$d/log/xcrun" 2>/dev/null \
  && ok "standalone sign_macos.sh resolves relative --zip against caller cwd" \
  || bad "standalone relative zip" "rc=$rc ditto=$(cat "$d/log/ditto" 2>/dev/null) xcrun=$(cat "$d/log/xcrun" 2>/dev/null)"

out="$(cd "$d" && env -i HOME="$HOME" PATH="$d/bin:$PATH" STUB_LOG="$d/log" \
  REAL_PYTHON="$REAL_PYTHON" \
  EZCORE_NOTARY_PROFILE="ezcore-notary" \
  bash "$d/scripts/sign_macos.sh" "$app" 2>&1)"
rc=$?
[ "$rc" -ne 0 ] && ok "sign_macos.sh refuses notarisation with an ad-hoc identity" \
  || bad "refuse ad-hoc notary" "rc=0"

out="$(cd "$d" && env -i HOME="$HOME" PATH="$d/bin:$PATH" STUB_LOG="$d/log" \
  REAL_PYTHON="$REAL_PYTHON" \
  bash "$d/scripts/sign_macos.sh" "$d/does-not-exist.app" 2>&1)"
rc=$?
[ "$rc" -ne 0 ] && ok "sign_macos.sh refuses a missing app bundle" \
  || bad "refuse missing app" "rc=0"

echo
printf 'passed=%s failed=%s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
