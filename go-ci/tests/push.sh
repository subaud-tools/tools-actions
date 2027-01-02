#!/usr/bin/env bash
# Exercise the command and Git's actual hook and receiver, entirely locally.
set -euo pipefail
for var in ${!GIT_@}; do unset "$var"; done
unset TOOLS_VERIFIED_COMMIT
helper="$(cd "$(dirname "$0")/.." && pwd)/push.sh"
root=$(mktemp -d); trap 'rm -rf "$root"' EXIT
root=$(cd "$root" && pwd -P)
export root helper HOME="$root" XDG_CONFIG_HOME="$root" GIT_CONFIG_NOSYSTEM=1
export TMPDIR="$root" PATH="$root:$PATH" GIT_ALLOW_PROTOCOL=file
cd "$root"
git init -q --bare remote
git init -q -b caller source
for repo in source remote; do [[ $(git -C "$repo" rev-parse --absolute-git-dir) == "$root/"* ]] || exit 1; done
cat > just <<'JUST'
#!/usr/bin/env bash
set -eu
[[ $* == verify && $(git rev-parse --absolute-git-dir) == "$root/"* ]]
[[ -z ${PACKAGES+x}${TARGETS+x}${BUILD_ONLY+x}${SKIP_LINT+x}${TOOLS_VERIFIED_COMMIT+x} ]]
if git symbolic-ref -q HEAD || [[ -n $(git status --porcelain) ]]; then exit 1; fi
pwd > "$root/checkout"
touch generated
case ${mode:-} in
  fail) echo extra >> "$root/events"; exit 7 ;;
  move) git update-ref refs/heads/topic HEAD^ ;;
esac
echo "verified $(git rev-parse HEAD) $(cat file)" >> "$root/events"
JUST
cat > receiver <<'RECEIVER'
#!/bin/sh
echo start >> "$root/events"
if [ "$mode" = close ]; then exec git receive-pack --advertise-refs "$@"; fi
exec git receive-pack "$@"
RECEIVER
cat > source/.git/hooks/pre-push <<'HOOK'
#!/bin/sh
bash "$helper" check || exit 1
echo checked >> "$root/events"
HOOK
cat > remote/hooks/post-receive <<'POST'
#!/bin/sh
echo updated >> "$root/events"
POST
chmod +x just receiver source/.git/hooks/pre-push remote/hooks/post-receive
cd source
git config user.name Tester; git config user.email tester@example.org
git remote add target "$root/remote"; git config remote.target.receivepack receiver
echo base > file; git add file; git commit -qm base
git checkout -qb topic; echo committed > file; git commit -qam topic
tip=$(git rev-parse HEAD); git checkout -q caller
echo staged > file; git add file; echo dirty > file
export PACKAGES=x TARGETS=x BUILD_ONLY=true SKIP_LINT=true
verified="verified $tip committed"
attempt() {
    local status=0
    mode=$1 bash "$helper" push target topic published || status=$?
    [[ -s $root/checkout && ! -e $(cat "$root/checkout") && $(git worktree list | wc -l) -eq 1 ]] || exit 1
    [[ $(git branch --show-current) == caller && $(git show :file) == staged && $(cat file) == dirty ]] || exit 1
    if [[ $1 == success ]]; then [[ $status == 0 ]] || exit 1; else [[ $status != 0 ]] || exit 1; fi
}
events() { diff -u <(printf '%s\n' "$@") "$root/events"; }
remote() { git -C ../remote for-each-ref --format='%(objectname) %(refname)'; }
attempt fail; events extra
attempt move; events extra "$verified"
git branch -f topic "$tip"
attempt close; events extra "$verified" "$verified" start checked
[[ -z $(remote) ]] || exit 1
attempt success; events extra "$verified" "$verified" start checked "$verified" start checked updated
[[ $(remote) == "$tip refs/heads/published" && $(git rev-parse --symbolic-full-name 'topic@{u}') == refs/remotes/target/published ]] || exit 1

reject() {
    if "$@" > "$root/log" 2>&1; then echo "unexpected success: $*"; exit 1; fi
    grep -q 'Use just push' "$root/log" || { cat "$root/log"; exit 1; }
    [[ $(remote) == "$tip refs/heads/published" ]] || exit 1
}
reject git push target caller
reject env TOOLS_VERIFIED_COMMIT="$tip" git push target topic:ok caller:wrong :published topic:refs/tags/v1
# A tag and deletion need no pass by themselves.
zero=${tip//?/0}
bash "$helper" check <<UPDATES
HEAD $tip refs/tags/v1 $zero
(delete) $zero refs/heads/published $tip
UPDATES
if bash "$helper" check < /dev/null 2> "$root/log"; then exit 1; fi
grep -q 'Git supplied no updates' "$root/log"
reject bash "$helper" check <<< 'broken'
echo '  PASS verified push'
