# release-version

Resolves what a Go tool's release run does: tag, bare semver, the commit and
date to stamp, and create / prerelease / skip. Feed its outputs to
[`go-release`](../go-release/README.md).

| Mode | Trigger | Result |
|---|---|---|
| `version-file` | push to the release branch | `v<VERSION>`; **skip** if tag `v<VERSION>` is on `origin` |
| `version-file` | `workflow_dispatch`, `next: X.Y.Z` | `v<next>-rc.<run>` **pre-release** (never `latest`); **fails** unless `next` is a plain `X.Y.Z` newer than `VERSION` |
| `version-file` | `workflow_dispatch`, neither | `v<VERSION>-rc.<run>` **pre-release**; **fails** if `v<VERSION>` is on `origin`, since a pre-release of it would be older |
| `version-file` | `workflow_dispatch`, `tag: vX.Y.Z` | rebuild that release's assets (`create=false`); `next` is ignored |
| `prefixed-tag` | push of `<tool>/vX.Y.Z` | one tool's release; a `-` in the version = pre-release |

```yaml
- uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
- id: rel
  uses: subaud-tools/tools-actions/release-version@v0.39.0
  with:
    mode: version-file
    dispatch-tag: ${{ inputs.tag }}
    next: ${{ inputs.next }}
```

Released means the tag `v<VERSION>` is on `origin` (`git ls-remote`), so a
repo that publishes with `go-release`'s `github-release: "false"` (no GitHub
release, only the tag) skips as well. Not being able to read `origin` fails the
job rather than re-cutting or silently skipping a release. The `github-token`
input is unused since v0.15.0 and kept so existing callers don't break.
