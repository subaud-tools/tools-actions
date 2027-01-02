# setup-release

Publishes a release with no program: a setup bundle you already built, and nothing else, to the family download contract. kempt installs such a release from a `download` step with `setup = true` and no `bin` (kempt 0.129.0 and newer): it reads `/dl/<tool>/latest` (or a pinned version) and fetches and verifies only the bundle. A diazo kind is one: its bundle's managed files place the kind's two files in diazo's packages folder.

It builds, signs and notarizes nothing and makes no GitHub release. It runs in your job, so your `release` environment's variables and your job's OIDC identity are used as they are.

| Step | What it guarantees |
|---|---|
| receipt key | fails first, before anything else, without `receipt-key-arn` (go-release's `require-receipt-key.sh`) |
| bundle | `bundle` must be a non-empty gzipped tar, and `tool` letters, digits, `.` `_` `+` `-` only; otherwise it fails before anything is sent |
| `/dl` | `/dl/<tool>/<version>/<tool>_setup.tar.gz` (whatever the bundle's own name), its `.sha256` (two-space shasum, bare asset name), `.receipt` and `.receipt.sig`, immutable and write-once; then `/dl/<tool>/latest` (bare semver, 60 s) and a CloudFront invalidation **only** for a created, non-prerelease release that no release tag on origin (`<prefix>X.Y.Z`, `-rc` tags not counted) outranks; then `/dl/<tool>/early` (the newest version, trial or finished) for every created release newer than what it holds |

The `/dl` step is go-release's `publish-dl.sh`, run as it is: the receipts, the write-once rule and how `latest` and `early` move are exactly go-release's (see [go-release's Receipts](../go-release/README.md#receipts), [latest and early](../go-release/README.md#latest-and-early) and [A published version is write-once](../go-release/README.md#a-published-version-is-write-once)), and its error lines start `go-release:`. The bundle is staged alone in a `dist/` of its own, so nothing else in your checkout (your own `dist/` included) is published; the release tags are read from your checkout's `origin`.

## Inputs

| Input | Required | Default | What |
|---|---|---|---|
| `bundle` | yes | | Path of the built setup bundle, relative to the checkout |
| `tool` | yes | | Tool name in `/dl/<tool>/`: the `tool` of kempt's download step |
| `tag` | yes | | The release tag (`v1.2.3` or `<tool>/v1.2.3`); it must end with `v<version>` |
| `version` | yes | | Bare semver (`1.2.3`, `1.2.3-rc.1`) |
| `create` | yes | | `"true"` for a new release; `"false"` (a re-publish) never moves `latest` or `early` |
| `prerelease` | yes | | `"true"` never moves `latest`; it still moves `early` |
| `dl-role-arn` | yes | | IAM role the job assumes (OIDC) to write the downloads bucket |
| `dl-bucket` | yes | | Downloads bucket |
| `dl-distribution-id` | yes | | CloudFront distribution to invalidate `/dl/<tool>/latest` and `/dl/<tool>/early` on |
| `receipt-key-arn` | yes | | KMS key that signs the receipts: `${{ vars.RELEASE_RECEIPT_KEY_ARN }}` |
| `setup-go` | no | `"true"` | Install Go (the receipt check is built with it); `"false"` if your job already did |
| `go-version-file` | no | `go.mod` | The go.mod whose Go to install ([`setup-go`](../setup-go/README.md)) |
| `aws-region` | no | `us-east-1` | Region for the downloads role |

The role needs what go-release's does for `/dl`: write and read `dl/*` in the bucket, `kms:Sign` and `kms:GetPublicKey` on the receipt key, and the invalidation.

## Usage

One tool per tag (`<tool>/vX.Y.Z`), as in a repo of several kinds. release-version's `prefixed-tag` mode wants a `cmd/<tool>` folder, which a repo of bundles has not, so this job reads the pushed tag itself:

```yaml
on:
  push: { tags: ["*/v*"] }
permissions: { contents: read, id-token: write }
jobs:
  release:
    runs-on: ubuntu-26.04
    environment: release
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
      - id: rel
        shell: bash
        run: |
          tag="$GITHUB_REF_NAME" tool="${GITHUB_REF_NAME%%/v*}" version="${GITHUB_REF_NAME#*/v}"
          [[ $tool =~ ^[a-z][a-z0-9-]*$ && $version =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || { echo "::error::not a <tool>/vX.Y.Z tag: $tag"; exit 1; }
          prerelease=false; [[ $version == *-* ]] && prerelease=true
          printf 'tag=%s\ntool=%s\nversion=%s\nprerelease=%s\n' "$tag" "$tool" "$version" "$prerelease" >> "$GITHUB_OUTPUT"
      - env: { TOOL: "${{ steps.rel.outputs.tool }}" }
        run: bash release/build-bundle.sh "$TOOL" build/bundle.tar.gz
      - uses: subaud-tools/tools-actions/setup-release@v0.42.0
        with:
          bundle: build/bundle.tar.gz
          tool: ${{ steps.rel.outputs.tool }}
          tag: ${{ steps.rel.outputs.tag }}
          version: ${{ steps.rel.outputs.version }}
          create: "true"
          prerelease: ${{ steps.rel.outputs.prerelease }}
          dl-role-arn: ${{ vars.EXAMPLE_RELEASE_ROLE_ARN }}
          dl-bucket: ${{ vars.EXAMPLE_DOWNLOADS_BUCKET }}
          dl-distribution-id: E0000000000000
          receipt-key-arn: ${{ vars.RELEASE_RECEIPT_KEY_ARN }}
```

Pin `subaud-tools/tools-actions/setup-release@vX.Y.Z`, never a branch.

## Why it runs go-release's scripts

The action calls `../go-release/require-receipt-key.sh` and `../go-release/publish-dl.sh` relative to its own directory, which is the same checkout of this repo at the same tag, so there is one copy of how the family publishes to `/dl`. A change to those scripts changes this action too, and CI runs this action's tests in the go-release job.

## Tests

`bash setup-release/tests/test.sh` (needs Go): runs `publish.sh` against a fake bucket and a fake KMS that signs with a real Ed25519 key, with a real git origin holding the release tags.
