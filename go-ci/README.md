# go-ci

The `.tools` family Go gate, one step for every Go repo:

1. skills: when the repo tracks a `SKILL.md`, [`skill-check`](../skill-check/README.md) from the same release fails on any one pi cannot load or warns about; a repo with none skips it
2. `gofmt` (ignores `node_modules`, `.worktrees`, `vendor`)
3. `go vet`
4. `golangci-lint` v2.14.0 (pinned in [`golangci-lint.lock`](golangci-lint.lock), checksum-verified). `config verify` runs first, because a config golangci-lint cannot parse falls back silently and lints nothing. The repo's `.golangci.yml` wins; otherwise the family default ([`golangci.yml`](golangci.yml): the standard linters).
5. `go test -count=1`, with `-race` [for a release](#what-a-change-gets): every test runs on every gate. Without `-count=1`, a warm build cache (setup-go's in CI, yours locally) lets Go replay a passing package's earlier result as `(cached)`, and the required check stops running those tests. A package listed in the repo's [`go-test-groups.txt`](#test-groups) runs as groups side by side instead.
6. `CGO_ENABLED=0 go build` for darwin/arm64, and [for a release](#what-a-change-gets) darwin/linux × arm64/amd64
7. third-party notices, [for a release](#what-a-change-gets): what [`go-release`](../go-release/README.md#third-party-notices) would write for each program in `cmd/`, so a dependency with no license, one we may not ship, or a page bundle missing from `third-party.json` fails the release's pull request, not the release. A repo with no program in `cmd/` skips it. It downloads the npm packages of embedded page bundles.

```yaml
jobs:
  ci:
    runs-on: ubuntu-26.04
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          fetch-depth: 2
      - uses: subaud-tools/tools-actions/go-ci@v0.43.0
```

## What a change gets

A change that leaves every `VERSION` file alone releases nothing. It gets the steps that find faults: skills, format, vet, lint, every test, and a build for a Mac (the tests build Linux). A change to a `VERSION` file, at the root or below, also gets the race check, a build for each system, and the third-party notices.

The gate compares with the parent commit, which for a pull request is its base: check out with `fetch-depth: 2`. With no parent commit to compare with, everything runs. `full: "true"` or `"false"` says it outright, and `race` or `targets`, when set, win. A repo that releases by tag and has no `VERSION` file never gets the rest by itself: set what it needs.

## Filling the build cache without testing

With `build-only: "true"` the step runs `go vet`, compiles and links every test program without running it, and builds as a pull request's gate does. It runs no test, no lint and no other check. It is for a job that skips code [`tested-tree`](../tested-tree/README.md) says already passed, when `actions/setup-go` found no cache: that action saves whatever is on disk at the end of the job, so a job that built nothing would save an almost empty cache for every later pull request.

## The same gate locally

`go-ci/local.sh` runs this gate on your machine at exactly the version your
`ci.yml` pins (it reads the `go-ci@vX.Y.Z` pin, fetches that version's gate,
family config, `golangci-lint.lock`, `skill-check`, notices check and Go picker into
`~/.cache/tools-actions/`, and installs the locked golangci-lint if yours
differs). It also runs the Go that CI installs, not the Go on your PATH: the
newest patch of the minor `go.mod` names ([`setup-go`](../setup-go/README.md)).
Offline, it uses the last version it found and says so. It sets `GOTOOLCHAIN`
to that version, so Go fetches it once; a `GOTOOLCHAIN` you set yourself is
kept. Every repo's justfile
calls it through one standard recipe. One thing differs from CI: it runs
what a change that releases nothing gets, whatever changed. `FULL=true just
gate` adds the other builds and the notices. Code that only runs on a Mac
(`*_darwin.go`) CI's Linux gate never runs: after changing such code to do
things side by side, look for races yourself.
`RACE=true just gate` looks for them here:

```just
# The family Go gate, at the tools-actions version ci.yml pins (same as CI).
gate:
    #!/usr/bin/env bash
    set -euo pipefail
    v="$(grep -oE 'go-ci@v[0-9]+\.[0-9]+\.[0-9]+' .github/workflows/ci.yml | head -1 | cut -d@ -f2)"
    f="${XDG_CACHE_HOME:-$HOME/.cache}/tools-actions/$v/go-ci/local.sh"
    [ -f "$f" ] || { mkdir -p "$(dirname "$f")"; curl -fsSL "https://raw.githubusercontent.com/subaud-tools/tools-actions/$v/go-ci/local.sh" -o "$f"; }
    bash "$f"
```

One full gate runs at a time on a machine, whatever repo it is for: side by
side they slow each other past Go's 600 seconds. The next one waits before its
first step and names the folder whose gate has the turn. The turn is a lock of
the system's (`lockf` on a Mac, `flock` on Linux), so it is free as soon as
that gate ends. Stop one with Ctrl-C or by its process group: killing only the
`lockf` process frees the turn while the gate goes on. A gate for some packages (`PACKAGES=./x just
gate`) and a plain `go test` don't wait. A `git push` opens its connection
before the pre-push hook runs, so give a push that may wait a longer time limit.

## Verify before connecting

Only repositories that opt in by installing the hook use this policy. Pin the
commands and hook to the same version of tools-actions.

- `bash go-ci/push.sh push REMOTE LOCAL_BRANCH REMOTE_BRANCH` takes two
  unqualified branch names and pushes with `--set-upstream`.
- `bash go-ci/push.sh push-tag REMOTE TAG` takes an existing unqualified tag
  name (for example, `scratch/v1.2.3`). It verifies the commit behind a
  lightweight or annotated tag and pushes the original tag to the same name
  without changing branch tracking. Tags that don't name a commit fail locally.
- Use ordinary `git push` for deletions. They require no project tests and
  don't change existing permissions or approval requirements.

Both commands run the chosen commit's `just verify` in a temporary detached
worktree without `PACKAGES`, `TARGETS`, `BUILD_ONLY` or `SKIP_LINT`. They clear
inherited `JUST_*` options and remove the temporary lint cache unless you
supplied your own cache path. Preparation, the queue, local race policy and
extra checks still come from that checkout. Failure, interruption or a changed
branch tip or tag object stops the attempt before connecting. Neither command
forces updates or follows additional tags. Both return Git's status and verify
afresh on retry.

In the pre-push hook, forward Git's update lines intact on stdin to
`bash go-ci/push.sh check` and propagate its exit status. Each outgoing branch
ID and each commit peeled from an outgoing tag ID must match
`TOOLS_VERIFIED_COMMIT`, set only for that Git invocation. A mismatch rejects
the entire push, even alongside a deletion. Other ref namespaces remain the
caller's policy. The hook runs no project tests. It guards against mistakes,
not deliberate bypass. Malformed or missing input fails too: if Git supplies no
updates, compare local and remote refs before retrying.

## Test groups

Go stops one package's tests at 600 seconds (`go test`'s default timeout). A
package whose tests run longer can be split into groups of its test files with
a `go-test-groups.txt` at the repo root:

```text
# internal/serve's tests, by area
[./internal/serve]
agents and sessions: agent*_test.go session*_test.go stalltold_test.go
publishing and sync: publish_test.go sync_test.go
```

A `[<package dir>]` line starts a package; each `<group name>: <pattern> ...`
line under it names a group and its test files by shell pattern, matched
against the file names in that directory. `#` starts a comment.

The test step then:

1. **checks the file before any test runs**: every `*_test.go` in a listed
   package must match exactly one group, and every pattern must match at least
   one test file. A new test file therefore has to be placed in a group before
   it can merge.
2. runs `go test` over every other package, as without the file,
3. builds each listed package's test binary once (`go test -c`, with `-race`
   when `race` is on) and runs it once per group, all groups at once, from the
   package's directory, with `-test.run '^(TestA|TestB|...)$'` built from the
   group's files' `Test`, `Fuzz` and `Example` functions (`TestMain` aside) and
   `-test.timeout=600s`, as `go test` would give it,
4. prints the other packages' output, then each group's in its own log group
   with its time (`serve: agents and sessions (162s)`), and fails the step if
   any of them failed.

Each group is its own process, so tests that set process-wide state (env
vars, package variables) never share one. A repo with no `go-test-groups.txt`
runs exactly as before.

Whether or not the repo has groups, a package (or a group) whose tests take
more than 480 seconds, 80% of the 600-second limit, gets a warning that never
fails the step: `::warning::go-ci: <package> took <N>s of the 600s test
timeout` (for a group, `serve: agents and sessions` in place of the package).
The fix is to split the package into groups here, not to raise `-timeout`.

## A limit on test time

With `test-limit: "90"` the gate fails when the tests take more than 90
seconds: `::error::go-ci: the tests took 104s, over the limit of 90s: clear
some out first`. It keeps a small set of tests small. The time is the sum of
the seconds `go test` reports for each package, and of each group's where the
repo has [groups](#test-groups), rounded up to a second. A group is timed in whole
seconds, so leave about a second of room for each. Packages that run side
by side each count in full, and building the tests doesn't count. Every run
that tests prints the sum (`go-ci: the tests took 62s`), so read it from a few
runs before you choose a limit. Without the input there is no limit; one that
isn't a whole number above zero fails the gate. `local.sh` sets none: the limit
is for GitHub's runners, and your machine's times differ.

## Skills

The skills step reads every tracked `SKILL.md` as pi does (pi's front-matter
split, the npm `yaml` package pi ships, pi's name and description rules) and
fails with the file, the line and pi's message, before any Go step runs: pi
skips a skill it cannot load with only a warning, so the gate is where it is
caught. It needs `node` and `npm` (GitHub's runners carry them; locally, the
ones pi runs on). There is no input: a repo with no `SKILL.md` runs nothing.
`local.sh` fetches the same version's `skill-check` beside the gate, so `just
verify` runs the same check as CI.

## Repo layouts the gate handles

- **Go source under `node_modules`** (an npm dependency can ship some) is left
  out of vet, lint, test and build when `packages` is `./...`.
- **Worktrees of a bare repository** (galley's layout) build: the gate sets
  `-buildvcs=false`, since versions are stamped through `-ldflags`.
- **A golangci-lint that logs an error fails the gate**, even if it reports
  "0 issues": it may not have loaded the code.
- **Locally, each checkout gets its own golangci-lint cache** (worktrees of one
  module otherwise report each other's findings). Set `GOLANGCI_LINT_CACHE` to
  override.

Inputs: `packages` (default `./...`), `full`, `race`, `targets`, `lint`, `test-limit`, `build-only`, `setup-go`, `go-version-file`.
