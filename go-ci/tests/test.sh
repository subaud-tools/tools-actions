#!/usr/bin/env bash
# Tests for go-ci/ci.sh against tiny real Go modules. golangci-lint is a fake
# that records its arguments (the real one is exercised in each tool's CI).
#
# Usage: test.sh   (needs go; exit 0 = all pass)
# check() evaluates its condition later, so conditions are single-quoted on purpose.
# shellcheck disable=SC2016,SC2034  # ...and variables they read (rc) look unused to shellcheck
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
A="$(cd "$HERE/.." && pwd)"
pass=0; failn=0
ok()   { echo "  PASS $1"; pass=$((pass+1)); }
fail() { echo "  FAIL $1"; failn=$((failn+1)); }
check() { if eval "$2"; then ok "$1"; else fail "$1"; fi; }
command -v go >/dev/null || { echo "test.sh: needs go" >&2; exit 2; }

W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin"
cat > "$W/bin/golangci-lint" <<FAKE
#!/usr/bin/env bash
echo "golangci-lint \$*" >> "$W/lint-calls"
exit 0
FAKE
chmod +x "$W/bin/golangci-lint"
export PATH="$W/bin:$PATH"

# mkmod <dir> <main.go body>: a module with one package.
mkmod() {
  rm -rf "$1"; mkdir -p "$1/cmd/x"
  printf 'module example.com/x\n\ngo 1.22\n' > "$1/go.mod"
  printf '%s\n' "$2" > "$1/cmd/x/main.go"
}
run() { ( cd "$1" && env FULL=true TARGETS="linux/amd64 darwin/arm64" RACE=false FAMILY_CONFIG="$A/golangci.yml" "${@:2}" bash "$A/ci.sh" ) > "$W/log" 2>&1; }

clean='package main

import "fmt"

func main() { fmt.Println("ok") }'

echo "== a clean module passes every step"
mkmod "$W/m" "$clean"; : > "$W/lint-calls"
run "$W/m"; rc=$?
check "clean module passes" '[ $rc -eq 0 ]'
check "family config is used when the repo has none" 'grep -q -- "--config $A/golangci.yml" "$W/lint-calls"'
check "config is verified before linting" '[ "$(head -1 "$W/lint-calls")" = "golangci-lint config verify --config $A/golangci.yml" ]'
check "lint reports every finding (no per-linter cap)" 'grep -q "^golangci-lint run .*--max-issues-per-linter=0 --max-same-issues=0" "$W/lint-calls"'
check "cross-builds each target" 'grep -q "build linux/amd64" "$W/log" && grep -q "build darwin/arm64" "$W/log"'

echo "== third-party notices"
check "checks the notices of each program in cmd/" 'grep -q "notices/x_darwin_arm64/THIRD-PARTY-NOTICES.txt" "$W/log" && [ ! -e "$W/m/dist" ]'
mkdir -p "$W/m/web"; echo '{"packages":{"node_modules/y":{"version":"1.0.0"}}}' > "$W/m/web/package-lock.json"
run "$W/m"; rc=$?
check "a page bundle no list names fails the gate, by name" '[ $rc -ne 0 ] && grep -q "::error::.*web/package-lock.json has dependencies" "$W/log"'

echo "== everything only for a release"
# A repo of two commits, the second changing what it is given; the gate with no
# setting of its own, and a go that says what it was asked.
REALGO="$(command -v go)"; mkdir -p "$W/gobin"
printf '#!/usr/bin/env bash\necho "go $* [$GOOS/$GOARCH]" >> "%s"\n[ "$1" = test ] && { echo "ok"; exit 0; }\nexec "%s" "$@"\n' "$W/go-calls" "$REALGO" > "$W/gobin/go"; chmod +x "$W/gobin/go"
auto() { : > "$W/go-calls"; ( cd "$W/v" && env -u FULL -u RACE -u TARGETS PATH="$W/gobin:$PATH" FAMILY_CONFIG="$A/golangci.yml" "$@" bash "$A/ci.sh" ) > "$W/log" 2>&1; }
g() { git -C "$W/v" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null "$@"; }
built() { grep -vE 'notices' "$W/go-calls" | grep -oE '^go build .*\[.*\]' | sed -E 's/.*\[(.*)\]/\1/' | tr '\n' ' '; }
mkmod "$W/v" "$clean"; git -C "$W/v" init -q; mkdir -p "$W/v/cmd/x"; echo 1.0.0 > "$W/v/VERSION"; echo 1.0.0 > "$W/v/cmd/x/VERSION"
g add -A; g commit -qm one
auto; rc=$?
check "no parent commit to compare with: everything" '[ $rc -eq 0 ] && grep -q "^go test .*-race" "$W/go-calls" && [ "$(built)" = "darwin/arm64 darwin/amd64 linux/amd64 linux/arm64 " ] && grep -q "third-party notices" "$W/log"'
echo hi > "$W/v/README.md"; g add -A; g commit -qm two
auto; rc=$?
check "no VERSION changed: no race check, a Mac build, no notices" '[ $rc -eq 0 ] && grep -q "^go test" "$W/go-calls" && ! grep -q -- "-race" "$W/go-calls" && [ "$(built)" = "darwin/arm64 " ] && ! grep -q "third-party notices" "$W/log"'
auto RACE=true TARGETS=linux/arm64
check "what the caller sets wins" 'grep -q "^go test .*-race" "$W/go-calls" && [ "$(built)" = "linux/arm64 " ]'
auto FULL=true
check "full asks for everything" 'grep -q "^go test .*-race" "$W/go-calls" && [ "$(built)" = "darwin/arm64 darwin/amd64 linux/amd64 linux/arm64 " ]'
for f in VERSION cmd/x/VERSION; do
  echo "1.0.$RANDOM" > "$W/v/$f"; g commit -qam "$f"; auto
  check "$f changed: everything" 'grep -q "^go test .*-race" "$W/go-calls" && [ "$(built)" = "darwin/arm64 darwin/amd64 linux/amd64 linux/arm64 " ] && grep -q "third-party notices" "$W/log"'
done
auto BUILD_ONLY=true
check "the cache is built as a pull request builds, also after a release" '! grep -q -- "-race" "$W/go-calls" && [ "$(built)" = "darwin/arm64 " ]'
auto FULL=yes; rc=$?
check "full is true or false" '[ $rc -ne 0 ] && grep -q "::error::.*full" "$W/log"'

echo "== the repo's own config wins"
mkmod "$W/m" "$clean"; printf 'version: "2"\n' > "$W/m/.golangci.yml"; : > "$W/lint-calls"
run "$W/m"
check "repo .golangci.yml is used" 'grep -q -- "--config .golangci.yml" "$W/lint-calls" && ! grep -q "$A/golangci.yml" "$W/lint-calls"'

echo "== failures"
mkmod "$W/m" 'package main
import "fmt"
func main() {   fmt.Println("x") }'
run "$W/m"; rc=$?
check "gofmt drift fails and names the file" '[ $rc -ne 0 ] && grep -q "cmd/x/main.go" "$W/log"'

mkmod "$W/m" 'package main

import "fmt"

func main() { fmt.Printf("%d\n", "not a number") }'
run "$W/m"; rc=$?
check "a vet error fails" '[ $rc -ne 0 ] && grep -qi "vet" "$W/log"'

mkmod "$W/m" "$clean"
cat > "$W/m/cmd/x/main_test.go" <<'T'
package main

import "testing"

func TestFails(t *testing.T) { t.Fatal("boom") }
T
run "$W/m"; rc=$?
check "a failing test fails" '[ $rc -ne 0 ] && grep -q "boom" "$W/log"'

# A required gate must run every test. With a warm build cache Go replays a
# passing package's earlier result and prints "(cached)" instead of running it.
mkmod "$W/m" "$clean"
cat > "$W/m/cmd/x/main_test.go" <<'T'
package main

import "testing"

func TestPasses(t *testing.T) {}
T
run "$W/m"; run "$W/m"; rc=$?
check "a second run runs the tests again (no cached results)" '[ $rc -eq 0 ] && grep -q "^ok .*example.com/x/cmd/x" "$W/log" && ! grep -q "(cached)" "$W/log" || { grep "^ok" "$W/log"; false; }'

mkmod "$W/m" "$clean"
mkdir -p "$W/m/node_modules/pkg" "$W/m/.worktrees/other"
printf 'package   bad\n' > "$W/m/node_modules/pkg/x.go"; printf 'package   bad\n' > "$W/m/.worktrees/other/x.go"
run "$W/m"; rc=$?
check "gofmt ignores node_modules and .worktrees" '[ $rc -eq 0 ]'

mkmod "$W/m" 'package main

func main() { undefinedCall() }'
run "$W/m"; rc=$?
check "a compile error fails" '[ $rc -ne 0 ] && grep -q "undefined" "$W/log"'
mkmod "$W/m" "$clean"; run "$W/m"
check "the build writes nothing into the tree" '[ ! -e "$W/m/x" ]'

echo "== repo layouts the family uses"
# An npm dependency can ship Go source under node_modules; ./... would treat it
# as one of the repo's packages. It must not reach vet, test or build.
mkmod "$W/m" "$clean"; mkdir -p "$W/m/web/node_modules/dep/golang"
printf 'package dep\n\nfunc f() { notDefined() }\n' > "$W/m/web/node_modules/dep/golang/x.go"
run "$W/m"; rc=$?
check "Go source under node_modules is not vetted, tested or built" '[ $rc -eq 0 ] || { tail -3 "$W/log"; false; }'
# galley's layout: <repo>/.git is a bare repository and branches are worktrees
# under <repo>/.worktrees/. Go's VCS stamping fails there (exit status 128);
# the family stamps versions through ldflags, so the gate turns it off.
rm -rf "$W/bare"; mkdir -p "$W/bare"; mkmod "$W/bare" "$clean"
( cd "$W/bare" && git init -q . && git add -A && git -c user.email=t@t -c user.name=t commit -qm s \
  && git config core.bare true && rm -rf cmd go.mod && git worktree add -q .worktrees/br ) >/dev/null 2>&1
run "$W/bare/.worktrees/br"; rc=$?
check "a worktree of a bare repo builds (no VCS stamping)" '[ $rc -eq 0 ] || { tail -3 "$W/log"; false; }'
run "$W/m" PACKAGES=./cmd/...; rc=$?
check "an explicit PACKAGES list is used as given" '[ $rc -eq 0 ]'
# A library (tools-common) has no main package: go build -o <dir>/ refuses
# ("no main packages to build"), so it is built without -o, which compiles
# and discards. It must still be cross-built: a file that does not compile on
# one target fails the gate on that target.
rm -rf "${W:?}/lib"; mkdir -p "$W/lib"; printf 'module example.com/lib\n\ngo 1.22\n' > "$W/lib/go.mod"
printf 'package lib\n\n// F is exported.\nfunc F() int { return 1 }\n' > "$W/lib/lib.go"
run "$W/lib"; rc=$?
check "a library (no main package) passes and still cross-builds" '[ $rc -eq 0 ] && grep -q "build linux/amd64" "$W/log" || { tail -3 "$W/log"; false; }'
printf '//go:build linux\n\npackage lib\n\nfunc g() { notDefined() }\n' > "$W/lib/lib_linux.go"
run "$W/lib"; rc=$?
check "a library file that does not build on one target fails the cross-build" '[ $rc -ne 0 ] && grep -q "notDefined" "$W/log"'

echo "== test groups (go-test-groups.txt)"
# A package too slow for Go's 600s per-package limit runs as groups of its
# test files, each its own process, side by side. Each test appends its name
# to \$MARK, so a test run twice or not at all shows.
# mkgroups <dir>: internal/p with tests in a, b1, b2 and c, and internal/q.
mkgroups() {
  mkmod "$1" "$clean"; mkdir -p "$1/internal/p" "$1/internal/q"
  printf 'package p\n\n// P is exported.\nfunc P() int { return 1 }\n' > "$1/internal/p/p.go"
  for t in A B1 B2 C; do
    f="$(echo "$t" | tr '[:upper:]' '[:lower:]')_test.go"
    printf 'package p\n\nimport (\n\t"os"\n\t"testing"\n)\n\nfunc Test%s(t *testing.T) {\n\tf, err := os.OpenFile(os.Getenv("MARK"), os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)\n\tif err != nil {\n\t\tt.Fatal(err)\n\t}\n\t_, _ = f.WriteString("%s\\n")\n\t_ = f.Close()\n}\n' "$t" "$t" > "$1/internal/p/$f"
  done
  printf 'package q\n\nimport (\n\t"os"\n\t"testing"\n)\n\nfunc TestQ(_ *testing.T) {\n\tf, _ := os.OpenFile(os.Getenv("MARK"), os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)\n\t_, _ = f.WriteString("Q\\n")\n\t_ = f.Close()\n}\n' > "$1/internal/q/q_test.go"
  : > "$W/mark"
}
export MARK="$W/mark"
mkgroups "$W/g"
run "$W/g"; rc=$?
check "no groups file: every package in one go test, as before" '[ $rc -eq 0 ] && grep -q "^ok .*example.com/x/internal/p" "$W/log" && ! grep -q "::group::p:" "$W/log" && [ "$(sort "$W/mark" | tr "\n" " ")" = "A B1 B2 C Q " ]'

mkgroups "$W/g"
cat > "$W/g/go-test-groups.txt" <<'G'
# p's tests, by area
[./internal/p]
first: a_test.go c_test.go   # a comment after a group

second, with a comma: b*_test.go
G
run "$W/g"; rc=$?
check "each group runs and every test runs exactly once" '[ $rc -eq 0 ] && [ "$(sort "$W/mark" | tr "\n" " ")" = "A B1 B2 C Q " ] || { cat "$W/mark"; tail -20 "$W/log"; false; }'
check "each group prints its own log group with its time" 'grep -Eq "^::group::p: first \([0-9]+s\)" "$W/log" && grep -Eq "^::group::p: second, with a comma \([0-9]+s\)" "$W/log"'
check "the other packages still run in go test" 'grep -q "^ok .*example.com/x/internal/q" "$W/log" && ! grep -q "^ok .*example.com/x/internal/p" "$W/log"'

# Side by side: first's test waits for second's to have started.
mkgroups "$W/g"
printf 'package p\n\nimport (\n\t"os"\n\t"testing"\n\t"time"\n)\n\nfunc TestWait(t *testing.T) {\n\tfor i := 0; i < 300; i++ {\n\t\tif _, err := os.Stat(os.Getenv("MARK") + ".started"); err == nil {\n\t\t\treturn\n\t\t}\n\t\ttime.Sleep(100 * time.Millisecond)\n\t}\n\tt.Fatal("second never ran beside first")\n}\n' > "$W/g/internal/p/a_test.go"
printf 'package p\n\nimport (\n\t"os"\n\t"testing"\n\t"time"\n)\n\nfunc TestStart(t *testing.T) {\n\t_ = os.WriteFile(os.Getenv("MARK")+".started", nil, 0o644)\n\ttime.Sleep(time.Second)\n}\n' > "$W/g/internal/p/c_test.go"
printf '[./internal/p]\nfirst: a_test.go b*_test.go\nsecond: c_test.go\n' > "$W/g/go-test-groups.txt"
rm -f "$W/mark.started"
run "$W/g"; rc=$?
check "the groups run at the same time" '[ $rc -eq 0 ] || { tail -20 "$W/log"; false; }'
rm -f "$W/mark.started"

mkgroups "$W/g"
printf '[./internal/p]\nfirst: a_test.go b1_test.go\nsecond: c_test.go\n' > "$W/g/go-test-groups.txt"
run "$W/g"; rc=$?
check "a test file in no group fails, naming it, before any test runs" '[ $rc -ne 0 ] && grep -q "::error::.*b2_test.go" "$W/log" && [ ! -s "$W/mark" ]'

mkgroups "$W/g"
printf '[./internal/p]\nfirst: a_test.go b*_test.go\nsecond: b1_test.go c_test.go\n' > "$W/g/go-test-groups.txt"
run "$W/g"; rc=$?
check "a test file in two groups fails, naming it" '[ $rc -ne 0 ] && grep -q "::error::.*b1_test.go" "$W/log" && [ ! -s "$W/mark" ]'

mkgroups "$W/g"
printf '[./internal/p]\nfirst: a_test.go b*_test.go zz*_test.go\nsecond: c_test.go\n' > "$W/g/go-test-groups.txt"
run "$W/g"; rc=$?
check "a pattern that matches no test file fails, naming it" '[ $rc -ne 0 ] && grep -q "::error::.*zz\*_test.go" "$W/log" && [ ! -s "$W/mark" ]'

mkgroups "$W/g"
printf 'package p\n\nimport "testing"\n\nfunc TestBoom(t *testing.T) { t.Fatal("boom in second") }\n' > "$W/g/internal/p/d_test.go"
printf '[./internal/p]\nfirst: a_test.go b*_test.go\nsecond: c_test.go d_test.go\n' > "$W/g/go-test-groups.txt"
run "$W/g"; rc=$?
check "a failing test in one group fails the step and shows in its group" '[ $rc -ne 0 ] && grep -q "boom in second" "$W/log" && grep -q "::error::.*second" "$W/log" && ! grep -q "all checks passed" "$W/log"'
check "the other group still ran to the end" 'grep -q "^A$" "$W/mark" && grep -q "^B2$" "$W/mark" && grep -q "^Q$" "$W/mark"'

mkgroups "$W/g"
printf 'package q\n\nimport "testing"\n\nfunc TestQBoom(t *testing.T) { t.Fatal("boom in q") }\n' > "$W/g/internal/q/r_test.go"
printf '[./internal/p]\nall: *_test.go\n' > "$W/g/go-test-groups.txt"
run "$W/g"; rc=$?
check "a failing test in the other packages still fails the step" '[ $rc -ne 0 ] && grep -q "boom in q" "$W/log" && ! grep -q "all checks passed" "$W/log"'

# go test runs a test binary with -test.paniconexit0, so a test that calls
# os.Exit(0) fails instead of ending its run early as a pass.
mkgroups "$W/g"
printf 'package p\n\nimport (\n\t"os"\n\t"testing"\n)\n\nfunc TestAExits(_ *testing.T) { os.Exit(0) }\n' > "$W/g/internal/p/a0_test.go"
printf '[./internal/p]\nfirst: a0_test.go a_test.go b*_test.go c_test.go\n' > "$W/g/go-test-groups.txt"
run "$W/g"; rc=$?
check "a test that calls os.Exit(0) fails its group" '[ $rc -ne 0 ] && grep -q "::error::.*first" "$W/log"'
unset MARK

echo "== build-only fills the build cache and runs no test"
mkmod "$W/m" "$clean"
printf 'package main\n\nimport "testing"\n\nfunc TestRan(t *testing.T) { t.Fatal("ran") }\n' > "$W/m/cmd/x/x_test.go"
printf '[cmd/x]\nall: *_test.go\n' > "$W/m/go-test-groups.txt"
: > "$W/lint-calls"; run "$W/m" BUILD_ONLY=true; rc=$?
check "a test that would fail is not run" '[ $rc -eq 0 ] && ! grep -q "ran$" "$W/log"'
check "each target is still built" 'grep -q "build linux/amd64" "$W/log" && grep -q "build darwin/arm64" "$W/log"'
check "nothing is linted" '[ ! -s "$W/lint-calls" ]'
run "$W/m"; rc=$?
check "without build-only the same test fails the gate" '[ $rc -ne 0 ] && grep -q "ran$" "$W/log"'
printf 'package main\n\nfunc broken() { undefined() }\n' > "$W/m/cmd/x/y_test.go"
run "$W/m" BUILD_ONLY=true; rc=$?
check "a test that does not compile still fails" '[ $rc -ne 0 ]'

echo "== a slow package or group warns before go test's 600s timeout"
# A package past 480s of its 600s gets a warning while there is still room.
# go is wrapped so a real go test run reports internal/q as having taken
# <secs> (\$SLOW_Q); everything else is the real go.
REAL_GO="$(command -v go)"
mkdir -p "$W/slowbin"
cat > "$W/slowbin/go" <<FAKE
#!/usr/bin/env bash
if [ "\$1" = test ] && [ -n "\${SLOW_Q:-}" ] && ! printf '%s\n' "\$@" | grep -qx -- -c; then
  set -o pipefail
  "$REAL_GO" "\$@" 2>&1 | sed -E "s#^((ok|FAIL)[[:space:]]+example.com/x/internal/q)	[0-9.]+s#\\1	\${SLOW_Q}s#"
  exit \$?
fi
exec "$REAL_GO" "\$@"
FAKE
chmod +x "$W/slowbin/go"
export MARK="$W/mark"
mkgroups "$W/g"
PATH="$W/slowbin:$PATH" run "$W/g" SLOW_Q=512.345; rc=$?
check "a package over 480s warns, naming it and its time" '[ $rc -eq 0 ] && grep -qx "::warning::go-ci: example.com/x/internal/q took 512s of the 600s test timeout" "$W/log" || { grep -E "internal/q|warning" "$W/log"; false; }'
mkgroups "$W/g"
PATH="$W/slowbin:$PATH" run "$W/g" SLOW_Q=479.9; rc=$?
check "a package under 480s does not warn" '[ $rc -eq 0 ] && grep -q "internal/q	479.9s" "$W/log" && ! grep -q "::warning::" "$W/log" || { grep -E "internal/q|warning" "$W/log"; false; }'
mkgroups "$W/g"
printf 'package q\n\nimport "testing"\n\nfunc TestQBoom(t *testing.T) { t.Fatal("boom in q") }\n' > "$W/g/internal/q/r_test.go"
PATH="$W/slowbin:$PATH" run "$W/g" SLOW_Q=530; rc=$?
check "a slow failing package warns and still fails the step" '[ $rc -ne 0 ] && grep -q "boom in q" "$W/log" && grep -q "::warning::go-ci: example.com/x/internal/q took 530s" "$W/log" && ! grep -q "all checks passed" "$W/log"'
mkgroups "$W/g"
printf '[./internal/p]\nall: *_test.go\n' > "$W/g/go-test-groups.txt"
PATH="$W/slowbin:$PATH" run "$W/g" SLOW_Q=500; rc=$?
check "with groups, a slow other package warns too" '[ $rc -eq 0 ] && grep -q "::warning::go-ci: example.com/x/internal/q took 500s of the 600s test timeout" "$W/log" || { tail -20 "$W/log"; false; }'
# A group's time is measured by the gate, so the threshold is lowered for the
# test (GO_CI_SLOW_SECS, a test seam) and the group's test sleeps past it.
mkgroups "$W/g"
printf 'package p\n\nimport (\n\t"testing"\n\t"time"\n)\n\nfunc TestSlow(_ *testing.T) { time.Sleep(2500 * time.Millisecond) }\n' > "$W/g/internal/p/d_test.go"
printf '[./internal/p]\nfast: a_test.go b*_test.go\nslow: c_test.go d_test.go\n' > "$W/g/go-test-groups.txt"
run "$W/g" GO_CI_SLOW_SECS=1; rc=$?
check "a group over the threshold warns, naming its package and group" '[ $rc -eq 0 ] && grep -Eq "^::warning::go-ci: p: slow took [0-9]+s of the 600s test timeout$" "$W/log" && ! grep -q "p: fast took" "$W/log" || { grep warning "$W/log"; false; }'
run "$W/g"; rc=$?
check "a group under 480s does not warn" '[ $rc -eq 0 ] && ! grep -q "::warning::" "$W/log"'

echo "== a limit on the time the tests take (TEST_LIMIT_SECS)"
run "$W/g" TEST_LIMIT_SECS=1; rc=$?
check "with groups, tests over the limit fail the gate" '[ $rc -ne 0 ] && grep -Eq "^::error::go-ci: the tests took [0-9]+s, over the limit of 1s: clear some out first$" "$W/log" || { tail -5 "$W/log"; false; }'
unset MARK
mkmod "$W/m" "$clean"
printf 'package main\n\nimport (\n\t"testing"\n\t"time"\n)\n\nfunc TestSleeps(_ *testing.T) { time.Sleep(1200 * time.Millisecond) }\n' > "$W/m/cmd/x/x_test.go"
mkdir -p "$W/m/cmd/y" && cp "$W/m/cmd/x/"*.go "$W/m/cmd/y/"
run "$W/m" TEST_LIMIT_SECS=2; rc=$? # neither package is over it alone
check "packages over the limit together fail the gate, with their time and the limit" '[ $rc -ne 0 ] && grep -Eq "^::error::go-ci: the tests took [0-9]+s, over the limit of 2s: clear some out first$" "$W/log" || { tail -5 "$W/log"; false; }'
run "$W/m" TEST_LIMIT_SECS=30; rc=$?
check "tests under the limit pass, and their time and the limit are printed" '[ $rc -eq 0 ] && grep -Eq "^go-ci: the tests took [0-9]+s, within the limit of 30s$" "$W/log" || { tail -5 "$W/log"; false; }'
run "$W/m" TEST_LIMIT_SECS=90s; rc=$?
check "a limit that is no number fails the gate" '[ $rc -ne 0 ] && grep -q "^::error::go-ci: the test limit must be a whole number" "$W/log" || { tail -5 "$W/log"; false; }'
run "$W/m"; rc=$?
check "with no limit the same tests pass, and their time is printed" '[ $rc -eq 0 ] && grep -Eq "^go-ci: the tests took [0-9]+s$" "$W/log" || { tail -5 "$W/log"; false; }'

# The gate deletes only the scratch dirs it made: with no groups file, a gtmp
# in the caller's environment is left alone.
mkmod "$W/k" "$clean"; mkdir -p "$W/keep"; : > "$W/keep/file"
run "$W/k" gtmp="$W/keep"; rc=$?
check "no groups file: a gtmp in the environment is not deleted" '[ $rc -eq 0 ] && [ -f "$W/keep/file" ]'

echo "== skills (the real skill-check beside go-ci)"
# The first step: a tracked SKILL.md pi cannot load fails the gate before Go.
export SKILL_CHECK_CACHE="$W/skc"
mkmod "$W/s" "$clean"; mkdir -p "$W/s/skills/billet"
printf -- '---\nname: billet\ndescription: Sets billet up. Use when the user says: set up billet\n---\n' > "$W/s/skills/billet/SKILL.md"
( cd "$W/s" && git init -q . && git add -A ) >/dev/null 2>&1; : > "$W/lint-calls"
run "$W/s"; rc=$?
check "a module with a broken SKILL.md fails the gate" '[ $rc -ne 0 ] && grep -q "::error file=skills/billet/SKILL.md,line=3::Nested mappings" "$W/log"'
check "the skills step runs before go vet and lint" '! grep -q "go vet" "$W/log" && [ ! -s "$W/lint-calls" ]'
printf -- '---\nname: billet\ndescription: "Sets billet up. Use when the user says: set up billet"\n---\n' > "$W/s/skills/billet/SKILL.md"
run "$W/s"; rc=$?
check "the same module with the skill fixed passes" '[ $rc -eq 0 ] && grep -q "1 SKILL.md files checked" "$W/log" || { tail -5 "$W/log"; false; }'
mkmod "$W/m" "$clean"; git -C "$W/m" init -q .
run "$W/m"; rc=$?
check "a repo with no SKILL.md skips the step and says so" '[ $rc -eq 0 ] && grep -q "no SKILL.md tracked" "$W/log"'
run "$W/s" SKILL_CHECK_DIR="$W/nowhere"; rc=$?
check "SKILL_CHECK_DIR names the skill-check to run" '[ $rc -ne 0 ] && grep -q "$W/nowhere" "$W/log"'

echo "== the family config itself (real golangci-lint)"
if [ -n "${REAL_GOLANGCI_LINT:-}" ]; then
  # Branch work in this family happens in <repo>/.worktrees/<branch>. The
  # family config must lint such a checkout, not exclude it (it once matched
  # any path containing .worktrees and reported "0 issues" for everything).
  wt="$W/repo/.worktrees/br"; mkdir -p "$wt/cmd/x" "$wt/web/node_modules/q"
  printf 'module example.com/x\n\ngo 1.22\n' > "$wt/go.mod"
  printf 'package main\n\nimport "os"\n\nfunc main() { os.Remove("x") }\n' > "$wt/cmd/x/main.go"
  printf 'package q\n\nimport "os"\n\nfunc F() { os.Remove("x") }\n' > "$wt/web/node_modules/q/q.go"
  ( cd "$wt" && git init -q . && "$REAL_GOLANGCI_LINT" run --config "$A/golangci.yml" --max-same-issues=0 ./... ) > "$W/log" 2>&1
  check "lints a checkout that lives under .worktrees/" 'grep -q "cmd/x/main.go:5" "$W/log"'
  check "still excludes node_modules" '! grep -q "node_modules/q/q.go" "$W/log"'
  # The family set is stricter than golangci's standard: errorlint must run.
  printf 'package main\n\nimport (\n\t"errors"\n\t"io"\n)\n\nfunc g() error { return errors.New("x") }\n\nfunc h() bool { return g() == io.EOF }\n\nvar _ = h()\n' > "$wt/cmd/x/el.go"
  ( cd "$wt" && "$REAL_GOLANGCI_LINT" run --config "$A/golangci.yml" --max-same-issues=0 ./... ) > "$W/log" 2>&1
  check "the family set includes errorlint" 'grep -q "errorlint" "$W/log" || { sed "s/^/      | /" "$W/log" | tail -5; false; }'
else
  echo "  (skipped: set REAL_GOLANGCI_LINT to the pinned golangci-lint)"
fi

echo "== the gate itself, with the real golangci-lint"
if [ -n "${REAL_GOLANGCI_LINT:-}" ]; then
  # Through ci.sh, not golangci-lint directly: the package list ci.sh hands the
  # linter must be one it can load. Import paths are not (it reports "0 issues"
  # after failing to type-check anything), so a planted finding must surface.
  mkmod "$W/r" 'package main

import (
	"errors"
	"io"
)

func g() error { return errors.New("x") }

func main() { _ = g() == io.EOF }'
  mkdir -p "$W/r/web/node_modules/dep"; printf 'package dep\n' > "$W/r/web/node_modules/dep/x.go"; git -C "$W/r" init -q
  ( cd "$W/r" && env PATH="$(dirname "$REAL_GOLANGCI_LINT"):$PATH" TARGETS=linux/amd64 RACE=false FAMILY_CONFIG="$A/golangci.yml" bash "$A/ci.sh" ) > "$W/log" 2>&1; rc=$?
  check "a real finding fails the gate and is reported" '[ $rc -ne 0 ] && grep -q "errorlint" "$W/log" || { tail -5 "$W/log"; false; }'
  mkmod "$W/r" "$clean"; mkdir -p "$W/r/internal/p"; printf 'package p\n\n// P is exported.\nfunc P() int { return 1 }\n' > "$W/r/internal/p/p.go"; git -C "$W/r" init -q
  ( cd "$W/r" && env PATH="$(dirname "$REAL_GOLANGCI_LINT"):$PATH" TARGETS=linux/amd64 RACE=false FAMILY_CONFIG="$A/golangci.yml" bash "$A/ci.sh" ) > "$W/log" 2>&1; rc=$?
  check "a clean multi-package module passes with no linter errors" '[ $rc -eq 0 ] && ! grep -q "level=error" "$W/log" || { tail -5 "$W/log"; false; }'
fi
# A linter that cannot load the code logs an error and still says "0 issues".
cat > "$W/bin/golangci-lint" <<FAKE
#!/usr/bin/env bash
echo "golangci-lint \$*" >> "$W/lint-calls"
case "\$1" in run) echo 'level=error msg="[linters_context] typechecking error: stat x: directory not found"'; echo "0 issues." ;; esac
exit 0
FAKE
mkmod "$W/m" "$clean"; run "$W/m"; rc=$?
check "a linter error fails the gate even when it reports 0 issues" '[ $rc -ne 0 ] && grep -qi "golangci-lint logged errors" "$W/log"'

echo; echo "passed $pass, failed $failn"
[ "$failn" -eq 0 ]
