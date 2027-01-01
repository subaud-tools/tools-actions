#!/usr/bin/env bash
# Tests for setup-go/newest.sh: which Go a go.mod asks for. The version list
# is a local file (GO_DL_JSON), so no network is used.
#
# Usage: test.sh   (exit 0 = all pass)
# check() evaluates its condition later, so conditions are single-quoted.
# shellcheck disable=SC2016,SC2034
set -uo pipefail
A="$(cd "$(dirname "$0")/.." && pwd)"
pass=0; failn=0
check() { if eval "$2"; then echo "  PASS $1"; pass=$((pass+1)); else echo "  FAIL $1"; failn=$((failn+1)); sed 's/^/      | /' "$W/out" "$W/err"; fi; }

W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
cat > "$W/dl.json" <<'JSON'
[{"version": "go1.27.5", "stable": true}, {"version": "go1.26.12", "stable": true},
 {"version": "go1.26.9", "stable": true}, {"version": "go1.26.0", "stable": true},
 {"version": "go1.26rc1", "stable": false}, {"version": "go1.25.14", "stable": true}]
JSON
gomod() { printf 'module example.com/x\n\n%s\n' "$1" > "$W/go.mod"; }
# run [VAR=value ...]: newest.sh on $W/go.mod with the version list above.
run() { env -u GO_NEWEST_CACHE GO_DL_JSON="file://$W/dl.json" GO_DL_RETRIES=0 "$@" bash "$A/newest.sh" "$W/go.mod" > "$W/out" 2> "$W/err"; rc=$?; }
said() { [ "$rc" -eq 0 ] && [ "$(cat "$W/out")" = "$1" ]; }

echo "== the newest patch of go.mod's minor"
gomod 'go 1.26.4'; run
check "an old patch in the go line gives the newest (numeric, not lexical)" 'said 1.26.12'
gomod 'go 1.26.0'; run
check "so does the first patch" 'said 1.26.12'
gomod 'go 1.26'; run
check "so does a bare minor; no release candidate" 'said 1.26.12'
gomod 'go 1.25.3'; run
check "another minor stays on its own" 'said 1.25.14'

echo "== holding one version"
gomod $'go 1.26.0\ntoolchain go1.26.9'; run GO_DL_JSON=file:///nonexistent
check "a toolchain line is used as written, without the network" 'said 1.26.9'

echo "== failures"
gomod 'go 1.26.4'; run GO_DL_JSON=file:///nonexistent
check "a list that can't be read fails, printing no version and naming the address" '[ "$rc" -ne 0 ] && [ ! -s "$W/out" ] && grep -q "file:///nonexistent" "$W/err"'
mkdir -p "$W/bin"; printf '#!/bin/sh\nprintf %%s "[{\\"version\\": \\"go1.26.9\\"},"\nexit 18\n' > "$W/bin/curl"; chmod +x "$W/bin/curl"
run PATH="$W/bin:$PATH"
check "a download that breaks off halfway fails: part of the list is never used" '[ "$rc" -ne 0 ] && [ ! -s "$W/out" ]'
echo '<html>maintenance</html>' > "$W/bad.json"; run GO_DL_JSON="file://$W/bad.json"
check "a list without the minor fails and names it" '[ "$rc" -ne 0 ] && [ ! -s "$W/out" ] && grep -q "1.26" "$W/err"'
printf 'module example.com/x\n' > "$W/go.mod"; run
check "a go.mod with no go line fails and says so" '[ "$rc" -ne 0 ] && grep -q "no go line" "$W/err"'
rm "$W/go.mod"; run
check "no go.mod fails and says so" '[ "$rc" -ne 0 ] && grep -q "go.mod" "$W/err"'

echo "== offline, with a cache (local runs only)"
gomod 'go 1.26.4'; run GO_NEWEST_CACHE="$W/cache"; run GO_NEWEST_CACHE="$W/cache" GO_DL_JSON=file:///nonexistent
check "the last answer is used, and it says so" 'said 1.26.12 && grep -q "last known" "$W/err"'
gomod 'go 1.25.3'; run GO_NEWEST_CACHE="$W/cache" GO_DL_JSON=file:///nonexistent
check "another minor's answer is never used" '[ "$rc" -ne 0 ] && [ ! -s "$W/out" ]'

echo; echo "passed $pass, failed $failn"
[ "$failn" -eq 0 ]
