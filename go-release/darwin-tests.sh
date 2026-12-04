#!/usr/bin/env bash
# Runs go test on every package that holds a tracked *_darwin*.go file, so
# tests that build only on macOS run on the release's Mac before anything is
# signed or published. Each directory is tested on its own (./dir, not
# ./dir/...), once; testdata/ and vendor/ are left out, as go leaves them out.
# No such file: says so and passes.
#
# Env: BUILD_TAGS (go test -tags value, the same as the build's).
set -euo pipefail
dirs="$(git ls-files -- '*_darwin*.go' \
  | grep -Ev '(^|/)(testdata|vendor)/' \
  | while IFS= read -r f; do dirname "$f"; done \
  | sort -u || true)"
if [ -z "$dirs" ]; then
  echo "darwin-tests: no tracked *_darwin*.go files; nothing to test"
  exit 0
fi
goos="$(go env GOOS)"
if [ "$goos" != darwin ]; then
  echo "::warning::go-release: testing the *_darwin*.go packages with GOOS=$goos, so their darwin-only files and tests are not built; run the release on macOS"
fi
pkgs=()
while IFS= read -r d; do pkgs+=("./$d"); done <<< "$dirs"
tags=()
[ -n "${BUILD_TAGS:-}" ] && tags=(-tags "$BUILD_TAGS")
echo "go test ${tags[*]+"${tags[*]}"} ${pkgs[*]}"
go test ${tags[@]+"${tags[@]}"} "${pkgs[@]}"
