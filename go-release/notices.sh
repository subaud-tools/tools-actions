#!/usr/bin/env bash
# Writes dist/<name>_<os>_<arch>/THIRD-PARTY-NOTICES.txt beside where build.sh
# puts each binary: what the binary holds that someone else wrote, with every
# license's full text (notices/main.go). Runs before anything is signed, and
# fails the release naming each component that has no license or one we may not
# ship. Needs go, and the npm registry when a page bundle is embedded.
#
# go-ci runs it too, so a pull request fails on the same things.
#
# Env: BINARIES (lines "name=./cmd/pkg"), VERSION, TARGETS, BUILD_TAGS,
#      NOTICES_OUT (default dist), NOTICES_CACHE (a folder that keeps npm
#      downloads between runs; default: this run only).
set -euo pipefail
[ -n "${BINARIES:-}" ] || { echo "::error::go-release: binaries is empty"; exit 1; }
here="$(dirname "${BASH_SOURCE[0]}")"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
GOOS='' GOARCH='' go build -o "$tmp/notices" "$here/notices/main.go"
while IFS= read -r line; do
  line="${line%%#*}"; line="$(printf '%s' "$line" | tr -d '[:space:]')"
  [ -n "$line" ] || continue
  name="${line%%=*}"; pkg="${line#*=}"
  for target in $TARGETS; do
    goos="${target%/*}"; goarch="${target#*/}"
    CGO_ENABLED=0 GOOS="$goos" GOARCH="$goarch" "$tmp/notices" -name "$name" -version "$VERSION" \
      -tags "${BUILD_TAGS:-}" -cache "${NOTICES_CACHE:-$tmp/npm}" -o "${NOTICES_OUT:-dist}/${name}_${goos}_${goarch}/THIRD-PARTY-NOTICES.txt" "$pkg"
  done
done <<< "$BINARIES"
