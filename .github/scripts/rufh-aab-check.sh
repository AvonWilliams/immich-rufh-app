#!/usr/bin/env bash
# Checks the Android App Bundle (.aab) of the mobile app before a Play Store upload.
#
# This repository is the mobile app only: it ships no server fork. This script inspects the built artifact, not the
# Gradle configuration. It validates the bundle structure, native libraries, 16 KB ELF alignment, size, checksum and
# (when bundletool is available) the merged manifest, so packaging drift fails instead of reaching the store.
#
# Usage: rufh-aab-check.sh <aab> [sha256-file]
# Run from the repository root. The expected values can be overridden through the environment.
# EXPECTED_VERSION_NAME=<name> also checks the version the app reports; a release sets it to the tag.

set -euo pipefail

aab=${1:?usage: rufh-aab-check.sh <aab> [sha256-file]}
sha_file=${2:-}

expected_package=${EXPECTED_PACKAGE:-io.github.avonwilliams.rufh}
expected_code=${EXPECTED_VERSION_CODE:-}
expected_name=${EXPECTED_VERSION_NAME:-}
min_code=${MIN_VERSION_CODE:-4000099}
max_bytes=${MAX_SIZE_BYTES:-209715200}
expected_abis=(arm64-v8a armeabi-v7a x86_64)
required_libs=(
  libapp.so
  libflutter.so
  libnative_core_ffi.so
  libmaplibre.so
  libsqlite3.so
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

[[ -z $expected_code || $expected_code =~ ^[0-9]+$ ]] || fail "EXPECTED_VERSION_CODE is not a number: '$expected_code'"
[[ $min_code =~ ^[0-9]+$ ]] || fail "MIN_VERSION_CODE is not a number: '$min_code'"
[[ $max_bytes =~ ^[0-9]+$ ]] || fail "MAX_SIZE_BYTES is not a number: '$max_bytes'"
[[ -n $expected_package ]] || fail "EXPECTED_PACKAGE is empty"
[[ -f $aab ]] || fail "AAB not found: $aab"

command -v unzip >/dev/null 2>&1 || fail "unzip not found"
command -v python3 >/dev/null 2>&1 || fail "python3 not found"

entries=$(unzip -Z1 "$aab" 2>/dev/null) || fail "not a valid ZIP/AAB: $aab"
unzip -tqq "$aab" >/dev/null 2>&1 || fail "corrupt ZIP/AAB: $aab"

for entry in base/manifest/AndroidManifest.xml BundleConfig.pb base/dex/classes.dex; do
  grep -Fxq "$entry" <<<"$entries" || fail "missing $entry"
done

for abi in "${expected_abis[@]}"; do
  for lib in "${required_libs[@]}"; do
    grep -Fxq "base/lib/$abi/$lib" <<<"$entries" || fail "missing base/lib/$abi/$lib"
  done
  grep -q "^base/lib/$abi/libcronet\..*\.so$" <<<"$entries" || fail "missing base/lib/$abi/libcronet.*.so"
done

python3 -I - "$aab" <<'PY'
import struct
import sys
import zipfile

aab = sys.argv[1]
minimum_align = 16384
errors = []
checked = 0

with zipfile.ZipFile(aab) as bundle:
    libs = sorted(
        name
        for name in bundle.namelist()
        if (name.startswith("base/lib/arm64-v8a/") or name.startswith("base/lib/x86_64/")) and name.endswith(".so")
    )
    if not libs:
        errors.append("no 64-bit (arm64-v8a / x86_64) *.so entries found")
    for name in libs:
        checked += 1
        data = bundle.read(name)
        if len(data) < 64 or data[:4] != b"\x7fELF":
            errors.append(f"{name}: not an ELF file")
            continue
        if data[4] != 2 or data[5] != 1:
            errors.append(f"{name}: expected a 64-bit little-endian ELF")
            continue
        phoff = struct.unpack_from("<Q", data, 32)[0]
        phentsize, phnum = struct.unpack_from("<HH", data, 54)
        if phentsize < 56:
            errors.append(f"{name}: invalid program header size {phentsize}")
            continue
        loads = 0
        for index in range(phnum):
            offset = phoff + index * phentsize
            if offset + 56 > len(data):
                errors.append(f"{name}: truncated program header table")
                break
            p_type = struct.unpack_from("<I", data, offset)[0]
            p_align = struct.unpack_from("<Q", data, offset + 48)[0]
            if p_type == 1:
                loads += 1
                if p_align < minimum_align:
                    errors.append(f"{name}: PT_LOAD segment {index} has p_align {p_align}, below {minimum_align}")
        if loads == 0:
            errors.append(f"{name}: no PT_LOAD segments found")

if errors:
    for error in errors:
        print(f"FAIL: {error}", file=sys.stderr)
    sys.exit(1)
print(f"16 KB alignment verified on {checked} 64-bit library(ies)")
PY

size=$(stat -c %s "$aab")
(( 10#$size <= 10#$max_bytes )) || fail "AAB is $size bytes, over the $max_bytes-byte ceiling"

digest=$(sha256sum "$aab" | cut -d' ' -f1)
if [[ -z $sha_file && -f "$aab.sha256" ]]; then
  sha_file="$aab.sha256"
fi
if [[ -n $sha_file ]]; then
  [[ -f $sha_file ]] || fail "checksum file not found: $sha_file"
  recorded=$(cut -d' ' -f1 "$sha_file")
  [[ $recorded == "$digest" ]] || fail "checksum file has $recorded, AAB is $digest"
fi

bundletool=()
if [[ -n ${BUNDLETOOL_JAR:-} ]]; then
  [[ -f $BUNDLETOOL_JAR ]] || fail "bundletool jar not found: $BUNDLETOOL_JAR"
  command -v java >/dev/null 2>&1 || fail "java not found; required to run BUNDLETOOL_JAR"
  bundletool=(java -jar "$BUNDLETOOL_JAR")
elif command -v bundletool >/dev/null 2>&1; then
  bundletool=(bundletool)
fi

manifest_summary="manifest check skipped (bundletool not available)"
if (( ${#bundletool[@]} > 0 )); then
  manifest_file=$(mktemp)
  trap 'rm -f "$manifest_file"' EXIT
  "${bundletool[@]}" dump manifest --bundle="$aab" >"$manifest_file" || fail "bundletool dump manifest failed"
  manifest_summary=$(python3 -I - "$manifest_file" "$expected_package" "$expected_code" "$min_code" "$expected_name" "${forbidden_permissions[@]}" <<'PY'
import sys
import xml.etree.ElementTree as ET

path = sys.argv[1]
expected_package = sys.argv[2]
expected_code = sys.argv[3]
min_code = int(sys.argv[4])
expected_name = sys.argv[5]
forbidden = set(sys.argv[6:])

android = "{http://schemas.android.com/apk/res/android}"


def attr(node, name):
    value = node.get(android + name)
    if value is not None:
        return value
    return node.get(name)


def local_name(tag):
    if not isinstance(tag, str):
        return ""
    return tag.rsplit("}", 1)[-1]


def has_location_fgs_type(value):
    if not value:
        return False
    for part in value.split("|"):
        token = part.strip().lower()
        if token == "location":
            return True
        try:
            if int(token, 0) & 0x00000008:
                return True
        except ValueError:
            pass
    return False


root = ET.parse(path).getroot()
errors = []
package = attr(root, "package")
if package != expected_package:
    errors.append(f"package is {package!r}, expected {expected_package!r}")
version_code = attr(root, "versionCode")
if version_code is None or not version_code.isdigit():
    errors.append(f"versionCode is {version_code!r}, not a number")
else:
    if int(version_code) < min_code:
        errors.append(f"versionCode {version_code} is below the minimum {min_code}")
    if expected_code and version_code != expected_code:
        errors.append(f"versionCode is {version_code}, expected {expected_code}")
version_name = attr(root, "versionName")
if expected_name and version_name != expected_name:
    errors.append(f"versionName is {version_name!r}, expected {expected_name!r}")
target_sdk = attr(root, "targetSdkVersion")
application = None
for node in root.iter():
    name = local_name(node.tag)
    if name == "uses-sdk" and target_sdk is None:
        target_sdk = attr(node, "targetSdkVersion")
    elif name == "application":
        application = node
if target_sdk is None or not target_sdk.isdigit():
    errors.append(f"targetSdkVersion is {target_sdk!r}, not a number")
elif int(target_sdk) < 36:
    errors.append(f"targetSdkVersion {target_sdk} is below 36")
if application is not None and (attr(application, "debuggable") or "").lower() == "true":
    errors.append('manifest is debuggable (android:debuggable="true")')
declared = set()
location_fgs_services = []
for node in root.iter():
    tag = local_name(node.tag)
    if tag in ("uses-permission", "uses-permission-sdk-23"):
        permission = attr(node, "name")
        if permission:
            declared.add(permission)
    elif tag == "service":
        fgs_type = attr(node, "foregroundServiceType")
        if has_location_fgs_type(fgs_type):
            svc_name = attr(node, "name") or "<unnamed>"
            location_fgs_services.append(f"{svc_name} ({fgs_type})")
found = sorted(declared & forbidden)
if found:
    errors.append("forbidden permissions present: " + ", ".join(found))
if location_fgs_services:
    errors.append("location foregroundServiceType present on service(s): " + ", ".join(location_fgs_services))
if errors:
    for error in errors:
        print(f"FAIL: {error}", file=sys.stderr)
    sys.exit(1)
print(f"package={package} versionCode={version_code} versionName={version_name} targetSdkVersion={target_sdk} forbiddenPermissions=none locationFgs=none")
PY
) || exit 1
fi

echo "AAB artifact: abis=${expected_abis[*]} size=$size sha256=$digest $manifest_summary"
