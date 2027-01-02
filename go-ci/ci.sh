#!/usr/bin/env bash
# The family Go gate, in order: skills (every tracked SKILL.md loads in pi),
# gofmt, go vet, golangci-lint (config verified
# first, because a config golangci-lint cannot parse falls back silently and
# lints nothing), go test (-race, -count=1: never cached; a package listed in
# the repo's go-test-groups.txt runs as groups side by side), a
# CGO_ENABLED=0 build per release target, and the third-party notices a
# release would write for each program in cmd/ (go-release/notices.sh), so what
# would stop the release stops the pull request.
#
# While the version in VERSION is released already (origin has its tag), merging
# releases nothing, and the change gets what finds faults: no race check, one
# build (a Mac's; the tests build this system's) and no notices. A version not
# released yet gets everything, also in the change after a release that failed,
# and so does a repo with no VERSION file, or an origin that can't be asked. FULL
# says it outright; RACE and TARGETS, when set, win over both.
#
# BUILD_ONLY=true fills the build cache instead: go vet, the test programs
# compiled and linked but not run, and the cross-builds. No other step.
#
# Env: BUILD_ONLY (true|false), FULL (true|false; empty: as above), PACKAGES (default ./..., minus anything under node_modules), RACE (true|false), TARGETS, FAMILY_CONFIG
#      (used when the repo has no .golangci.yml/.golangci.yaml), SKIP_LINT,
#      SKILL_CHECK_DIR (default: the skill-check beside this script's directory),
#      NOTICES_SH (default: go-release/notices.sh beside this script's directory),
#      NOTICES_CACHE (its npm downloads),
#      SKILL_CHECK_CACHE (skill-check's npm install; see skill-check/run.sh),
#      TEST_LIMIT_SECS (the most seconds the tests may take together; empty: no limit).
set -euo pipefail
test_limit="${TEST_LIMIT_SECS:-}"
# First: a limit that isn't a number would never limit anything.
[ -z "$test_limit" ] || [[ "$test_limit" =~ ^[1-9][0-9]*$ ]] || {
  echo "::error::go-ci: the test limit must be a whole number of seconds above zero, not '$test_limit'"; exit 1; }
skill_check="${SKILL_CHECK_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/skill-check}"
notices_sh="${NOTICES_SH:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/go-release/notices.sh}"
# Versions are stamped through -ldflags, never by Go's VCS stamping, which
# fails in a worktree whose repository is bare (exit status 128).
export GOFLAGS="${GOFLAGS:+$GOFLAGS }-buildvcs=false"
pkgs="${PACKAGES:-./...}"
if [ "$pkgs" = ./... ]; then
  # ./... includes Go source an npm dependency ships under node_modules; that
  # is not the repo's code. List first (a failure here must fail the gate),
  # then filter. Relative directories, not import paths: golangci-lint takes
  # import paths as directories, fails to load them, and says "0 issues".
  listed="$(go list -e -f '{{.Dir}}' ./...)"
  pkgs="$(printf '%s\n' "$listed" | grep -v '/node_modules/' | sed "s#^$PWD\$#.#; s#^$PWD/#./#" || true)"
  [ -n "$pkgs" ] || { echo "::error::go-ci: no Go packages found"; exit 1; }
fi
full="${FULL:-}"
if [ "${BUILD_ONLY:-false}" = true ]; then
  full="${full:-false}" # the cache is for pull requests
elif [ -z "$full" ]; then
  # The same question release-version asks before it releases. Any doubt means
  # everything.
  full=true
  if [ -s VERSION ] && git ls-remote --exit-code origin "refs/tags/v$(tr -d '[:space:]' < VERSION)" >/dev/null 2>&1; then full=false; fi
fi
case "$full" in true|false) ;; *) echo "::error::go-ci: full is true or false, not '$full'"; exit 1 ;; esac
if [ "$full" = true ]; then
  race_on="${RACE:-true}" targets="${TARGETS:-darwin/arm64 darwin/amd64 linux/amd64 linux/arm64}"
  echo "go-ci: everything, as for a release"
else
  race_on="${RACE:-false}" targets="${TARGETS:-darwin/arm64}"
  echo "go-ci: nothing is released: the tests without the race check unless asked for, a build for $targets, no notices"
fi
step() { echo "::group::$1"; }
end() { echo "::endgroup::"; }

build_only="${BUILD_ONLY:-false}"

if [ "$build_only" != true ]; then
step skills
# First, before any Go: a SKILL.md pi cannot load is skipped by pi with only a
# warning, so the gate fails on it here (skill-check/README.md).
if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  echo "go-ci: not a git repository, no skills checked"
elif [ -n "$(git ls-files -- '*SKILL.md')" ]; then
  [ -f "$skill_check/run.sh" ] || { echo "::error::go-ci: no skill-check at $skill_check"; exit 1; }
  bash "$skill_check/run.sh"
else
  echo "go-ci: no SKILL.md tracked, no skills to check"
fi
end

step gofmt
unformatted="$(find . -name '*.go' -not -path '*/node_modules/*' -not -path '*/.worktrees/*' \
  -not -path '*/vendor/*' -not -path './.git/*' -print0 | xargs -0 gofmt -l)"
if [ -n "$unformatted" ]; then
  echo "::error::go-ci: gofmt needed:"; echo "$unformatted"; exit 1
fi
end

fi

step "go vet"
# shellcheck disable=SC2086  # PACKAGES is a list
go vet $pkgs || { echo "::error::go-ci: go vet failed"; exit 1; }
end

if [ "$build_only" != true ] && [ "${SKIP_LINT:-false}" != true ]; then
  step golangci-lint
  config=""
  for c in .golangci.yml .golangci.yaml; do [ -f "$c" ] && { config="$c"; break; }; done
  config="${config:-${FAMILY_CONFIG:?}}"
  golangci-lint config verify --config "$config"
  # No caps: golangci-lint's defaults report at most 50 findings per linter
  # (and 3 of any one kind), which hid three quarters of a repo's findings.
  lintlog="$(mktemp)"
  lrc=0
  # shellcheck disable=SC2086  # PACKAGES is a list
  golangci-lint run --config "$config" --max-issues-per-linter=0 --max-same-issues=0 $pkgs 2>&1 | tee "$lintlog" || lrc=$?
  # A linter that cannot load the code logs level=error and can still report
  # "0 issues" and exit 0: a gate that stopped looking must not pass.
  if grep -q 'level=error' "$lintlog"; then
    rm -f "$lintlog"; echo "::error::go-ci: golangci-lint logged errors (above); it may not have linted the code"; exit 1
  fi
  rm -f "$lintlog"; [ "$lrc" -eq 0 ] || exit "$lrc"
  end
fi

step "go test"
race=(); [ "$race_on" = true ] && race=(-race)
# -count=1: a required gate must run every test. A warm build cache (setup-go's,
# or yours locally) enables Go's test-result cache, which replays a passing
# package's earlier result as "(cached)" instead of running its tests.
# Only the scratch dir made below is ever deleted, never one named in the
# caller's environment.
# go test stops a package at 600s; a package or group past 80% of it gets a
# warning (never a failure) while there is still room to split it into groups.
# GO_CI_SLOW_SECS lowers the threshold for go-ci's own tests only.
timeout_secs=600
slow_secs="${GO_CI_SLOW_SECS:-$((timeout_secs * 4 / 5))}"
# The seconds of every package and group, added up in milliseconds.
test_ms=0
# slow <name> <secs>: adds secs to the sum, and warns when over the threshold.
slow() {
  [[ "$2" =~ ^[0-9]+(\.[0-9]+)?$ ]] || return 0
  test_ms="$(awk -v a="$test_ms" -v s="$2" 'BEGIN { printf "%.0f", a + s * 1000 }')"
  awk -v s="$2" -v t="$slow_secs" 'BEGIN { exit !(s > t) }' || return 0
  echo "::warning::go-ci: $1 took ${2%%.*}s of the ${timeout_secs}s test timeout"
}
# test_time: prints the sum, rounded up to a second; fails when over the limit.
# It is the tests' own time: building them isn't in it.
test_time() {
  local n=$(((test_ms + 999) / 1000))
  if [ -z "$test_limit" ]; then echo "go-ci: the tests took ${n}s"; return 0; fi
  if [ "$n" -gt "$test_limit" ]; then
    echo "::error::go-ci: the tests took ${n}s, over the limit of ${test_limit}s: clear some out first"; return 1
  fi
  echo "go-ci: the tests took ${n}s, within the limit of ${test_limit}s"
}
# warn_slow <go test log>: each package's "ok|FAIL<tab><pkg><tab><secs>s" line
# (the secs can have " [no tests to run]" after them).
warn_slow() {
  while IFS=$'\t' read -r st p s _; do
    st="${st%% *}"
    if [ "$st" = ok ] || [ "$st" = FAIL ]; then slow "$p" "${s%%s*}"; fi
  done < "$1"
}
gtmp=""
if [ "$build_only" = true ]; then
  # -exec true: go compiles and links each test program, then runs `true` in
  # its place, so the cache holds what a real run would leave.
  # shellcheck disable=SC2086
  go test -count=1 -exec true ${race[@]+"${race[@]}"} $pkgs
  end
elif [ ! -f go-test-groups.txt ]; then
  tlog="$(mktemp)"; trc=0
  # shellcheck disable=SC2086
  go test -count=1 ${race[@]+"${race[@]}"} $pkgs 2>&1 | tee "$tlog" || trc=$?
  warn_slow "$tlog"; rm -f "$tlog"
  end
  test_time || [ "$trc" -ne 0 ] || trc=1
  [ "$trc" -eq 0 ] || exit "$trc"
else
  # go-test-groups.txt: a package too slow for Go's 600s per-package limit runs
  # as groups of its test files, side by side, each group its own process (a
  # package's tests may share process-wide state, so groups never share one).
  # Format:
  #   [<package dir>]
  #   <group name>: <file pattern> ...
  # with # comments. Every *_test.go in a grouped package is in exactly one
  # group, and every pattern matches a test file, or the gate fails here.
  gtmp="$(mktemp -d)"; trap 'rm -rf "$gtmp"' EXIT
  g_dir=(); g_name=(); g_pats=(); dirs=(); dir=""; n=0
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n+1)); line="${line%%#*}"
    line="$(printf '%s' "$line" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
    [ -n "$line" ] || continue
    if [[ "$line" =~ ^\[(.+)\]$ ]]; then
      dir="${BASH_REMATCH[1]%/}"; case "$dir" in .|./*) ;; *) dir="./$dir" ;; esac
      [ -d "$dir" ] || { echo "::error::go-ci: go-test-groups.txt:$n: no directory $dir"; exit 1; }
      for d in ${dirs[@]+"${dirs[@]}"}; do
        [ "$d" != "$dir" ] || { echo "::error::go-ci: go-test-groups.txt:$n: $dir listed twice"; exit 1; }
      done
      dirs+=("$dir")
    elif [[ "$line" == *:* ]]; then
      [ -n "$dir" ] || { echo "::error::go-ci: go-test-groups.txt:$n: a group before any [<package dir>]"; exit 1; }
      name="$(printf '%s' "${line%%:*}" | sed 's/[[:space:]]*$//')"; pats="${line#*:}"
      [ -n "$name" ] && [ -n "${pats// /}" ] || { echo "::error::go-ci: go-test-groups.txt:$n: a group needs a name and file patterns"; exit 1; }
      g_dir+=("$dir"); g_name+=("$name"); g_pats+=("$pats")
    else
      echo "::error::go-ci: go-test-groups.txt:$n: not [<package dir>] or <group>: <patterns>: $line"; exit 1
    fi
  done < go-test-groups.txt

  # The check, before any test runs: each test file in one group exactly, and
  # each pattern matching at least one test file. Each group's -run pattern is
  # built from its files' test, fuzz and example function names.
  bad=0; g_run=()
  for d in ${dirs[@]+"${dirs[@]}"}; do
    files=(); for f in "$d"/*_test.go; do [ -f "$f" ] && files+=("${f##*/}"); done
    [ "${#files[@]}" -gt 0 ] || { echo "::error::go-ci: go-test-groups.txt: $d has no test files"; bad=1; continue; }
    for f in "${files[@]}"; do
      in=""; c=0
      for i in "${!g_dir[@]}"; do
        [ "${g_dir[$i]}" = "$d" ] || continue
        set -f; read -r -a pa <<< "${g_pats[$i]}"; set +f
        for p in "${pa[@]}"; do
          # shellcheck disable=SC2053  # a pattern on purpose
          if [[ "$f" == $p ]]; then in="$in${in:+; }${g_name[$i]}"; c=$((c+1)); break; fi
        done
      done
      [ "$c" -ne 0 ] || { echo "::error::go-ci: $d/$f is in no group of go-test-groups.txt"; bad=1; }
      [ "$c" -le 1 ] || { echo "::error::go-ci: $d/$f is in more than one group of go-test-groups.txt: $in"; bad=1; }
    done
  done
  for i in "${!g_dir[@]}"; do
    d="${g_dir[$i]}"; names=()
    set -f; read -r -a pa <<< "${g_pats[$i]}"; set +f
    for p in "${pa[@]}"; do
      hit=0
      for f in "$d"/*_test.go; do
        # shellcheck disable=SC2053
        [ -f "$f" ] && [[ "${f##*/}" == $p ]] || continue
        hit=1
        while IFS= read -r t; do [ "$t" = TestMain ] || names+=("$t"); done \
          < <(sed -nE 's/^func ((Test|Fuzz|Example)[A-Za-z0-9_]*)\(.*/\1/p' "$f")
      done
      [ "$hit" -eq 1 ] || { echo "::error::go-ci: go-test-groups.txt: $d group ${g_name[$i]}: $p matches no test file"; bad=1; }
    done
    if [ "${#names[@]}" -gt 0 ]; then g_run+=("^($(IFS='|'; echo "${names[*]}"))\$"); else g_run+=(""); fi
  done
  [ "$bad" -eq 0 ] || exit 1

  # The other packages: one go test, as without groups, beside the groups.
  # shellcheck disable=SC2086  # PACKAGES is a list
  listed="$(go list -e -f '{{.Dir}}' $pkgs)"
  rest=()
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    p="$(printf '%s' "$p" | sed "s#^$PWD\$#.#; s#^$PWD/#./#")"; p="${p%/}"
    case "$p" in .|./*|/*) ;; *) p="./$p" ;; esac
    keep=1; for d in "${dirs[@]}"; do [ "$p" != "$d" ] || keep=0; done
    [ "$keep" -eq 0 ] || rest+=("$p")
  done <<< "$listed"
  rest_pid=""
  if [ "${#rest[@]}" -gt 0 ]; then
    ( go test -count=1 ${race[@]+"${race[@]}"} "${rest[@]}" > "$gtmp/rest.log" 2>&1; echo $? > "$gtmp/rest.rc" ) &
    rest_pid=$!
  fi

  # Each grouped package's test binary, built once, run once per group from
  # the package's directory, all groups at once. A binary run directly has no
  # default timeout (go test's is 600s), so each group gets go test's.
  pids=(); build_failed=0
  for k in "${!dirs[@]}"; do
    d="${dirs[$k]}"; bin="$gtmp/pkg$k.test"
    echo "go-ci: building $d's test binary"
    if ! go test -count=1 ${race[@]+"${race[@]}"} -c -o "$bin" "$d"; then
      echo "::error::go-ci: building $d's tests failed"; build_failed=1; continue
    fi
    for i in "${!g_dir[@]}"; do
      [ "${g_dir[$i]}" = "$d" ] || continue
      if [ -z "${g_run[$i]}" ]; then
        echo "::warning::go-ci: ${d##*/} group ${g_name[$i]}: its files have no tests; nothing to run"; continue
      fi
      ( s=$SECONDS; rc=0
        cd "$d" && "$bin" -test.paniconexit0 -test.count=1 -test.timeout="${timeout_secs}s" -test.run "${g_run[$i]}" > "$gtmp/g$i.log" 2>&1 || rc=$?
        echo "$rc $((SECONDS-s))" > "$gtmp/g$i.rc" ) &
      pids+=("$i:$!")
    done
  done
  end

  failed=$build_failed
  if [ -n "$rest_pid" ]; then
    wait "$rest_pid" || true
    echo "::group::go test (packages not in go-test-groups.txt)"; cat "$gtmp/rest.log"; end
    warn_slow "$gtmp/rest.log"
    [ "$(cat "$gtmp/rest.rc" 2>/dev/null)" = 0 ] || { echo "::error::go-ci: go test failed"; failed=1; }
  fi
  for e in ${pids[@]+"${pids[@]}"}; do
    i="${e%%:*}"; wait "${e#*:}" || true
    read -r rc secs < "$gtmp/g$i.rc" || { rc=1; secs="?"; }
    label="${g_dir[$i]##*/}: ${g_name[$i]}"
    echo "::group::$label (${secs}s)"; cat "$gtmp/g$i.log"; end
    slow "$label" "$secs"
    [ "$rc" = 0 ] || { echo "::error::go-ci: test group $label failed (exit $rc)"; failed=1; }
  done
  test_time || failed=1
  [ "$failed" -eq 0 ] || exit 1
fi

step "cross-build"
out="$(mktemp -d)"; trap 'rm -rf "$out" ${gtmp:+"$gtmp"}' EXIT
# -o <dir>/ builds every main package into a scratch dir (never the tree), but
# refuses a package set with no main package ("no main packages to build"). A
# library is built without -o instead, which compiles every package and writes
# nothing, so it is cross-built all the same.
# shellcheck disable=SC2086
if [ -n "$(go list -f '{{if eq .Name "main"}}main{{end}}' $pkgs)" ]; then outflag=(-o "$out/"); else outflag=(); fi
for target in $targets; do
  echo "build $target"
  # shellcheck disable=SC2086
  CGO_ENABLED=0 GOOS="${target%/*}" GOARCH="${target#*/}" go build ${outflag[@]+"${outflag[@]}"} $pkgs
done
end

if [ "$build_only" = true ]; then echo "go-ci: built, nothing tested"; exit 0; fi

if [ "$full" != true ]; then echo "go-ci: all checks passed"; exit 0; fi

step "third-party notices"
programs=""
if [ -d cmd ]; then
  listed="$(go list -f '{{if eq .Name "main"}}{{.Dir}}{{end}}' ./cmd/...)"
  while IFS= read -r d; do
    [ -z "$d" ] || programs="$programs$(basename "$d")=./${d#"$PWD"/}"$'\n'
  done <<< "$listed"
fi
if [ -n "$programs" ]; then
  [ -f "$notices_sh" ] || { echo "::error::go-ci: no notices.sh at $notices_sh"; exit 1; }
  BINARIES="$programs" VERSION=0 TARGETS="$targets" \
    NOTICES_OUT="$out/notices" bash "$notices_sh"
else
  echo "go-ci: no program in cmd/, no notices to check"
fi
end
echo "go-ci: all checks passed"
