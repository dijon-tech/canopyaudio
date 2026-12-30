#!/bin/bash
# release-check.sh <tag>      -> prints "release" or "prerelease" if <tag> is v + the installer's CANOPY_VERSION
# release-check.sh --print-version
# Used by .github/workflows/release.yml so a tag can never publish an installer with a different version.
set -euo pipefail
cd "$(dirname "$0")/.."
VER=$(sed -n 's/^CANOPY_VERSION="\([^"]*\)"$/\1/p' install-canopy.sh | head -1)
RE='^[0-9]+\.[0-9]+\.[0-9]+(-(beta|test)\.[0-9]+)?$'
if ! [[ "$VER" =~ $RE ]]; then
    echo "install-canopy.sh has no valid CANOPY_VERSION line (found '$VER')" >&2; exit 1
fi
if [ "${1:-}" = "--print-version" ]; then echo "$VER"; exit 0; fi
TAG="${1:-}"
if [ "$TAG" != "v$VER" ]; then
    echo "tag $TAG does not match CANOPY_VERSION $VER" >&2; exit 1
fi
case "$VER" in *-beta.*|*-test.*) echo prerelease ;; *) echo release ;; esac
