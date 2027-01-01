#!/usr/bin/env bash
# Publishes every packaged tarball and its .sha256, and each EXTRA_ASSETS file
# with a .sha256 written here, to the family download contract:
# s3://<bucket>/dl/<tool>/<version>/<asset> (immutable, long TTL), then a
# signed receipt beside each (sign-receipts.sh). A version is write-once
# (dl-put.sh): what is already published is compared, never overwritten, so
# a re-run or an asset rebuild with the same files passes and one with
# different files fails.
# With PROMOTE=true (a created, non-prerelease release) it also writes
# /dl/<tool>/latest = the bare semver (short TTL) and invalidates it, but
# only when no release tag on origin (<prefix>X.Y.Z, the prefix being TAG
# without v$VERSION) is higher than VERSION: latest only moves up. A failed
# tag listing fails the step. An rc pre-release or an asset rebuild publishes
# no latest.
# With CREATED=true (any created release, trial or finished) it then does the
# same for /dl/<tool>/early = the newest version of either sort, X.Y.Z or
# X.Y.Z-rc.N. early only moves up too, but against the published early, not
# the tags: a trial version whose release failed leaves a tag. An early that
# can't be read or holds no version fails the step. A VERSION with any other
# suffix leaves early alone. An asset rebuild moves neither name.
# Both are written after every receipt, so neither names a version without them.
#
# Env: DL_TOOL, BUCKET, VERSION, RECEIPT_KEY_ARN, TAG (with PROMOTE=true), PROMOTE (true|false),
#      CREATED (true|false), DISTRIBUTION_ID (with PROMOTE=true or CREATED=true),
#      EXTRA_ASSETS (newline/space-separated globs, already in dist/).
set -euo pipefail
sum() { if command -v shasum >/dev/null; then shasum -a 256 "$@"; else sha256sum "$@"; fi; }
: "${DL_TOOL:?}" "${BUCKET:?}" "${VERSION:?}" "${RECEIPT_KEY_ARN:?RECEIPT_KEY_ARN is required: a /dl release publishes signed receipts}"
shopt -s nullglob
files=(dist/*.tar.gz)
[ ${#files[@]} -gt 0 ] || { echo "::error::go-release: no tarballs in dist/ to publish"; exit 1; }
# shellcheck source=go-release/assets.sh
source "$(dirname "${BASH_SOURCE[0]}")/assets.sh"
collect_assets "${files[@]}"
for f in ${extras[@]+"${extras[@]}"}; do
  ( cd dist && sum "$(basename "$f")" > "$(basename "$f").sha256" )
done
# shellcheck source=go-release/dl-put.sh
source "$(dirname "${BASH_SOURCE[0]}")/dl-put.sh"
# The sidecars go first: a version published with different files fails
# here, before any of this run's files is sent.
for f in "${assets[@]}"; do put_once "$f.sha256" --content-type text/plain; done
for f in "${assets[@]}"; do put_once "$f"; done
bash "$(dirname "${BASH_SOURCE[0]}")/sign-receipts.sh" "${assets[@]}"
# higher A B: A > B, comparing major, minor and patch numerically.
higher() {
  local IFS=. i; local -a a b
  read -r -a a <<<"$1"; read -r -a b <<<"$2"
  for i in 0 1 2; do
    if ((10#${a[i]} != 10#${b[i]})); then ((10#${a[i]} > 10#${b[i]})); return; fi
  done
  return 1
}
if [ "${PROMOTE:-false}" = true ]; then
  : "${DISTRIBUTION_ID:?DISTRIBUTION_ID is required to move latest}"
  semver='^[0-9]+\.[0-9]+\.[0-9]+$'
  [[ $VERSION =~ $semver ]] || { echo "::error::go-release: cannot promote '$VERSION': not a bare semver"; exit 1; }
  : "${TAG:?TAG is required to move latest}"
  # The tag prefix: v for v1.2.3, proj/v for proj/v1.2.3.
  [[ $TAG == *"v$VERSION" ]] || { echo "::error::go-release: TAG '$TAG' does not end with v$VERSION"; exit 1; }
  prefix="${TAG%"v$VERSION"}v"
  # ls-remote's pattern matches ref tails (refs/tags/v* also lists proj/v1.0.0),
  # so the exact <prefix>X.Y.Z filter below is what counts.
  refs="$(git ls-remote --tags --refs origin "refs/tags/${prefix}*")" \
    || { echo "::error::go-release: could not list the release tags on origin"; exit 1; }
  outranked=false
  while read -r _ ref; do
    [[ $ref == "refs/tags/$prefix"* ]] || continue
    v="${ref#"refs/tags/$prefix"}"
    if [[ $v =~ $semver ]] && higher "$v" "$VERSION"; then
      echo "not moving /dl/$DL_TOOL/latest: $prefix$v is higher"
      outranked=true
      break
    fi
  done <<<"$refs"
  if [ "$outranked" = false ]; then
    printf '%s' "$VERSION" | aws s3 cp - "s3://$BUCKET/dl/$DL_TOOL/latest" \
      --content-type text/plain --cache-control 'public,max-age=60,must-revalidate'
    aws cloudfront create-invalidation --distribution-id "$DISTRIBUTION_ID" --paths "/dl/$DL_TOOL/latest"
    echo "latest -> $VERSION"
  fi
else
  echo "not moving /dl/$DL_TOOL/latest (pre-release or asset rebuild)"
fi

# newer A B: A is newer than B. On the same X.Y.Z a finished version is newer
# than its trial versions, and a higher rc number is newer.
newer() {
  if higher "${1%%-*}" "${2%%-*}"; then return 0; fi
  if higher "${2%%-*}" "${1%%-*}"; then return 1; fi
  [[ $2 == *-rc.* ]] || return 1
  [[ $1 == *-rc.* ]] || return 0
  ((10#${1##*-rc.} > 10#${2##*-rc.}))
}
either='^[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$'
if [ "${CREATED:-false}" != true ]; then
  echo "not moving /dl/$DL_TOOL/early (asset rebuild)"
elif ! [[ $VERSION =~ $either ]]; then
  echo "not moving /dl/$DL_TOOL/early: $VERSION is not X.Y.Z or X.Y.Z-rc.N"
else
  : "${DISTRIBUTION_ID:?DISTRIBUTION_ID is required to move early}"
  url="s3://$BUCKET/dl/$DL_TOOL/early"
  mine="$(mktemp)"; theirs="$(mktemp)"
  printf '%s' "$VERSION" > "$mine"
  put_early() {
    aws s3 cp "$mine" "$url" "$@" \
      --content-type text/plain --cache-control 'public,max-age=60,must-revalidate'
  }
  # Create it first, then read it: the role has no s3:ListBucket, so reading a
  # missing early answers 403, the same as one it may not read.
  put_early --no-overwrite
  aws s3 cp "$url" - > "$theirs" \
    || { echo "::error::go-release: could not read $url back (the role needs s3:GetObject on dl/*)"; exit 1; }
  now="$(cat "$theirs")"
  [[ $now =~ $either ]] \
    || { echo "::error::go-release: /dl/$DL_TOOL/early holds no version; write the newest one there by hand and invalidate it (a re-run does not get this far)"; exit 1; }
  if newer "$now" "$VERSION"; then
    echo "not moving /dl/$DL_TOOL/early: $now is newer"
  else
    # Equal: created just now, or by an earlier run that may have stopped
    # before invalidating it.
    if newer "$VERSION" "$now"; then put_early; fi
    aws cloudfront create-invalidation --distribution-id "$DISTRIBUTION_ID" --paths "/dl/$DL_TOOL/early"
    echo "early -> $VERSION"
  fi
  rm -f "$mine" "$theirs"
fi
