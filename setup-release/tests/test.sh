#!/usr/bin/env bash
# Tests for setup-release: publish.sh runs go-release's publish-dl.sh (and so
# its sign-receipts.sh and dl-put.sh) against a fake bucket and a fake KMS that
# signs with a real Ed25519 test key, so the receipt checks are real. A real
# git origin holds the release tags that decide whether latest moves.
#
# Usage: test.sh   (needs go on PATH; exit 0 = all pass)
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
mkdir -p "$W/bin" "$W/fakekms"
cat > "$W/fakekms/main.go" <<'GOSRC'
package main

import (
	"crypto/ed25519"
	"crypto/x509"
	"encoding/base64"
	"fmt"
	"os"
)

func main() {
	key := ed25519.NewKeyFromSeed([]byte("setup-release-test-receipt-seed!"))
	switch os.Args[1] {
	case "pub":
		der, err := x509.MarshalPKIXPublicKey(key.Public())
		if err != nil {
			panic(err)
		}
		fmt.Println(base64.StdEncoding.EncodeToString(der))
	case "sign":
		msg, err := os.ReadFile(os.Args[2])
		if err != nil {
			panic(err)
		}
		fmt.Println(base64.StdEncoding.EncodeToString(ed25519.Sign(key, msg)))
	}
}
GOSRC
( cd "$W/fakekms" && go build -o "$W/bin/fakekms" main.go ) || { echo "test.sh: could not build the fake KMS" >&2; exit 2; }
# A fake aws: a bucket under $W/s3 (--no-overwrite keeps an existing object, as
# S3 does on If-None-Match), the latest pointer's body in $W/latest-body.
cat > "$W/bin/aws" <<'FAKE'
#!/usr/bin/env bash
echo "aws $*" >> "$W/calls"
obj() { printf '%s' "$W/s3/${1#s3://}"; }
case "$1 $2" in
  "s3 cp")
    src="$3"; dst="$4"
    if [ "$src" = - ]; then cat > "$W/latest-body"; exit 0; fi
    if [[ $src == s3://* ]]; then
      [ -f "$(obj "$src")" ] || { echo "fatal error: (404) Not Found" >&2; exit 1; }
      if [ "$dst" = - ]; then cat "$(obj "$src")"; else cp "$(obj "$src")" "$dst"; fi
      exit 0
    fi
    case " $* " in *" --no-overwrite "*) [ -e "$(obj "$dst")" ] && exit 0;; esac
    mkdir -p "$(dirname "$(obj "$dst")")"
    cp "$src" "$(obj "$dst")";;
  "kms get-public-key") fakekms pub;;
  "kms sign")
    while [ $# -gt 0 ]; do [ "$1" = --message ] && msg="${2#fileb://}"; shift; done
    fakekms sign "$msg";;
esac
FAKE
chmod +x "$W/bin/aws"
export W PATH="$W/bin:$PATH"
export RECEIPT_KEY_ARN=arn:aws:kms:us-east-1:111122223333:key/test

# The caller's checkout: a repo whose origin holds the release tags, with a
# dist/ of its own that must not be published.
git init -q --bare "$W/origin.git"
repo="$W/repo"; git init -q "$repo"
( cd "$repo" && git remote add origin "$W/origin.git" && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m one && git push -q origin HEAD:refs/heads/main )
tag() { ( cd "$repo" && git tag "$1" && git push -q origin "refs/tags/$1" ); }
mkdir -p "$repo/dist" "$repo/build/b"
printf 'not mine' > "$repo/dist/other_linux_amd64.tar.gz"
printf '{"setup":1}\n' > "$repo/build/b/setup.json"
printf '[kempt]\nspec = 2\n' > "$repo/build/b/setup.toml"
tar -C "$repo/build/b" -czf "$repo/build/kind.tar.gz" setup.json setup.toml
printf 'not a tarball' > "$repo/build/junk.tar.gz"

# run VERSION TAG PROMOTE [ENV=...]: publishes build/kind.tar.gz as tool demo
# from the caller's checkout, as the action's step does.
run() {
  : > "$W/calls"; rm -f "$W/latest-body"
  ( cd "$repo" && env BUNDLE=build/kind.tar.gz DL_TOOL=demo BUCKET=bkt VERSION="$1" TAG="$2" PROMOTE="$3" \
      DISTRIBUTION_ID=EDIST "${@:4}" bash "$A/publish.sh" ) > "$W/log" 2>&1
  rc=$?
}
dir="$W/s3/bkt/dl/demo"
ups='grep -E "^aws s3 cp [^ ]+ s3://bkt/dl/demo/" "$W/calls"'

echo "== a release with no program"
tag demo/v1.0.0
run 1.0.0 demo/v1.0.0 true
check "publish succeeds" '[ $rc -eq 0 ]'
check "the version holds exactly the bundle, its .sha256, its receipt and signature" '[ "$(cd "$dir/1.0.0" && ls | tr "\n" " ")" = "demo_setup.tar.gz demo_setup.tar.gz.receipt demo_setup.tar.gz.receipt.sig demo_setup.tar.gz.sha256 " ]'
check "the bundle is published as <tool>_setup.tar.gz, byte for byte" 'cmp -s "$repo/build/kind.tar.gz" "$dir/1.0.0/demo_setup.tar.gz"'
check "its .sha256 names the bare asset and verifies" 'grep -qE "^[0-9a-f]{64}  demo_setup.tar.gz$" "$dir/1.0.0/demo_setup.tar.gz.sha256" && ( cd "$dir/1.0.0" && shasum -a 256 -c demo_setup.tar.gz.sha256 >/dev/null )'
hex="$(shasum -a 256 "$repo/build/kind.tar.gz" | cut -d' ' -f1)"
check "its receipt names tool, version, file and sha256" 'printf "{\"tool\":\"demo\",\"version\":\"1.0.0\",\"file\":\"demo_setup.tar.gz\",\"sha256\":\"%s\"}\n" "$hex" | cmp -s - "$dir/1.0.0/demo_setup.tar.gz.receipt"'
check "its signature is plain Ed25519 from the receipt key" 'grep -qx "aws kms sign --key-id $RECEIPT_KEY_ARN --message fileb://dist/demo_setup.tar.gz.receipt --message-type RAW --signing-algorithm ED25519_SHA_512 --query Signature --output text" "$W/calls" && [ "$(base64 -d < "$dir/1.0.0/demo_setup.tar.gz.receipt.sig" | wc -c | tr -d " ")" -eq 64 ]'
check "versioned files are immutable and write-once" '[ "$('"$ups"' | grep -v "/latest " | grep -vc -- "--no-overwrite --cache-control public,max-age=31536000,immutable")" -eq 0 ]'
check "latest moves to the version, short-TTL, and is invalidated" '[ "$(cat "$W/latest-body")" = 1.0.0 ] && grep "dl/demo/latest" "$W/calls" | grep -q "max-age=60,must-revalidate" && grep -q "cloudfront create-invalidation --distribution-id EDIST --paths /dl/demo/latest" "$W/calls"'
check "latest is written last" '[ "$(grep -n "dl/demo/1\.0\.0/" "$W/calls" | tail -1 | cut -d: -f1)" -lt "$(grep -n "s3://bkt/dl/demo/latest" "$W/calls" | cut -d: -f1)" ]'
check "the caller's own dist/ is not published or changed" '[ -z "$(find "$W/s3" -name "other*")" ] && [ "$(ls "$repo/dist")" = other_linux_amd64.tar.gz ]'

run 1.0.0 demo/v1.0.0 true
check "a re-run with the same bundle passes and changes nothing" '[ $rc -eq 0 ] && [ "$(cat "$W/latest-body")" = 1.0.0 ]'

echo "== latest"
tag demo/v1.0.1-rc.1
run 1.0.1-rc.1 demo/v1.0.1-rc.1 false
check "a pre-release publishes its version and leaves latest" '[ $rc -eq 0 ] && [ -f "$dir/1.0.1-rc.1/demo_setup.tar.gz.receipt.sig" ] && ! grep -q "dl/demo/latest" "$W/calls" && ! grep -q create-invalidation "$W/calls"'
tag demo/v1.2.0; tag demo/v1.1.0
run 1.1.0 demo/v1.1.0 true
check "a version lower than a release tag on origin leaves latest" '[ $rc -eq 0 ] && [ -f "$dir/1.1.0/demo_setup.tar.gz" ] && ! grep -q "dl/demo/latest" "$W/calls" && grep -q "not moving /dl/demo/latest: demo/v1.2.0 is higher" "$W/log"'
tag other/v9.0.0
run 1.2.0 demo/v1.2.0 true
check "another tool's tags do not hold latest back" '[ $rc -eq 0 ] && [ "$(cat "$W/latest-body")" = 1.2.0 ]'

echo "== early"
# early is go-release's own; these show it reaches a release with no program.
printf 1.2.0 > "$dir/early"
run 1.3.0-rc.1 demo/v1.3.0-rc.1 false CREATED=true
check "a pre-release moves early and leaves latest" '[ $rc -eq 0 ] && [ "$(cat "$dir/early")" = 1.3.0-rc.1 ] && ! grep -q "dl/demo/latest" "$W/calls" && [ "$(grep create-invalidation "$W/calls")" = "aws cloudfront create-invalidation --distribution-id EDIST --paths /dl/demo/early" ]'
run 1.2.1 demo/v1.2.1 true CREATED=true
check "a finished version below it moves latest and leaves early" '[ $rc -eq 0 ] && [ "$(cat "$W/latest-body")" = 1.2.1 ] && [ "$(cat "$dir/early")" = 1.3.0-rc.1 ] && grep -q "^not moving /dl/demo/early: 1.3.0-rc.1 is newer$" "$W/log"'
run 1.3.0 demo/v1.3.0 false CREATED=false
check "a re-publish leaves early" '[ $rc -eq 0 ] && [ "$(cat "$dir/early")" = 1.3.0-rc.1 ] && ! grep -q "dl/demo/early" "$W/calls"'

echo "== refusals"
rm -rf "$W/s3"
run 1.3.0 demo/v1.3.0 true BUNDLE=build/missing.tar.gz
check "a missing bundle fails, naming it, and publishes nothing" '[ $rc -ne 0 ] && grep -q "::error::setup-release: no setup bundle at build/missing.tar.gz" "$W/log" && ! grep -q "^aws " "$W/calls"'
run 1.3.0 demo/v1.3.0 true BUNDLE=build/junk.tar.gz
check "a bundle that is not a gzipped tar fails and publishes nothing" '[ $rc -ne 0 ] && grep -q "::error::setup-release: build/junk.tar.gz is not a gzipped tar" "$W/log" && ! grep -q "^aws " "$W/calls"'
run 1.3.0 demo/v1.3.0 true BUNDLE=
check "no bundle input fails" '[ $rc -ne 0 ] && ! grep -q "^aws " "$W/calls"'
run 1.3.0 demo/v1.3.0 true RECEIPT_KEY_ARN=
check "no receipt key fails and publishes nothing" '[ $rc -ne 0 ] && ! grep -q "^aws " "$W/calls"'
run 1.3.0 'demo/v1.3.0' true DL_TOOL='de mo'
check "a tool name a receipt cannot hold fails before anything is sent" '[ $rc -ne 0 ] && ! grep -q "^aws s3 cp" "$W/calls"'
printf 'changed' > "$W/changed"; tar -C "$W" -czf "$repo/build/kind2.tar.gz" changed
run 1.0.0 demo/v1.0.0 true BUNDLE=build/kind.tar.gz
run 1.0.0 demo/v1.0.0 true BUNDLE=build/kind2.tar.gz
check "a version already published with another bundle fails" '[ $rc -ne 0 ] && grep -q "already published with different files" "$W/log"'

echo "== action.yml"
y="$A/action.yml"
check "it runs go-release's own scripts by path, and keeps no copy of them" 'grep -q "\$GITHUB_ACTION_PATH/../go-release/require-receipt-key.sh" "$y" && grep -q "\$here/../go-release/publish-dl.sh" "$A/publish.sh" && [ -z "$(cd "$A" && ls publish-dl.sh sign-receipts.sh dl-put.sh require-receipt-key.sh 2>/dev/null)" ]'
check "the receipt-key check is the first step" '[ "$(grep -n "run:" "$y" | head -1 | cut -d: -f1)" -eq "$(grep -n "require-receipt-key.sh" "$y" | cut -d: -f1)" ]'
check "latest moves only for a created, non-prerelease release, as in go-release" 'grep -q "PROMOTE: \${{ inputs.create == '"'"'true'"'"' && inputs.prerelease != '"'"'true'"'"' }}" "$y"'
check "early moves only for a created release, as in go-release" 'grep -qF "CREATED: \${{ inputs.create == '"'"'true'"'"' }}" "$y"'
check "the downloads role is assumed with the dl-role-arn input" 'grep -A3 "aws-actions/configure-aws-credentials@" "$y" | grep -q "role-to-assume: \${{ inputs.dl-role-arn }}"'
check "every input reaches the publish step" '( for e in "BUNDLE: \${{ inputs.bundle }}" "DL_TOOL: \${{ inputs.tool }}" "BUCKET: \${{ inputs.dl-bucket }}" "VERSION: \${{ inputs.version }}" "TAG: \${{ inputs.tag }}" "DISTRIBUTION_ID: \${{ inputs.dl-distribution-id }}" "RECEIPT_KEY_ARN: \${{ inputs.receipt-key-arn }}"; do grep -qF "$e" "$y" || exit 1; done )'

echo; echo "passed $pass, failed $failn"
[ "$failn" -eq 0 ]
