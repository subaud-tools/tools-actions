#!/usr/bin/env bash
# Runs go test on every package that holds a tracked *_darwin*.go file, so
# tests that build only on macOS run on the release's Mac before anything is
# signed or published. Each directory is tested on its own (./dir, not
# ./dir/...), once; testdata/ and vendor/ are left out, as go leaves them out.
# No such file: says so and passes.
#
# DARWIN_RUN narrows a package: a line "./dir TestA TestB" runs only those tests
# there, for a package where a few of many tests need a Mac. A Mac costs ten times
# a Linux machine, and CI runs the rest. A line that names no such package, or a
# test that isn't there, fails: a renamed test isn't left out unseen.
#
# Env: BUILD_TAGS (go test -tags value, the same as the build's), DARWIN_RUN.
set -euo pipefail
fail() { echo "::error::darwin-tests: darwin-run: $*"; exit 1; }
dirs="$(git ls-files -- '*_darwin*.go' \
  | grep -Ev '(^|/)(testdata|vendor)/' \
  | while IFS= read -r f; do dirname "$f"; done \
  | sort -u || true)"
if [ -z "$dirs" ]; then
  [ -z "$(tr -d '[:space:]' <<< "${DARWIN_RUN:-}")" ] || fail "there is no tracked *_darwin*.go file"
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
rest=(); narrowed=" "
while IFS= read -r line; do
  read -r dir names <<< "${line%$'\r'}"
  [ -n "$dir" ] || continue
  case " ${pkgs[*]} " in *" $dir "*) ;; *) fail "$dir has no tracked *_darwin*.go file" ;; esac
  case "$narrowed" in *" $dir "*) fail "$dir is there twice" ;; esac
  [ -n "$names" ] || fail "$dir names no test"
  has="$(go test ${tags[@]+"${tags[@]}"} -list . "$dir")" || { echo "$has"; exit 1; }
  run=""
  for n in $names; do
    grep -qxF -- "$n" <<< "$has" || fail "$dir has no test $n"
    run="$run${run:+|}$n"
  done
  echo "go test ${tags[*]+"${tags[*]}"} -run ^($run)\$ $dir"
  go test ${tags[@]+"${tags[@]}"} -run "^($run)\$" "$dir"
  narrowed="$narrowed$dir "
done <<< "${DARWIN_RUN:-}"
for p in "${pkgs[@]}"; do case "$narrowed" in *" $p "*) ;; *) rest+=("$p") ;; esac; done
[ "${#rest[@]}" -gt 0 ] || exit 0
echo "go test ${tags[*]+"${tags[*]}"} ${rest[*]}"
go test ${tags[@]+"${tags[@]}"} "${rest[@]}"
