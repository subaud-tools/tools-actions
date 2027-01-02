# setup-go: the newest Go of go.mod's minor

Installs Go for a job: the newest stable patch of the minor version `go.mod` names. With `go 1.26.4` in `go.mod`, a job gets 1.26.12 once that is out. Tests and releases take Go's fixes, security fixes included, without anyone raising a number.

`actions/setup-go` with `go-version-file: go.mod` installs exactly the version in the file when it names a patch, so a repo stays on that patch until someone edits it. A bare `go 1.26` avoids that, but Go refuses it in a module with a dependency that asks for `1.26.0`.

```yaml
- uses: subaud-tools/tools-actions/setup-go@v0.43.0
```

- **Moving to the next minor** is a change to `go.mod`'s `go` line.
- **Holding one version**, when a new patch breaks something: add `toolchain go1.26.11` to `go.mod`. It is used exactly as written. It must be newer than the `go` line: Go refuses a `toolchain` line equal to it, so lower the `go` line first when the version to hold is the one it names. Remove the line to follow the newest again.
- **When Go's version list (go.dev) can't be read**, the step fails after three retries. It never goes on with an older Go.

Inputs: `go-version-file` (default `go.mod`), `cache` (default `true`, passed to `actions/setup-go`). Outputs: `go-version`, `cache-hit`.

The first run after a new patch builds without a cache, because `actions/setup-go` keeps one cache per Go version.

**Moving a repo to this action:** change its `actions/setup-go` steps in the same pull request as its tools-actions pins. With the pins alone, `go-ci/local.sh` and `go-release` already take the newest Go while CI's own steps stay on the version in `go.mod`. The file must be a `go.mod`; `.go-version` and `.tool-versions` aren't read.

`go-ci`, `go-release` and `setup-release` pick Go the same way when they set it up themselves, and `go-ci/local.sh` runs the same version on your machine. Offline, `local.sh` uses the last version it found and says so.
