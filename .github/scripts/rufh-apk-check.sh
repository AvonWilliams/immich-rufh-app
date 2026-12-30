#!/usr/bin/env bash
# Checks the mobile-app release APK that will be attached to a GitHub release.
#
# This repository is the mobile app only: it ships no server fork. This script inspects the built artifact, not the
# Gradle configuration. It is run by rufh-release.yml after the APK is built and signed, before the upload, so a
# packaging or signing drift fails the release instead of shipping.
#
# Usage: rufh-apk-check.sh <apk> [expected-version-code] [sha256-file]
# Run from the repository root. The expected values can be overridden for a deliberate release change.
# EXPECTED_ABI=<abi> checks an APK built for one processor type; without it the APK must hold all three.
# EXPECTED_VERSION_NAME=<name> also checks the version the app reports; a release sets it to the tag.

set -euo pipefail

apk=${1:?usage: rufh-apk-check.sh <apk> [version-code] [sha256-file]}
expected_code=${2:-}
sha_file=${3:-}

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
if [[ -z $expected_code ]]; then
  version=$(sed -n 's/^version: *//p' "$repo_root/mobile/pubspec.yaml" | head -1)
  expected_code=${version##*+}
fi
if [[ ! $expected_code =~ ^[0-9]+$ ]]; then
  echo "FAIL: could not determine the expected version code (got '$expected_code')" >&2
  exit 1
fi

min_code=${MIN_VERSION_CODE:-4000099} # first v4 fork build; must remain above the last v37 build 3040399
if (( 10#$expected_code < 10#$min_code )); then
  echo "FAIL: expected version code $expected_code is below the v4 fork floor $min_code" >&2
  exit 1
fi

expected_package=${EXPECTED_PACKAGE:-io.github.avonwilliams.rufh}
expected_label=${EXPECTED_LABEL:-RUFH client for Immich}
expected_cert=${EXPECTED_CERT:-4B0475FF85A383E6F5F339E5BB9B5D67480F763D22527FA4531FCE381AADEB82}
expected_abis=(arm64-v8a armeabi-v7a x86_64)
max_bytes=${MAX_BYTES:-209715200} # 200 MiB; the universal APK is about 187 MiB
if [[ -n ${EXPECTED_ABI:-} ]]; then
  if [[ " ${expected_abis[*]} " != *" $EXPECTED_ABI "* ]]; then
    echo "FAIL: unknown EXPECTED_ABI '$EXPECTED_ABI'" >&2
    exit 1
  fi
  expected_abis=("$EXPECTED_ABI")
  max_bytes=${MAX_BYTES:-94371840} # 90 MiB; the largest single-ABI APK is about 76 MiB
fi
expected_libs=(
  libapp.so
  libflutter.so
  libmaplibre.so
  libnative_core_ffi.so
  libdartjni.so
  libsqlite3.so
  libsqlite3_connection_pool.so
  libdatastore_shared_counter.so
  libandroidx.graphics.path.so
)
forbidden_permissions=(
  android.permission.FOREGROUND_SERVICE_LOCATION
  android.permission.ACCESS_BACKGROUND_LOCATION
  android.permission.READ_MEDIA_AUDIO
)

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

[[ -f $apk ]] || fail "APK not found: $apk"

aapt2=${AAPT2:-}
if [[ -z $aapt2 ]]; then
  aapt2=$(command -v aapt2 || true)
fi
if [[ -z $aapt2 ]]; then
  aapt2=$(find "${ANDROID_HOME:-/opt/android-sdk}" -path '*/build-tools/*/aapt2' -type f 2>/dev/null | sort -V | tail -1)
fi
[[ -n $aapt2 && -x $aapt2 ]] || fail "aapt2 not found; set ANDROID_HOME or AAPT2"

apksigner=${APKSIGNER:-}
if [[ -z $apksigner ]]; then
  apksigner=$(command -v apksigner || true)
fi
if [[ -z $apksigner ]]; then
  apksigner=$(find "${ANDROID_HOME:-/opt/android-sdk}" -path '*/build-tools/*/apksigner' -type f 2>/dev/null | sort -V | tail -1)
fi
[[ -n $apksigner && -x $apksigner ]] || fail "apksigner not found; set ANDROID_HOME or APKSIGNER"

badging=$("$aapt2" dump badging "$apk")
package=$(sed -n "s/^package: name='\([^']*\)'.*/\1/p" <<<"$badging" | head -1)
version_code=$(sed -n "s/^package: .*versionCode='\([0-9]*\)'.*/\1/p" <<<"$badging" | head -1)
version_name=$(sed -n "s/^package: .*versionName='\([^']*\)'.*/\1/p" <<<"$badging" | head -1)
label=$(sed -n "s/^application-label:'\([^']*\)'.*/\1/p" <<<"$badging" | head -1)
native_code=$(sed -n 's/^native-code: //p' <<<"$badging" | head -1)

[[ $package == "$expected_package" ]] || fail "package is '$package', expected '$expected_package'"
[[ $version_code == "$expected_code" ]] || fail "versionCode is '$version_code', expected '$expected_code'"
[[ -z ${EXPECTED_VERSION_NAME:-} || $version_name == "$EXPECTED_VERSION_NAME" ]] || fail "versionName is '$version_name', expected '$EXPECTED_VERSION_NAME'"
[[ $label == "$expected_label" ]] || fail "launcher label is '$label', expected '$expected_label'"
if grep -qx "application-debuggable" <<<"$badging"; then
  fail "APK is debuggable (application-debuggable is set)"
fi
for abi in "${expected_abis[@]}"; do
  [[ $native_code == *"'$abi'"* ]] || fail "ABI '$abi' is missing (native-code: $native_code)"
done

permissions=$("$aapt2" dump permissions "$apk")
for perm in "${forbidden_permissions[@]}"; do
  if grep -Fq "'$perm'" <<<"$permissions"; then
    fail "forbidden permission present in APK: $perm"
  fi
done

manifest_tree=$("$aapt2" dump xmltree "$apk" --file AndroidManifest.xml)
python3 -I -c '
import re
import sys

in_service = False
service_indent = -1
service_name = "<unnamed>"
bad = []

for raw in sys.stdin:
    line = raw.rstrip("\n")
    stripped = line.lstrip(" ")
    indent = len(line) - len(stripped)
    if stripped.startswith("E: "):
        if indent <= service_indent:
            in_service = False
            service_indent = -1
        if stripped.startswith("E: service "):
            in_service = True
            service_indent = indent
            service_name = "<unnamed>"
    elif in_service and stripped.startswith("A: "):
        if "android:name(" in stripped:
            m = re.search(r"\"([^\"]+)\"", stripped)
            if m:
                service_name = m.group(1)
        elif "android:foregroundServiceType(" in stripped:
            m_hex = re.search(r"=(?:\([^)]*\))?(0x[0-9a-fA-F]+)", stripped)
            m_str = re.search(r"\"([^\"]+)\"", stripped)
            has_loc = False
            if m_hex and (int(m_hex.group(1), 16) & 0x00000008):
                has_loc = True
            if m_str and any(p.strip().lower() == "location" for p in m_str.group(1).split("|")):
                has_loc = True
            if has_loc:
                bad.append(f"{service_name} ({stripped.strip()})")

if bad:
    for item in bad:
        print(f"FAIL: location foregroundServiceType on {item}", file=sys.stderr)
    sys.exit(1)
' <<<"$manifest_tree" || fail "location foregroundServiceType present in APK manifest"

cert=$("$apksigner" verify --print-certs "$apk" | sed -n 's/.*certificate SHA-256 digest: *\([0-9A-Fa-f:]*\).*/\1/p' | head -1 | tr -d ':' | tr 'a-f' 'A-F')
[[ $cert == "$expected_cert" ]] || fail "signing certificate is '$cert', expected '$expected_cert'"

entries=$(unzip -Z1 "$apk")
for abi in "${expected_abis[@]}"; do
  for lib in "${expected_libs[@]}"; do
    grep -qx "lib/$abi/$lib" <<<"$entries" || fail "missing lib/$abi/$lib"
  done
  grep -q "^lib/$abi/libcronet\..*\.so$" <<<"$entries" || fail "missing lib/$abi/libcronet.*.so"
done

while read -r abi; do
  [[ " ${expected_abis[*]} " == *" $abi "* ]] || fail "unexpected ABI '$abi' in the APK"
done < <(sed -n 's|^lib/\([^/]*\)/.*|\1|p' <<<"$entries" | sort -u)

size=$(stat -c %s "$apk")
[[ $size -le $max_bytes ]] || fail "APK is $size bytes, over the $max_bytes-byte ceiling"

digest=$(sha256sum "$apk" | cut -d' ' -f1)
if [[ -n $sha_file ]]; then
  [[ -f $sha_file ]] || fail "checksum file not found: $sha_file"
  recorded=$(cut -d' ' -f1 "$sha_file")
  [[ $recorded == "$digest" ]] || fail "checksum file has $recorded, APK is $digest"
fi

echo "APK artifact: package=$package versionCode=$version_code versionName=$version_name label='$label' abis=${expected_abis[*]} size=$size sha256=$digest"
