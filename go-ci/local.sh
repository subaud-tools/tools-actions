#!/usr/bin/env bash
# Runs the family Go gate locally, at exactly the tools-actions version this
# repo's CI pins, so `just verify` (and the pre-push hook) and CI check
# the same things but for the race check (5 below). Every repo's justfile calls
# this through one standard recipe.
#
# 1. Read the `subaud-tools/tools-actions/go-ci@vX.Y.Z` pin from
#    .github/workflows/ci.yml (the one pin Dependabot bumps).
# 2. Fetch that version's ci.sh, family golangci.yml and golangci-lint.lock
#    into ~/.cache/tools-actions/vX.Y.Z/go-ci/, and the skill-check its skills
#    step runs into ~/.cache/tools-actions/vX.Y.Z/skill-check/ (with its npm
#    install under skill-check/npm/) and the notices check its last step runs
#    into .../go-release/ (kept; later runs work offline).
# 3. Use golangci-lint from PATH if it is the locked version, else install the
#    locked version into the cache (checksum-verified) and use that.
# 4. Run Go at the version CI installs for go.mod (setup-go/newest.sh, fetched
#    like the rest), not whatever Go is on PATH.
# 5. Run the gate with the settings CI uses, but without the race check
#    (RACE=false): it about doubles the work, and CI runs it whenever it tests
#    a tree. RACE=true runs it here too; for code that only runs on a Mac that
#    is the only place, as CI's gate is on Linux. FULL=true adds what a
#    release's pull request gets: each system's build and the notices.
# 6. Take turns: one full gate runs at a time on a machine, and the next waits
#    before its first step, so no time limit of go test's runs meanwhile. A
#    gate for some packages (PACKAGES) doesn't wait.
#
# Env: TOOLS_ACTIONS_BASE (default https://raw.githubusercontent.com/subaud-tools/tools-actions),
#      GOLANGCI_DL_BASE (default https://github.com/golangci/golangci-lint/releases/download),
#      GO_DL_JSON (default https://go.dev/dl/?mode=json&include=all), GOTOOLCHAIN (kept if set),
#      XDG_CACHE_HOME, and ci.sh's own FULL / RACE / TARGETS / PACKAGES / SKIP_LINT.
#      SKILL_CHECK_DIR and SKILL_CHECK_CACHE are set to the fetched skill-check.
set -euo pipefail
die() { echo "go-ci local: $*" >&2; exit 2; }

ci=.github/workflows/ci.yml
[ -f "$ci" ] || die "no $ci here: run from the repo root (the gate runs at the version $ci pins)"
ver="$(grep -oE 'subaud-tools/tools-actions/go-ci@v[0-9]+\.[0-9]+\.[0-9]+' "$ci" | head -1 | cut -d@ -f2 || true)"
[ -n "$ver" ] || die "$ci has no subaud-tools/tools-actions/go-ci@vX.Y.Z pin"

base="${TOOLS_ACTIONS_BASE:-https://raw.githubusercontent.com/subaud-tools/tools-actions}"
cache="${XDG_CACHE_HOME:-$HOME/.cache}/tools-actions"
# fetch <action> <file>...: that version's files into $cache/$ver/<action>/,
# all or nothing, marked .complete.
fetch() {
  local a="$1" d="$cache/$ver/$1" t f; shift
  [ -f "$d/.complete" ] && return 0
  t="$(mktemp -d)"
  for f in "$@"; do
    curl -fsSL "$base/$ver/$a/$f" -o "$t/$f" || { rm -rf "$t"; die "could not fetch tools-actions $ver $a/$f from $base"; }
  done
  mkdir -p "$d" && cp "$t"/* "$d/" && touch "$d/.complete"; rm -rf "$t"
}
dir="$cache/$ver/go-ci"
fetch go-ci ci.sh golangci.yml golangci-lint.lock
fetch skill-check run.sh check.mjs package.json package-lock.json
fetch go-release notices.sh
fetch go-release/notices main.go
fetch setup-go newest.sh

want="$(awk '$1=="version"{print $2}' "$dir/golangci-lint.lock")"
have=""; command -v golangci-lint >/dev/null 2>&1 && have="$(golangci-lint --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)"
if [ -n "$want" ] && [ "$have" != "$want" ]; then
  gdir="$cache/golangci-lint/$want"
  if [ ! -x "$gdir/golangci-lint" ]; then
    os="$(uname -s | tr '[:upper:]' '[:lower:]')"; case "$(uname -m)" in arm64|aarch64) arch=arm64;; *) arch=amd64;; esac
    sha="$(awk -v k="$os-$arch" '$1==k{print $2}' "$dir/golangci-lint.lock")"
    [ -n "$sha" ] || die "golangci-lint.lock has no checksum for $os-$arch"
    name="golangci-lint-$want-$os-$arch"; g="$(mktemp -d)"
    curl -fsSL "${GOLANGCI_DL_BASE:-https://github.com/golangci/golangci-lint/releases/download}/v$want/$name.tar.gz" -o "$g/gcl.tgz" \
      || die "could not download golangci-lint $want"
    got="$( (shasum -a 256 "$g/gcl.tgz" 2>/dev/null || sha256sum "$g/gcl.tgz") | cut -d' ' -f1)"
    [ "$got" = "$sha" ] || { rm -rf "$g"; die "golangci-lint $want checksum mismatch (got $got); nothing installed"; }
    tar -xzf "$g/gcl.tgz" -C "$g" && mkdir -p "$gdir" && mv "$g/$name/golangci-lint" "$gdir/" && rm -rf "$g"
    echo "go-ci local: installed golangci-lint $want into $gdir"
  fi
  PATH="$gdir:$PATH"; export PATH
fi

# Worktrees of one module share import paths, so one golangci-lint cache
# reports findings from other worktrees' files: each checkout gets its own.
if [ -z "${GOLANGCI_LINT_CACHE:-}" ]; then
  key="$(printf '%s' "$PWD" | (shasum -a 256 2>/dev/null || sha256sum) | cut -c1-16)"
  export GOLANGCI_LINT_CACHE="$cache/golangci-lint-cache/$key"
fi

# Go: the version CI installs, found by the same script (setup-go/newest.sh):
# the newest patch of go.mod's minor, or its toolchain line as written.
# GOTOOLCHAIN makes the go command on PATH fetch and run exactly that version
# (once; Go caches it). A GOTOOLCHAIN you set is kept. Offline, the last
# version found is used.
[ -f go.mod ] || die "no go.mod here: run from the module root"
if [ -z "${GOTOOLCHAIN:-}" ]; then
  gov="$(GO_NEWEST_CACHE="$cache/go" GO_DL_RETRIES="${GO_DL_RETRIES:-0}" bash "$cache/$ver/setup-go/newest.sh" go.mod)" || die "can't tell which Go go.mod asks for (above)"
  export GOTOOLCHAIN="go$gov"
fi

echo "go-ci local: tools-actions $ver, golangci-lint ${want:-as installed}, $GOTOOLCHAIN"
# As in CI, nobody is there to answer: from a terminal, a test that asks a
# question would wait for it until go test's time limit.
exec < /dev/null
gate=(env TEST_LIMIT_SECS= FULL="${FULL:-false}" RACE="${RACE:-false}" FAMILY_CONFIG="$dir/golangci.yml" SKILL_CHECK_DIR="$cache/$ver/skill-check"
  NOTICES_SH="$cache/$ver/go-release/notices.sh" NOTICES_CACHE="$cache/npm"
  SKILL_CHECK_CACHE="$cache/$ver/skill-check/npm" bash "$dir/ci.sh")
[ "${PACKAGES:-./...}" = ./... ] || exec "${gate[@]}" # a few packages take no turn

# One full gate at a time on a machine: side by side they slow each other past
# go test's time limit. The system's lock is held by the lockf (Linux: flock)
# process around the gate, so it is free as soon as that ends, however it ends.
# flock's -o, as lockf always does, keeps it from what the gate starts: a
# server a test leaves behind doesn't hold the turn. Stop a gate with Ctrl-C or
# by its process group: killing only that process leaves the gate running.
turn="$cache/gate.turn"
if command -v lockf >/dev/null 2>&1; then lock=(lockf -k -s); now=(-t 0); busy=75; else lock=(flock -o); now=(-n); busy=1; fi
rc=0; "${lock[@]}" "${now[@]}" "$turn" true || rc=$?
[ "$rc" -ne "$busy" ] ||
  echo "go-ci local: waiting for the gate in $(cat "$turn.holder" 2>/dev/null || echo "another folder"), which has this machine's turn"
# shellcheck disable=SC2016  # expanded by the bash that has the turn
exec "${lock[@]}" "$turn" bash -c 'printf "%s\n" "$PWD" > "$0"; exec "$@"' "$turn.holder" "${gate[@]}"
