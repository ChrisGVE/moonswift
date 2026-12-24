#!/usr/bin/env bash
# scripts/package-release.sh — build the archive of the mswift program
#
# Location: scripts/package-release.sh
# Role: Puts everything a downloaded mswift needs into one zip: the program,
#       the resource bundle it reads the lint sources from (without it lint is
#       unavailable, issue 37), our license and the third-party notices
#       (issue 36). release.yml and ci.yml both call it, so that the archive is
#       built and tested on every pull request and not only on release day.
#
# Usage:
#   scripts/package-release.sh <program> <build folder with the bundle> <zip>
#
# The program keeps its file name in the archive. The four entries sit at the
# top level; the program and the bundle must stay in the same folder.

set -euo pipefail

if [[ $# -ne 3 ]]; then
    echo "usage: $0 <program> <build folder with the bundle> <zip>" >&2
    exit 64
fi

readonly BUNDLE_NAME="MoonSwift_MoonSwiftCore.bundle"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROGRAM="$1"
BUNDLE="$2/$BUNDLE_NAME"
mkdir -p "$(dirname "$3")"
ZIP="$(cd "$(dirname "$3")" && pwd)/$(basename "$3")"

if [[ ! -d "$BUNDLE" ]]; then
    echo "error: $BUNDLE not found" >&2
    exit 1
fi

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

cp "$PROGRAM" "$STAGE/"
cp -R "$BUNDLE" "$STAGE/"
cp "$ROOT/LICENSE" "$STAGE/"
"$ROOT/scripts/generate-third-party-notices.py" --scope all \
    --output "$STAGE/THIRD-PARTY-NOTICES.txt"

rm -f "$ZIP"
(cd "$STAGE" && zip -qr "$ZIP" .)
unzip -l "$ZIP" | tail -1
echo "$ZIP"
