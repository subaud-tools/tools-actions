#!/usr/bin/env bash
# Resolves what a release run should do and writes it to $GITHUB_OUTPUT:
#   tag, version, tool (prefixed-tag only), commit, date, create, prerelease, skip
#
# MODE=version-file (kempt, muster, galley, hail): the VERSION file is the knob.
#   push:               tag v<VERSION>; skip if that tag is already on origin.
#   workflow_dispatch:  DISPATCH_TAG empty -> pre-release v<NEXT>-rc.<run>, or
#                       v<VERSION>-rc.<run> with no NEXT (never "latest",
#                       never collides with the version published later).
#                       NEXT must be newer than VERSION; with no NEXT, VERSION
#                       must not be released: an rc sorts before its version;
#                       DISPATCH_TAG set   -> rebuild that existing release's
#                       assets (create=false).
# MODE=prefixed-tag (tackle): the pushed tag is <tool>/v<semver>; the tool must
#   exist at cmd/<tool>. A version with a '-' is a pre-release.
#
# Env: MODE, EVENT, DISPATCH_TAG, NEXT, VERSION_FILE (default VERSION),
#      GITHUB_REF, GITHUB_RUN_NUMBER, GITHUB_OUTPUT. Needs an `origin` remote
#      the job can read (actions/checkout sets it up).
set -euo pipefail

emit() { echo "$1=$2" >> "$GITHUB_OUTPUT"; }
die() { echo "::error::release-version: $*" >&2; exit 1; }

# released <tag>: whether the tag is on origin; anything but a clear answer
# fails. go-release creates it either way (gh release create, or a pushed tag
# when github-release is false).
released() {
  local rc=0 out
  out="$(git ls-remote --exit-code --tags origin "refs/tags/$1" 2>&1)" || rc=$?
  case "$rc" in 0) return 0;; 2) return 1;; *) die "cannot tell whether $1 exists: $out";; esac
}

plain='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
# newer <a> <b>: whether plain version a is newer than plain version b.
newer() {
  local a b c x y z
  IFS=. read -r a b c <<< "$1"; IFS=. read -r x y z <<< "$2"
  (( a > x || (a == x && (b > y || (b == y && c > z))) ))
}

commit="$(git rev-parse --short HEAD)"
date="$(date -u +%Y-%m-%d)"

case "${MODE:-}" in
  version-file)
    vf="${VERSION_FILE:-VERSION}"
    [ -f "$vf" ] || die "no $vf file"
    base="$(tr -d ' \n' < "$vf")"
    [ -n "$base" ] || die "$vf is empty"
    tool=""
    if [ "${EVENT:-}" = "workflow_dispatch" ]; then
      if [ -n "${DISPATCH_TAG:-}" ]; then
        tag="$DISPATCH_TAG"; create=false; prerelease=false; skip=false
      else
        next="${NEXT:-}"
        if [ -n "$next" ]; then
          [[ "$next" =~ $plain ]] || die "next '$next' is not a plain X.Y.Z"
          [[ "$base" =~ $plain ]] || die "$vf '$base' is not a plain X.Y.Z, so next cannot be compared with it"
          newer "$next" "$base" || die "next $next is not newer than $base, the version in $vf"
          if released "v$next"; then die "next $next is already released: give a newer one"; fi
        elif released "v$base"; then
          die "$base is already released, and a pre-release of it would be older: give next, the version this one leads to"
        fi
        tag="v${next:-$base}-rc.${GITHUB_RUN_NUMBER:?}"; create=true; prerelease=true; skip=false
      fi
    else
      tag="v$base"; prerelease=false
      if released "$tag"; then
        echo "$tag is already released — nothing to do."
        create=false; skip=true
      else
        create=true; skip=false
      fi
    fi
    version="${tag#v}"
    ;;
  prefixed-tag)
    ref="${GITHUB_REF#refs/tags/}"
    case "$ref" in */v*) ;; *) die "tag '$ref' is not <tool>/v<semver>";; esac
    tool="${ref%%/*}"
    version="${ref#*/v}"
    [ -d "cmd/$tool" ] || die "tag names tool '$tool' but cmd/$tool does not exist"
    tag="$ref"; create=true; skip=false
    case "$version" in *-*) prerelease=true;; *) prerelease=false;; esac
    ;;
  *) die "mode must be version-file or prefixed-tag (got '${MODE:-}')";;
esac

emit tag "$tag"
emit version "$version"
emit tool "$tool"
emit commit "$commit"
emit date "$date"
emit create "$create"
emit prerelease "$prerelease"
emit skip "$skip"
echo "release-version: tag=$tag version=$version create=$create prerelease=$prerelease skip=$skip${tool:+ tool=$tool}"
