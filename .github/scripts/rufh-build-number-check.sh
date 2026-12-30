#!/usr/bin/env bash
# Checks that the build number in mobile/pubspec.yaml is higher than the one in every earlier release tag. Android
# refuses to install a lower build number over a higher one, and Google Play refuses to take the same one twice.
#
# Usage: rufh-build-number-check.sh <tag> [remote]
# Run from the repository root. Release tags are <Immich version>-<number>, <Immich version>-rc<number> and the older
# rufh-v<number> and rufh-rc<number>.

set -euo pipefail

tag=${1:?usage: rufh-build-number-check.sh <tag> [remote]}
remote=${2:-origin}

build_number() {
  sed -n 's/^version: *[^+]*+\([0-9][0-9]*\).*/\1/p' | head -1
}

current=$(build_number < mobile/pubspec.yaml)
if [[ -z $current ]]; then
  echo "FAIL: no build number in mobile/pubspec.yaml" >&2
  exit 1
fi

refs=$(git ls-remote --tags --refs "$remote" | sed 's|.*refs/tags/||')
tags=$(grep -E '^([0-9]+\.[0-9]+\.[0-9]+-(rc)?|rufh-(v|rc))[0-9]+$' <<< "$refs" | grep -vxF "$tag" || true)
if [[ -z $tags ]]; then
  echo "FAIL: found no earlier release tags on $remote" >&2
  exit 1
fi

refspecs=()
for earlier in $tags; do
  refspecs+=("+refs/tags/$earlier:refs/rufh-build-number-check/$earlier")
done
# Without file contents: git then downloads only the pubspec files that are read below.
git fetch --quiet --depth=1 --no-tags --filter=blob:none "$remote" "${refspecs[@]}"

failed=0
for earlier in $tags; do
  number=$(git show "refs/rufh-build-number-check/$earlier:mobile/pubspec.yaml" | build_number)
  if [[ -z $number ]]; then
    echo "FAIL: no build number in mobile/pubspec.yaml of $earlier" >&2
    failed=1
  elif (( 10#$current <= 10#$number )); then
    echo "FAIL: build number $current is not higher than $number, used by $earlier" >&2
    failed=1
  fi
done
if (( failed )); then
  exit 1
fi
echo "Build number $current is higher than in every earlier release"
