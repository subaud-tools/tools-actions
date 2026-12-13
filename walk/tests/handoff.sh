#!/usr/bin/env bash
# Only saved output, session JSON and profile paths. Never run the instruction.
set -eu
# shellcheck source=/dev/null
. "$(dirname "$0")/../lib.sh"
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
WALK_EVIDENCE="$fixture/evidence"
mkdir "$WALK_EVIDENCE"
list="$WALK_EVIDENCE/cast-list.json"
output="$WALK_EVIDENCE/setup-out.txt"
# shellcheck disable=SC2329 # walk_main inside calls both functions from lib.sh
uname() { echo Linux; }
# shellcheck disable=SC2329
person() { session_socket "$list"; }
cat >"$list" <<'JSON'
{"sessions":[{"name":"other","socket":"cast-other"},{"name":"subaud-start/start","socket":"cast-demo"}]}
JSON
prefix='Set up with Claude Code. Open the first walk with:'
printf "%s tmux -L 'cast-demo' attach -t 'subaud-start/start'\n" "$prefix" >"$output"
[ "$(walk_main inside)" = cast-demo ]
failed=0
for instruction in "tmux -S 'cast-demo' attach -t 'subaud-start/start'" '' \
  "tmux -L 'cast-demo' attach -t 'other'" "tmux -L 'cast-other' attach -t 'subaud-start/start'"; do
  printf '%s %s\n' "$prefix" "$instruction" >"$output"
  rc=0
  walk_main inside >/dev/null || rc=$?
  if [ "$rc" != 2 ]; then
    echo "expected a handoff failure, got $rc for: ${instruction:-missing}" >&2
    failed=1
  fi
done

export WALK_SYSTEM=ubuntu
printf 'private line\n' >"$fixture/.bash_profile"
WALK_PERSON=new-to-kempt linux_profile "$fixture"
if ! grep -qx 'private line' "$fixture/.bash_profile" || grep -rq 'private line' "$WALK_EVIDENCE"; then
  echo 'the new runner must keep its profile out of the evidence and in place' >&2
  failed=1
fi
printf 'private line\n' >"$fixture/.bash_profile"
WALK_PERSON=already-on-kempt linux_profile "$fixture"
[ ! -e "$fixture/.bash_profile" ]
if grep -rq 'private line' "$WALK_EVIDENCE"; then
  echo 'the ordinary profile case published the runner profile' >&2
  failed=1
fi
exit "$failed"
