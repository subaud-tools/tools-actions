#!/usr/bin/env bash
# Publishes a release with no program: the setup bundle BUNDLE, already built,
# as /dl/<tool>/<version>/<tool>_setup.tar.gz with its .sha256, receipt and
# signature, then (PROMOTE=true) /dl/<tool>/latest and (CREATED=true)
# /dl/<tool>/early. Everything after staging is
# go-release's publish-dl.sh, run as it is: the same write-once versions,
# receipts signed by the family key, a latest that only moves up against the
# release tags on the caller's origin, and an early that only moves up against
# the published one.
#
# The bundle is staged alone in a dist/ of its own, so nothing else in the
# caller's checkout is published; git reads the caller's repo through GIT_DIR.
#
# Run from the caller's checkout.
# Env: BUNDLE, DL_TOOL, BUCKET, VERSION, TAG, PROMOTE, CREATED,
#      DISTRIBUTION_ID, RECEIPT_KEY_ARN (all as publish-dl.sh takes them). Needs go and aws.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
: "${DL_TOOL:?}" "${BUCKET:?}" "${VERSION:?}" "${RECEIPT_KEY_ARN:?RECEIPT_KEY_ARN is required: a /dl release publishes signed receipts}"
[ -n "${BUNDLE:-}" ] || { echo "::error::setup-release: the bundle input is empty"; exit 1; }
[ -f "$BUNDLE" ] && [ -s "$BUNDLE" ] || { echo "::error::setup-release: no setup bundle at $BUNDLE"; exit 1; }
tar -tzf "$BUNDLE" >/dev/null 2>&1 || { echo "::error::setup-release: $BUNDLE is not a gzipped tar"; exit 1; }
plain='^[A-Za-z0-9._+-]+$'
[[ $DL_TOOL =~ $plain ]] || { echo "::error::setup-release: tool '$DL_TOOL': letters, digits, . _ + - only"; exit 1; }

stage="$(mktemp -d)"; trap 'rm -rf "$stage"' EXIT
mkdir "$stage/dist"
asset="dist/${DL_TOOL}_setup.tar.gz"
cp "$BUNDLE" "$stage/$asset"
if git_dir="$(git rev-parse --absolute-git-dir 2>/dev/null)"; then export GIT_DIR="$git_dir"; fi
cd "$stage"
EXTRA_ASSETS="$asset" bash "$here/../go-release/publish-dl.sh"
