#!/usr/bin/env bash
# Tests for walk/lib.sh's steps and reporting, with fake tools on PATH and a
# throwaway HOME: nothing here runs the setup line, a real tool or a browser.
# The walk itself is proven by the walk-self-test workflow on GitHub's runners.
#
# Usage: test.sh   (exit 0 = all pass)
# Fake tools and profile lines are single-quoted on purpose; each check is
# `cond && ok || fail`, where ok never fails.
# shellcheck disable=SC2016,SC2015
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
LIB="$(cd "$HERE/.." && pwd)/lib.sh"

pass=0
failn=0
ok() { echo "  PASS $1"; pass=$((pass + 1)); }
fail() { echo "  FAIL $1"; failn=$((failn + 1)); }

W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT

# fresh: a new HOME with ~/.local/bin on a login shell's PATH, an evidence
# folder, and a person script that runs one lib.sh function by name.
fresh() {
  rm -rf "${W:?}/home" "${W:?}/ev"
  mkdir -p "$W/home/.local/bin" "$W/ev"
  for f in .profile .zprofile .bash_profile; do
    printf 'PATH="$HOME/.local/bin:$PATH"; export PATH\n' >"$W/home/$f"
  done
  cat >"$W/person.sh" <<EOF
set -eu
. "$LIB"
"\$@"
EOF
}

# tool <name> <script body>: a fake tool in the fresh HOME's ~/.local/bin.
tool() {
  printf '#!/bin/sh\n%s\n' "$2" >"$W/home/.local/bin/$1"
  chmod +x "$W/home/.local/bin/$1"
}

# run <function> [args]: runs it as a walk step would, output in $W/out.
# GitHub's runners set XDG_CONFIG_HOME and friends; the walk's tools follow
# them, so the tests clear them to keep everything in the fresh HOME.
run() {
  env -u XDG_CONFIG_HOME -u XDG_STATE_HOME -u XDG_DATA_HOME -u SUBAUD_HOME \
    HOME="$W/home" WALK_EVIDENCE="$W/ev" PATH="$W/home/.local/bin:$PATH" \
    sh "$W/person.sh" "$@" >"$W/out" 2>&1
}

echo "prepare_token"
fresh
SUBAUD_TOKEN=sbt_TEST run prepare_token
rc=$?
tokfile="$W/home/.config/subaud/token"
if [ "$rc" = 0 ] && [ "$(cat "$tokfile")" = sbt_TEST ] && [ "$(stat -c %a "$tokfile" 2>/dev/null || stat -f %Lp "$tokfile")" = 600 ]; then
  ok "writes the token to ~/.config/subaud/token, mode 600"
else
  fail "token file (rc=$rc): $(cat "$W/out")"
fi
grep -q '^ok	prepare_token	' "$W/ev/steps.tsv" && ok "records one ok line" || fail "steps.tsv: $(cat "$W/ev/steps.tsv")"
grep -qF sbt_TEST "$W/out" && fail "prints the token" || ok "never prints the token"

fresh
SUBAUD_TOKEN='' run prepare_token
rc=$?
[ "$rc" = 1 ] && grep -q '^FAIL	prepare_token	.*SUBAUD_TOKEN is empty' "$W/ev/steps.tsv" &&
  ok "an empty token stops the walk at prepare_token" || fail "empty token (rc=$rc): $(cat "$W/out")"

echo "stock_machine"
# Linux only: on a Mac, stock_machine writes macOS's TCC databases with sudo.
if [ "$(uname -s)" = Linux ]; then
  fresh
  run stock_machine
  rc=$?
  [ "$rc" = 0 ] && [ ! -e "$W/home/.bash_profile" ] && [ -e "$W/ev/runner-bash_profile.txt" ] &&
    ok "the runner image's ~/.bash_profile is set aside into the evidence" || fail "stock_machine (rc=$rc): $(cat "$W/out")"
else
  echo "  SKIP stock_machine (Linux only)"
fi

echo "check_kempt"
fresh
tool kempt 'echo "no findings"; exit 0'
run check_kempt && grep -q '^==> ok check_kempt: kempt doctor reports nothing wrong' "$W/out" &&
  ok "kempt doctor clean is one ok line" || fail "clean doctor: $(cat "$W/out")"

fresh
tool kempt 'echo "error: orphaned install foo"; exit 1'
run check_kempt
rc=$?
[ "$rc" = 1 ] && grep -q '^==> FAILED check_kempt: kempt doctor exited 1: error: orphaned install foo' "$W/out" &&
  grep -q '^FAIL	check_kempt	' "$W/ev/steps.tsv" &&
  ok "a doctor finding stops the walk naming check_kempt and the finding" || fail "doctor finding (rc=$rc): $(cat "$W/out")"

echo "check_tools"
fresh
tool alpha 'case "$1" in version) echo "alpha 1.0.0";; login) echo "This machine is signed in";; esac'
tool beta 'case "$1" in version) echo "beta 2.0.0";; login) echo "This machine is signed in";; esac'
WALK_TOOLS="alpha beta" run check_tools &&
  grep -q '^==> ok check_tools: alpha 1.0.0, beta 2.0.0: each starts' "$W/out" &&
  ok "every tool starting and signed in is one ok line naming each version" || fail "tools ok: $(cat "$W/out")"

fresh
tool alpha 'case "$1" in version) echo "alpha 1.0.0";; login) echo "This machine is not signed in." >&2; exit 1;; esac'
WALK_TOOLS="alpha" run check_tools
rc=$?
[ "$rc" = 1 ] && grep -q "^==> FAILED check_tools: alpha login, asked whether this machine is signed in, exited 1: This machine is not signed in." "$W/out" &&
  ok "a tool not signed in stops the walk naming it" || fail "not signed in (rc=$rc): $(cat "$W/out")"

fresh
tool alpha 'case "$1" in version) echo "alpha 1.0.0";; login) sleep 30;; esac'
WALK_TOOLS="alpha" WALK_CMD_WAIT=2 run check_tools
rc=$?
[ "$rc" = 1 ] && grep -q "^==> FAILED check_tools: alpha login, asked whether this machine is signed in, still running after 2s, stopped" "$W/out" &&
  ok "a tool that waits on a person is stopped and named, not left to hang the walk" || fail "hung tool (rc=$rc): $(cat "$W/out")"

fresh
tool alpha 'case "$1" in version) echo "alpha 1.0.0";; *) sleep 30;; esac'
WALK_TOOLS="alpha" WALK_NO_LOGIN="alpha" run check_tools &&
  grep -q '^==> ok check_tools: alpha 1.0.0 (no login command): each starts' "$W/out" &&
  ok "a tool with no login command isn't asked" || fail "no login (rc=$?): $(cat "$W/out")"

fresh
WALK_TOOLS="gamma" run check_tools
rc=$?
[ "$rc" = 1 ] && grep -q "^==> FAILED check_tools: gamma isn't on PATH" "$W/out" &&
  ok "a missing tool stops the walk naming it" || fail "missing tool (rc=$rc): $(cat "$W/out")"

fresh
tool alpha 'case "$1" in version) echo "alpha 1.0.0";; login) echo ok;; esac'
rm -f "$W/home/.profile" "$W/home/.zprofile" "$W/home/.bash_profile"
WALK_TOOLS="alpha" run check_tools
rc=$?
[ "$rc" = 1 ] && grep -q "^==> FAILED check_tools: a new terminal (.*) doesn't find alpha" "$W/out" &&
  ok "a tool a new terminal can't find stops the walk" || fail "login PATH (rc=$rc): $(cat "$W/out")"

echo "check_session"
# The fake tmux: list-panes names pane shell 100; capture-pane shows $PANE.
# The fake ps lists $PROCS (pid ppid args).
session() {
  tool cast 'echo "{\"workspaces\":[\"subaud-start\"],\"sessions\":[{\"name\":\"subaud-start/start\",\"socket\":\"cast-subaud-start\"}]}"'
  tool tmux 'case "$3" in list-panes) echo 100;; *) printf "%s\n" "$PANE";; esac'
  tool ps 'if [ "$1" = -o ] && [ "$3" = -p ]; then printf "%s\n" "$PROCS" | awk -v p="$4" '"'"'$1 == p { $1 = ""; $2 = ""; sub(/^ +/, ""); print }'"'"'; else printf "%s\n" "$PROCS"; fi'
}
typed='runner@host:~/subaud-start$ '"'"'/home/runner/.local/bin/claude'"'"' '"'"'Get me started with subaud.'"'"

fresh
session
PANE="$typed" PROCS="$(printf '1 0 init\n100 1 -bash\n101 100 /home/runner/.local/bin/claude Get me started with subaud.')" \
  run check_session && grep -q '^==> ok check_session: cast lists subaud-start/start, and the arguments of its claude process (pid 101) carry "Get me started with subaud."' "$W/out" &&
  ok "the agent's arguments carrying the line is one ok line" || fail "session ok: $(cat "$W/out")"

fresh
session
PANE='Welcome to Claude Code  Choose the text style' PROCS="$(printf '1 0 init\n100 1 -bash\n101 100 /home/runner/.local/bin/claude Get me started with subaud.')" \
  run check_session && grep -q '^==> ok check_session: .*arguments of its claude process (pid 101) carry' "$W/out" &&
  ok "a pane holding only the agent's first screen passes on the process's arguments" || fail "first screen: $(cat "$W/out")"

fresh
session
PANE="$typed" PROCS="$(printf '1 0 init\n100 1 -bash\n101 100 /home/runner/.local/bin/claude --resume')" run check_session
rc=$?
[ "$rc" = 1 ] && grep -q "^==> FAILED check_session: .*arguments don't carry" "$W/out" &&
  ok "an agent whose arguments lack the line stops the walk, whatever the pane shows" || fail "args lack (rc=$rc): $(cat "$W/out")"

fresh
session
tool ps 'case "$*" in *" -p "*) exit 1;; *) printf "%s\n" "$PROCS";; esac'
PANE="$typed" PROCS="$(printf '1 0 init\n100 1 -bash\n101 100 /home/runner/.local/bin/claude')" \
  run check_session && grep -q '^==> ok check_session: .*its pane shows .* typed (the process.s arguments couldn.t be read) and claude runs under it (pid 101)' "$W/out" &&
  ok "unreadable arguments fall back to the pane, and the line says so" || fail "fallback: $(cat "$W/out")"

fresh
session
PANE="$typed" PROCS="$(printf '1 0 init\n100 1 -bash\n200 1 /home/runner/.local/bin/claude Get me started with subaud.')" \
  WALK_AGENT_WAIT=1 run check_session
rc=$?
[ "$rc" = 1 ] && grep -q '^==> FAILED check_session: .*but no claude runs under its panes (100)' "$W/out" &&
  ok "the typed line with no agent under the pane (one elsewhere doesn't count) stops the walk" || fail "no agent (rc=$rc): $(cat "$W/out")"

fresh
tool cast 'echo "{\"workspaces\":[],\"sessions\":[]}"'
run check_session
rc=$?
[ "$rc" = 1 ] && grep -q '^==> FAILED check_session: cast lists no session subaud-start/start' "$W/out" && [ -s "$W/ev/session-diag.txt" ] &&
  ok "no session stops the walk at check_session" || fail "no session (rc=$rc): $(cat "$W/out")"

fresh
session
tool ps 'case "$*" in *" -p "*) exit 1;; *) printf "%s\n" "$PROCS";; esac'
PANE='$ ' PROCS="$(printf '100 1 -bash\n101 100 /bin/claude')" run check_session
rc=$?
[ "$rc" = 1 ] && grep -q '^==> FAILED check_session: cast lists subaud-start/start and claude runs under it (pid 101), but its arguments can.t be read and its pane shows no' "$W/out" &&
  ok "an agent without the line in its arguments or pane stops the walk" || fail "no prompt (rc=$rc): $(cat "$W/out")"

echo "run_setup_line"
fresh
mkdir -p "$W/site"
printf 'echo "ran the saved copy with: $*"\n' >"$W/site/setup.sh"
tool kempt 'exit 0'
WALK_SETUP_URL="file://$W/site/setup.sh" run run_setup_line &&
  grep -qF '$ curl -fsSL file://' "$W/out" && grep -qF 'ran the saved copy with: ' "$W/out" &&
  cmp -s "$W/site/setup.sh" "$W/ev/setup.sh" &&
  ok "the line is fetched to the evidence and that copy runs" || fail "setup line (rc=$?): $(cat "$W/out")"

fresh
WALK_SETUP_URL="file://$W/site/missing.sh" run run_setup_line
rc=$?
[ "$rc" = 1 ] && grep -q '^==> FAILED run_setup_line: could not fetch' "$W/out" &&
  ok "a failed fetch stops the walk at run_setup_line" || fail "fetch (rc=$rc): $(cat "$W/out")"

# A failed line. The walk reads its words back from terminal.cast, which
# asciinema writes as it goes; here the fake setup.sh prints each line and
# appends it to the recording as asciinema would, after a recording that
# already holds the walk's earlier output. The after-failure checks run
# against fakes of the Mac's screencapture, osascript, security and launchctl
# (never the real ones).
# failing_line <setup.sh body> [no-cast]
failing_line() {
  fresh
  printf '%s\n' "$1" >"$W/site/setup.sh"
  for t in screencapture osascript security launchctl; do tool "$t" 'echo "fake '"$t"'"'; done
  if [ "${2:-}" != no-cast ]; then
    printf '%s\n' '{"version":3,"term":{"cols":120,"rows":32}}' \
      '[0.1,"o","==> ok prepare_token: earlier\r\n"]' >"$W/ev/terminal.cast"
  fi
  WALK_SETUP_URL="file://$W/site/setup.sh" run run_setup_line
}
# say: in the fake setup.sh, prints $1 and appends $2 (its JSON form, as the
# terminal received it) to the recording.
say='say() { printf "%s\n" "$1"; printf "[0.1,\"o\",\"%s\"]\n" "$2" >>"$WALK_EVIDENCE/terminal.cast"; }'

failing_line "$say"'
say "kempt: applying" "\u001b[1mkempt: applying\u001b[0m\r\n"
say "48 applied, 0 failed, 0 blocked" "[1/48] tap\r[48/48] done\r\u001b[2K\u001b[32m48 applied, 0 failed, 0 blocked\u001b[0m\r\n\r\n"
false'
rc=$?
[ "$rc" = 1 ] &&
  grep -qF '==> FAILED run_setup_line: the setup line stopped with exit 1 and no message; its last line was: 48 applied, 0 failed, 0 blocked' "$W/out" &&
  grep -q '^FAIL	run_setup_line	.*no message; its last line was: 48 applied' "$W/ev/steps.tsv" &&
  ok "a line that stops with no message of its own says so, quoting its last line from the recording (escapes and redraws removed)" ||
  fail "silent stop (rc=$rc): $(cat "$W/out")"

# The order on the terminal: the line's words, the FAILED line, then the walk's
# checks under their own heading.
at() { grep -nF "$1" "$W/out" | head -n 1 | cut -d: -f1; }
l_said="$(at '48 applied')"; l_failed="$(at '==> FAILED run_setup_line')"
l_head="$(at "==> the walk's own checks after the failure:")"; l_diag="$(at '$ command -v kempt')"
[ -n "$l_said" ] && [ -n "$l_failed" ] && [ -n "$l_head" ] && [ -n "$l_diag" ] &&
  [ "$l_said" -lt "$l_failed" ] && [ "$l_failed" -lt "$l_head" ] && [ "$l_head" -lt "$l_diag" ] &&
  ok "the FAILED line follows the line's own words, before the walk's checks and their heading" ||
  fail "order (said=$l_said failed=$l_failed heading=$l_head checks=$l_diag): $(cat "$W/out")"

failing_line "$say"'
say "installing" "installing\r\n"
say "subaud setup: that key was not accepted" "subaud setup: that key was not accepted\r\n"
exit 1'
rc=$?
[ "$rc" = 1 ] &&
  grep -qF '==> FAILED run_setup_line: the setup line failed with exit 1: subaud setup: that key was not accepted' "$W/out" &&
  ok "a line that fails with an error of setup.sh's own quotes that error" || fail "setup error (rc=$rc): $(cat "$W/out")"

failing_line 'exit 1'
rc=$?
[ "$rc" = 1 ] && grep -qF '==> FAILED run_setup_line: the setup line stopped with exit 1 and no message; it printed nothing' "$W/out" &&
  ok "a line that printed nothing says so, not the walk's earlier output" || fail "nothing printed (rc=$rc): $(cat "$W/out")"

failing_line 'echo "words with no recording"; exit 3' no-cast
rc=$?
[ "$rc" = 1 ] && grep -qF '==> FAILED run_setup_line: the setup line stopped with exit 3 and no message; it printed nothing' "$W/out" &&
  ok "with no recording, the line still fails at run_setup_line, naming its exit" || fail "no cast (rc=$rc): $(cat "$W/out")"

# A line that ran to the end keeps what it printed, for a person's own checks.
failing_line "$say"'
say "Checking the suite…" "Checking the suite…\r\n"'
rc=$?
[ "$rc" = 0 ] && grep -qF 'Checking the suite…' "$W/ev/setup-out.txt" &&
  ok "a line that ran to the end keeps what it printed in setup-out.txt" || fail "setup-out (rc=$rc): $(cat "$W/out")"

echo "check_followed"
# A fake starter: a remote with two commits, kempt's checkout of it, and
# kempt's state naming it as the base.
STARTER=https://github.com/subaud-tools/starter.git
g() { git -c user.name=t -c user.email=t@example.invalid "$@"; }
# kempt_state <json>: kempt's state.json in the fresh HOME.
kempt_state() {
  mkdir -p "$W/home/.local/share/kempt"
  printf '%s\n' "$1" >"$W/home/.local/share/kempt/state.json"
}
followed() {
  fresh
  rm -rf "$W/starter.git" "$W/seed"
  git init -q --bare -b main "$W/starter.git"
  git init -q -b main "$W/seed"
  for n in 1 2; do echo "$n" >"$W/seed/kempt.toml"; g -C "$W/seed" add -A; g -C "$W/seed" commit -q -m "c$n"; done
  g -C "$W/seed" push -q "$W/starter.git" main
  git clone -q "$W/starter.git" "$W/home/.config/kempt/repo"
  kempt_state "{\"repo_dir\":\"$W/home/.config/kempt/repo\",\"repo_url\":\"$STARTER\",\"profile\":\"suite\"}"
  printf 'Checking the suite…\n' >"$W/ev/setup-out.txt"
}

followed
run check_followed && grep -q '^==> ok check_followed: the line took kempt update, kempt still follows the starter as its base with no subaud layer' "$W/out" &&
  ok "the starter as the base, at origin/main, after the update branch, is one ok line" || fail "followed ok: $(cat "$W/out")"

followed
kempt_state "{\"repo_dir\":\"$W/home/.config/kempt/repo\",\"repo_url\":\"$STARTER\",\"layers\":[{\"name\":\"subaud\",\"scope\":\"user\",\"under\":true,\"source\":{\"kind\":\"git\",\"url\":\"$STARTER\",\"dir\":\"x\"}}]}"
run check_followed
rc=$?
[ "$rc" = 1 ] && grep -q '^==> FAILED check_followed: kempt has a subaud layer' "$W/out" &&
  ok "a subaud layer on a machine that follows the starter fails" || fail "subaud layer (rc=$rc): $(cat "$W/out")"

followed
git -C "$W/home/.config/kempt/repo" reset -q --hard HEAD~1
run check_followed
rc=$?
[ "$rc" = 1 ] && grep -q "^==> FAILED check_followed: the starter's checkout is at .*, not origin/main's head" "$W/out" &&
  ok "a checkout behind origin/main fails" || fail "behind (rc=$rc): $(cat "$W/out")"

echo "follow_starter_ref: git"
# A machine with no git (the WSL stand-in's container): every command but
# git, apt-get and sudo, which are fakes. sudo -n runs its command; apt-get
# logs, and its install puts a fake git in place.
fresh
mkdir -p "$W/nogit"
for f in /bin/* /usr/bin/*; do
  case "${f##*/}" in git | apt-get | sudo) continue ;; esac
  [ -e "$W/nogit/${f##*/}" ] || ln -s "$f" "$W/nogit/${f##*/}"
done
tool sudo '[ "$1" = -n ] && shift; "$@"'
tool apt-get 'echo "apt-get $*" >>"$HOME/apt.log"; case " $* " in *" install "*) printf "#!/bin/sh\necho git\n" >"$HOME/.local/bin/git"; chmod +x "$HOME/.local/bin/git";; esac'
nogit() { env -u XDG_CONFIG_HOME -u XDG_STATE_HOME -u XDG_DATA_HOME HOME="$W/home" WALK_EVIDENCE="$W/ev" PATH="$W/home/.local/bin:$W/nogit" "$W/nogit/sh" "$W/person.sh" "$@" >"$W/out" 2>&1; }
nogit git_installed
rc=$?
if [ "$(id -u)" = 0 ]; then as=""; else as="sudo -n "; fi
[ "$rc" = 0 ] && grep -qx 'apt-get update -qq' "$W/home/apt.log" && grep -qx 'apt-get install -y -qq git' "$W/home/apt.log" &&
  grep -qF "git isn't installed (stock WSL Ubuntu ships it): installing it as setup.sh does" "$W/out" &&
  grep -qxF "\$ ${as}apt-get update && ${as}apt-get install -y git" "$W/out" &&
  ok "with no git, git is installed with apt-get as setup.sh installs it, with a line saying so" || fail "no git (rc=$rc): $(cat "$W/out")"
: >"$W/home/apt.log"
nogit git_installed
[ ! -s "$W/home/apt.log" ] && ok "with git there, nothing is installed" || fail "git there: $(cat "$W/home/apt.log")"
rm "$W/home/.local/bin/git"
tool apt-get 'exit 100'
nogit git_installed
rc=$?
[ "$rc" = 1 ] && grep -qF "==> FAILED follow_starter_ref: apt-get update, to install git, failed (above)" "$W/out" &&
  ok "git that can't be installed fails follow_starter_ref, saying why" || fail "apt fails (rc=$rc): $(cat "$W/out")"
rm -rf "$W/nogit"

echo "follow_starter_ref"
# The fake starter gets a branch with one commit; main then moves on.
branch() {
  followed
  git clone -q "$W/starter.git" "$W/seed2" 2>/dev/null || true
  g -C "$W/seed2" checkout -q -b feat
  echo feat >"$W/seed2/feat.txt"
  g -C "$W/seed2" add -A
  g -C "$W/seed2" commit -q -m feat
  g -C "$W/seed2" push -q origin feat
  g -C "$W/seed2" checkout -q main
  echo 3 >"$W/seed2/kempt.toml"
  g -C "$W/seed2" commit -q -am c3
  g -C "$W/seed2" push -q origin main
  rm -rf "$W/seed2"
}
branch
WALK_STARTER_REF=feat run follow_starter_ref &&
  [ "$(git -C "$W/home/.config/kempt/repo" rev-parse HEAD)" = "$(git -C "$W/starter.git" rev-parse feat)" ] &&
  grep -q '^==> ok follow_starter_ref: kempt follows the starter at its branch feat' "$W/out" &&
  ok "kempt's starter checkout is reset to the branch before the line" || fail "ref: $(cat "$W/out")"

g -C "$W/home/.config/kempt/repo" pull -q --rebase --autostash
WALK_STARTER_REF=feat run check_followed &&
  grep -q "^==> ok check_followed: .*is origin/main with the branch feat's commits on it" "$W/out" &&
  ok "after the line's kempt update (pull --rebase), main with the branch's commits passes" || fail "ref followed: $(cat "$W/out")"

branch
WALK_STARTER_REF=feat run follow_starter_ref
git -C "$W/home/.config/kempt/repo" fetch -q origin
WALK_STARTER_REF=feat run check_followed
rc=$?
[ "$rc" = 1 ] && grep -q "^==> FAILED check_followed: .*which doesn't hold origin/main's head" "$W/out" &&
  ok "a checkout still on the branch alone, main not under it, fails" || fail "not rebased (rc=$rc): $(cat "$W/out")"

branch
kempt_state "{\"repo_dir\":\"$W/home/.config/kempt/repo\",\"repo_url\":\"$W/own\"}"
WALK_STARTER_REF=feat run follow_starter_ref
rc=$?
[ "$rc" = 1 ] && grep -qF "==> FAILED follow_starter_ref: kempt follows $W/own, not the starter" "$W/out" &&
  ok "a kempt following their own repo can't follow the starter's branch, and says so" || fail "own base (rc=$rc): $(cat "$W/out")"

branch
rm -rf "$W/home/.config/kempt/repo" "$W/home/.local/share/kempt"
tool curl 'echo "fetched $*" >>"$HOME/curl.log"; exit 22'
tool kempt '[ "$1" = init ] || exit 0
echo "init by the build" >>"$HOME/kempt.log"
git clone -q "'"$W"'/starter.git" "$HOME/.config/kempt/repo"
mkdir -p "$HOME/.local/share/kempt"
printf "{\"repo_dir\":\"%s\",\"repo_url\":\"%s\"}\n" "$HOME/.config/kempt/repo" "$5" >"$HOME/.local/share/kempt/state.json"'
WALK_STARTER_REF=feat run follow_starter_ref &&
  grep -qx 'init by the build' "$W/home/kempt.log" && [ ! -e "$W/home/curl.log" ] &&
  [ "$(git -C "$W/home/.config/kempt/repo" rev-parse HEAD)" = "$(git -C "$W/starter.git" rev-parse feat)" ] &&
  ok "with kempt's build in place, kempt's first init with the starter is the build's, not the installer's" || fail "ref with build: $(cat "$W/out")"

echo "follow_starter"
# The fake starter's main moves on to c3; its previous release is c2. The
# fake kempt init does what kempt's does to a checkout it reuses (origin must
# be the URL; fetch, then fast-forward to the upstream) and logs the
# kempt.toml it applied.
# installer_kempt: a fake installer (curl writes it) and that fake kempt.
installer_kempt() {
  tool curl 'for a; do [ "$prev" = -o ] && echo ": installer" >"$a"; prev="$a"; done'
  tool kempt '[ "$1" = version ] && { echo "kempt 0.134.0 (abc1234, 2026-12-13)"; exit 0; }
[ "$1" = init ] || exit 0
d="$HOME/.config/kempt/repo"
[ "$(git -C "$d" remote get-url origin)" = "$5" ] || { echo "not the origin"; exit 1; }
git -C "$d" fetch --quiet
[ "$(git -C "$d" rev-list --count "HEAD..@{u}")" = 0 ] || git -C "$d" merge --ff-only --quiet "@{u}"
echo "applied $(cat "$d/kempt.toml")" >>"$HOME/kempt.log"'
}
branch
rm -rf "$W/home/.config/kempt/repo" "$W/home/.local/share/kempt"
installer_kempt
c2="$(git -C "$W/starter.git" rev-parse main~1)"
WALK_STARTER="$W/starter.git" run follow_starter
rc=$?
repo="$W/home/.config/kempt/repo"
[ "$rc" = 0 ] && [ "$(cat "$W/home/kempt.log")" = "applied 2" ] && [ "$(git -C "$repo" rev-parse HEAD)" = "$c2" ] &&
  grep -q '^==> ok follow_starter: kempt follows the starter at its previous release' "$W/out" &&
  ok "kempt init applies the previous release, never main, and leaves the checkout there" || fail "follow_starter (rc=$rc): $(cat "$W/out") $(cat "$W/home/kempt.log")"
[ "$(git -C "$repo" rev-parse --abbrev-ref '@{u}')" = origin/main ] && [ "$(git -C "$repo" remote get-url origin)" = "$W/starter.git" ] &&
  ok "after init the checkout's upstream is origin/main again, for the line's kempt update" || fail "upstream: $(git -C "$repo" config --list | grep branch)"

# With a time: the newest commit on main no later than it. The fake
# starter's c1, c2 and c3 are dated a day apart at noon.
dated() {
  branch
  rm -rf "$W/starter.git" "$W/seed"
  git init -q --bare -b main "$W/starter.git"
  git init -q -b main "$W/seed"
  for n in 1 2 3; do
    echo "$n" >"$W/seed/kempt.toml"
    g -C "$W/seed" add -A
    GIT_COMMITTER_DATE="2026-12-1${n}T12:00:00Z" GIT_AUTHOR_DATE="2026-12-1${n}T12:00:00Z" g -C "$W/seed" commit -q -m "c$n"
  done
  g -C "$W/seed" push -q "$W/starter.git" main
  rm -rf "$W/home/.config/kempt/repo" "$W/home/.local/share/kempt" "$W/home/kempt.log"
  installer_kempt
}
dated
WALK_STARTER="$W/starter.git" run follow_starter 'Sat, 12 Dec 2026 11:59:00 GMT' &&
  [ "$(cat "$W/home/kempt.log")" = "applied 1" ] &&
  grep -q '^==> ok follow_starter: kempt follows the starter as it stood at Sat, 12 Dec 2026 11:59:00 GMT, ' "$W/out" &&
  ok "with a time, kempt init applies the newest commit on main no later than it" || fail "before: $(cat "$W/out") $(cat "$W/home/kempt.log" 2>/dev/null)"
dated
WALK_STARTER="$W/starter.git" run follow_starter day &&
  [ "$(cat "$W/home/kempt.log")" = "applied 2" ] &&
  grep -q '^==> ok follow_starter: kempt follows the starter as it stood at 2026-12-13 00:00 +0000, ' "$W/out" &&
  ok "with day, the newest commit before the day kempt version names" || fail "day: $(cat "$W/out") $(cat "$W/home/kempt.log" 2>/dev/null)"

echo "check_own_setup"
# Their repo's checkout (the fixture), their two links into it, their own
# line, and kempt's state with the starter as the layer subaud.
FIX="$(cd "$HERE/.." && pwd)/fixtures/own-setup"
EDIT='- my own rule, added by hand'
own() {
  fresh
  repo="$W/home/.config/kempt/repo"
  mkdir -p "$repo" "$W/home/.config/own" "$W/home/.claude"
  cp -R "$FIX/." "$repo/"
  ln -s "$repo/config/own/aliases" "$W/home/.config/own/aliases"
  ln -s "$repo/claude/CLAUDE.md" "$W/home/.claude/CLAUDE.md"
  printf '%s\n' "$EDIT" >>"$W/home/.claude/CLAUDE.md"
  kempt_state "{\"repo_dir\":\"$repo\",\"repo_url\":\"$W/own\",\"profile\":\"mine\",\"layers\":[{\"name\":\"subaud\",\"scope\":\"user\",\"under\":true,\"source\":{\"kind\":\"git\",\"url\":\"$STARTER\",\"dir\":\"x\"}}]}"
}

own
WALK_OWN_REPO="$W/own" WALK_FIXTURES="$(dirname "$FIX")" run check_own_setup &&
  grep -q '^==> ok check_own_setup: kempt follows their repo with the starter as the layer subaud under it' "$W/out" &&
  ok "both links into their checkout and their own line kept is one ok line" || fail "own ok: $(cat "$W/out")"

own
rm "$W/home/.config/own/aliases"
cp "$FIX/config/own/aliases" "$W/home/.config/own/aliases"
WALK_OWN_REPO="$W/own" WALK_FIXTURES="$(dirname "$FIX")" run check_own_setup
rc=$?
[ "$rc" = 1 ] && grep -qF "==> FAILED check_own_setup: $W/home/.config/own/aliases is no longer a link into their checkout" "$W/out" &&
  ok "a link replaced by a file fails naming the file" || fail "link replaced (rc=$rc): $(cat "$W/out")"

own
grep -vxF -- "$EDIT" "$W/home/.config/kempt/repo/claude/CLAUDE.md" >"$W/claude.tmp"
cat "$W/claude.tmp" >"$W/home/.config/kempt/repo/claude/CLAUDE.md"
WALK_OWN_REPO="$W/own" WALK_FIXTURES="$(dirname "$FIX")" run check_own_setup
rc=$?
[ "$rc" = 1 ] && grep -qF "==> FAILED check_own_setup: $W/home/.claude/CLAUDE.md lost their own line" "$W/out" &&
  ok "their edited line gone fails naming the file" || fail "edit gone (rc=$rc): $(cat "$W/out")"

echo "own-setup with a starter branch"
branch
own
proposed="$(git -C "$W/starter.git" rev-parse feat)"
main="$(git -C "$W/starter.git" rev-parse main)"
layer="$W/home/layer checkout"
kempt_state "{\"repo_dir\":\"$repo\",\"repo_url\":\"$W/own\",\"layers\":[]}"
# As kempt clones the starter: with a rule in the clone that sends its address
# to itself, which must not win over the walk's.
printf 'git clone -q -c "url.$WALK_STARTER.insteadOf=$WALK_STARTER" "$WALK_STARTER" "$HOME/layer checkout"\n' >"$W/layer.sh"
# Clone again in the same walk shell after the setup process returns.
echo 'if [ "$1" = run_setup_line ]; then git clone -q "$WALK_STARTER" "$HOME/outside"; fi' >>"$W/person.sh"
walk_layer() {
  WALK_PERSON=own-setup WALK_STARTER="file://$W/starter.git" WALK_STARTER_REF=feat WALK_STARTER_COMMIT="$1" \
    WALK_OWN_REPO="$W/own" WALK_FIXTURES="$(dirname "$FIX")" WALK_SETUP_FILE="$W/layer.sh" run "$2"
}
walk_layer "$main" run_setup_line
[ "$?" = 1 ] && [ ! -e "$layer" ] && grep -F "$main" "$W/ev/steps.tsv" | grep -qF "$proposed" &&
  ok "a moved starter branch fails before setup with both commits" || fail "moved branch: $(cat "$W/out")"
walk_layer "$proposed" run_setup_line &&
  [ "$(git -C "$layer" rev-parse HEAD)" = "$proposed" ] &&
  [ "$(git -C "$layer" config remote.origin.url)" = "file://$W/starter.git" ] &&
  [ "$(git -C "$W/home/outside" rev-parse HEAD)" = "$main" ] &&
  ok "only the setup clone gets the proposal, keeping the starter URL" || fail "layer clone: $(cat "$W/out")"
layer_state() {
  kempt_state "{\"repo_dir\":\"$repo\",\"repo_url\":\"$W/own\",\"layers\":[{\"name\":\"subaud\",\"source\":{\"url\":\"file://$W/starter.git\",\"dir\":\"$1\"}}]}"
}
layer_state "$layer"
walk_layer "$proposed" check_own_setup &&
  ok "the proposed layer passes with their own base and edits" || fail "proposed layer: $(cat "$W/out")"
layer_state "$W/home/outside"
walk_layer "$proposed" check_own_setup
[ "$?" = 1 ] && grep -F "$main" "$W/out" | grep -qF "$proposed" &&
  ok "main in the layer's source.dir fails with both commits" || fail "wrong layer: $(cat "$W/out")"

echo "install_previous and check_updated"
# A fake access service: the fake curl answers GET /versions/<tool> from
# $FAKE/versions-<tool> (the JSON list's items), POST /links with a link to
# the path asked, and that link with $FAKE/latest-<tool>. It checks the token
# came in its curl config, never on its command line.
FAKE="$W/fake"
export FAKE
api() {
  rm -rf "$FAKE"
  mkdir -p "$FAKE" "$W/home/.config/subaud"
  printf 'sbt_TEST\n' >"$W/home/.config/subaud/token"
  tool curl '
out=""; cfg=""; data=""; url=""; hdr=""
case "$*" in *sbt_TEST*) echo "token on the command line" >&2; exit 99;; esac
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift ;;
    -D) hdr="$2"; shift ;;
    -K) cfg="$2"; shift ;;
    -w|-H) shift ;;
    --data-binary) data="${2#@}"; shift ;;
    -*) ;;
    *) url="$1" ;;
  esac
  shift
done
[ -n "$url" ] || url="$(sed -n "s/^url = \"\(.*\)\"$/\1/p" "$cfg")"
case "$url" in
  */versions/*)
    grep -q "Authorization: Bearer sbt_TEST" "$cfg" || { printf "{\"error\":\"sign_in\"}" >"$out"; printf 401; exit 0; }
    t="${url##*/}"
    if [ -f "$FAKE/versions-$t" ]; then printf "{\"tool\":\"%s\",\"versions\":[%s]}" "$t" "$(cat "$FAKE/versions-$t")" >"$out"; printf 200
    else printf "{\"error\":\"not_found\"}" >"$out"; printf 404; fi ;;
  */links)
    p="$(sed -n "s/.*\"path\":\"\([^\"]*\)\".*/\1/p" "$data")"
    printf "{\"url\":\"https://fake.invalid/dl/%s?Signature=x\"}" "$p" >"$out"; printf 200 ;;
  https://fake.invalid/dl/*.receipt\?*)
    t="${url#https://fake.invalid/dl/}"; t="${t%%/*}"
    [ -f "$FAKE/receipt-$t" ] || exit 22
    { printf "HTTP/2 200\r\n"; [ ! -f "$FAKE/modified-$t" ] || printf "last-modified: %s\r\n" "$(cat "$FAKE/modified-$t")"; printf "\r\n"; } >"$hdr"
    echo "$url" >>"$FAKE/receipts" ;;
  https://fake.invalid/dl/*/latest*)
    t="${url#https://fake.invalid/dl/}"; cat "$FAKE/latest-${t%%/*}" ;;
  *) exit 22 ;;
esac'
}
# release <tool> <latest> <version...>: what the fake service lists.
release() {
  t="$1"; printf '%s\n' "$2" >"$FAKE/latest-$t"; shift 2
  printf '"%s",' "$@" | sed 's/,$//' >"$FAKE/versions-$t"
}
two() {
  fresh
  api
  release alpha 1.2.0 1.0.0 1.1.0 1.2.0
  release beta 2.1.0 2.0.0 2.1.0
}

two
WALK_CORE="alpha beta" run choose_previous &&
  [ "$(cat "$W/ev/previous.tsv")" = "$(printf 'alpha\t1.1.0\t1.2.0\nbeta\t2.0.0\t2.1.0')" ] &&
  ok "by default each tool starts from its release before latest" || fail "default: $(cat "$W/out"; cat "$W/ev/previous.tsv")"

two
WALK_CORE="alpha beta" WALK_FROM="alpha=1.0.0" run choose_previous &&
  [ "$(cat "$W/ev/previous.tsv")" = "$(printf 'alpha\t1.0.0\t1.2.0\nbeta\t2.0.0\t2.1.0')" ] &&
  ok "a tool the from input names starts from that release, the others from the one before latest" ||
  fail "named: $(cat "$W/out"; cat "$W/ev/previous.tsv")"

two
WALK_CORE="alpha beta" WALK_FROM="alpha=0.9.0" run choose_previous
rc=$?
[ "$rc" = 1 ] && grep -qF "==> FAILED install_previous: from names alpha 0.9.0, which isn't a listed release of alpha (listed: 1.0.0, 1.1.0, 1.2.0)" "$W/out" &&
  ok "a named version that isn't listed fails naming it" || fail "not listed (rc=$rc): $(cat "$W/out")"

two
release beta 2.1.0 2.1.0
WALK_CORE="alpha beta" run choose_previous
rc=$?
[ "$rc" = 1 ] && grep -qF "==> FAILED install_previous: beta has only one listed release (2.1.0): there is no release before latest to update from" "$W/out" &&
  ok "a tool with only one listed release fails saying so" || fail "only one (rc=$rc): $(cat "$W/out")"

# A fake starter checkout with two download steps; the fake kempt keeps the
# kempt.toml it applied.
starter() {
  fresh
  repo="$W/home/.config/kempt/repo"
  git init -q -b main "$repo"
  printf '[[packages.a.download]]\n  site = "a.tools"\n  tool = "alpha"\n  setup = true\n\n[[packages.b.download]]\n  tool = "beta"\n' >"$repo/kempt.toml"
  g -C "$repo" add -A
  g -C "$repo" commit -q -m starter
  printf 'alpha\t1.1.0\t1.2.0\nbeta\t2.0.0\t2.1.0\n' >"$W/ev/previous.tsv"
  tool kempt 'cp "$HOME/.config/kempt/repo/kempt.toml" "$HOME/applied.toml"'
}

starter
run apply_pinned &&
  grep -A1 '^  tool = "alpha"$' "$W/home/applied.toml" | grep -qx '  version = "1.1.0"' &&
  grep -A1 '^  tool = "beta"$' "$W/home/applied.toml" | grep -qx '  version = "2.0.0"' &&
  [ -z "$(git -C "$W/home/.config/kempt/repo" status --porcelain)" ] &&
  ok "kempt applies the starter with each tool pinned, and the checkout is put back" ||
  fail "pin and restore: $(cat "$W/out"; cat "$W/home/applied.toml")"

starter
printf 'gamma\t3.0.0\t3.1.0\n' >>"$W/ev/previous.tsv"
run apply_pinned
rc=$?
[ "$rc" = 1 ] && grep -q "^==> FAILED install_previous: the starter's kempt.toml at .* has no download step for gamma" "$W/out" &&
  [ ! -e "$W/home/applied.toml" ] && [ -z "$(git -C "$W/home/.config/kempt/repo" status --porcelain)" ] &&
  ok "a tool the starter doesn't download fails naming it, and the checkout is put back" || fail "no step (rc=$rc): $(cat "$W/out")"

updated() {
  fresh
  api
  release alpha 1.2.0 1.0.0 1.1.0 1.2.0
  release beta 2.1.0 2.0.0 2.1.0
  printf 'alpha\t1.1.0\t1.2.0\nbeta\t2.0.0\t2.1.0\n' >"$W/ev/previous.tsv"
  tool alpha 'echo "alpha 1.2.0 (commit abc, 2026-12-11)"'
}

updated
tool beta 'echo "beta 2.1.0"'
WALK_CORE="alpha beta" run check_updated &&
  grep -q '^==> ok check_updated: every core tool moved to its latest release: alpha 1.1.0 -> 1.2.0, beta 2.0.0 -> 2.1.0' "$W/out" &&
  ok "every tool at the release latest names is one ok line" || fail "updated ok: $(cat "$W/out")"

updated
tool beta 'echo "beta 2.0.0"'
WALK_CORE="alpha beta" run check_updated
rc=$?
[ "$rc" = 1 ] && grep -qF '==> FAILED check_updated: beta is still at 2.0.0, the release it was installed at (latest is 2.1.0)' "$W/out" &&
  ok "a tool still at its earlier release fails naming it" || fail "not updated (rc=$rc): $(cat "$W/out")"

updated
release beta 2.2.0 2.0.0 2.1.0 2.2.0
printf 'alpha\t1.1.0\t1.2.0\nbeta\t2.0.0\t2.2.0\n' >"$W/ev/previous.tsv"
tool beta 'echo "beta 2.1.0"'
WALK_CORE="alpha beta" run check_updated
rc=$?
[ "$rc" = 1 ] && grep -qF '==> FAILED check_updated: beta moved from 2.0.0 to 2.1.0, not to its latest release 2.2.0' "$W/out" &&
  ok "a tool that moved, but not to latest, fails naming it" || fail "not latest (rc=$rc): $(cat "$W/out")"

updated
release beta 2.2.0 2.0.0 2.1.0 2.2.0
tool beta 'echo "beta 2.2.0"'
WALK_CORE="alpha beta" run check_updated &&
  grep -qF '==> ok check_updated: every core tool moved to its latest release: alpha 1.1.0 -> 1.2.0, beta 2.0.0 -> 2.2.0 (newer than 2.1.0, the latest before the line ran)' "$W/out" &&
  ok "a release listed after the recorded latest, landed between the line and the check, passes" || fail "newer: $(cat "$W/out")"

updated
release beta 2.2.0 2.0.0 2.1.0
tool beta 'echo "beta 2.2.0"'
WALK_CORE="alpha beta" run check_updated
rc=$?
[ "$rc" = 1 ] && grep -qF '==> FAILED check_updated: beta moved from 2.0.0 to 2.2.0, not to its latest release 2.1.0' "$W/out" &&
  ok "a newer version the list doesn't show fails" || fail "unlisted (rc=$rc): $(cat "$W/out")"

updated
tool beta 'echo "beta dev"'
printf 'beta\tafter-line\tbeta 2.1.0 (rel0001, 2026-12-10)\tbeta dev\n' >"$W/ev/build.tsv"
WALK_CORE="alpha beta" run check_updated &&
  grep -qF 'beta 2.0.0 -> 2.1.0' "$W/out" &&
  ok "a tool of the build is checked at the version the line left, before put_build replaced it" || fail "build left: $(cat "$W/out")"

# major <what the line printed>: beta's newest release is a new major,
# 3.0.0, and the line (kempt update) left beta at 2.0.0.
major() {
  updated
  release beta 3.0.0 2.0.0 2.1.0 3.0.0
  printf 'alpha\t1.1.0\t1.2.0\nbeta\t2.0.0\t3.0.0\n' >"$W/ev/previous.tsv"
  tool beta 'echo "beta 2.0.0"'
  printf 'package beta\n%s\n' "$1" >"$W/ev/setup-out.txt"
}
# As kempt prints it, in its plan (a tool with a release setup) or on its own.
HELD='held beta 2.0.0 -> 3.0.0 (major release): run kempt upgrade beta'
# plain <tool> <to> <tool to take>: kempt update's plain words for a tool that
# waits at a new major version, among the rows that aren't one.
plain() {
  printf '%s\n' 'Programs · 1' '  alpha              1.1.0 → 1.2.0' '' \
    'Homebrew also moves · 1' '  vhs               0.12.1 → 2.0.1   a new major version, not in your setup' '' \
    'Waiting · 2' "  $1               2.0.0 → $2   a new major version" "    To take it: kempt upgrade $3" \
    '  MarkEdit          1.37.1 → 1.38.0   it is open' '    Quit MarkEdit, then update again.' '' \
    'Still waiting · 2' "  $1 $2        a new major version: kempt upgrade $3" \
    '  MarkEdit 1.38.0   quit MarkEdit, then update again'
}

for line in "  ^ $HELD" "$HELD" "$(plain beta 3.0.0 beta)"; do
  major "$line"
  WALK_CORE="alpha beta" run check_updated &&
    grep -qF '==> ok check_updated: every core tool moved to its latest release, or was held at a new major one: alpha 1.1.0 -> 1.2.0, beta held at 2.0.0 (kempt upgrade beta takes 3.0.0)' "$W/out" &&
    [ "$(cat "$W/ev/held.tsv")" = "$(printf 'beta\t2.0.0\t3.0.0')" ] &&
    ok "a tool held at a new major release and named passes: $(printf '%s\n' "$line" | grep -m 1 beta)" || fail "held: $(cat "$W/out")"
done

major "  ^ $HELD"
printf 'alpha\t1.1.0\t1.2.0\nbeta\t2.0.0\t2.1.0\n' >"$W/ev/previous.tsv"
WALK_CORE="alpha beta" run check_updated && grep -qF 'beta held at 2.0.0 (kempt upgrade beta takes 3.0.0)' "$W/out" &&
  ok "a new major released between the recorded latest and the line is held too" || fail "major landed: $(cat "$W/out")"

# not_held <what> <what the line printed>: check_updated fails on beta.
not_held() {
  WALK_CORE="alpha beta" run check_updated
  rc=$?
  [ "$rc" = 1 ] && grep -qF "==> FAILED check_updated: beta is still at 2.0.0, the release it was installed at (latest is $2)" "$W/out" &&
    ok "$1 fails" || fail "$1 (rc=$rc): $(cat "$W/out")"
}
major "nothing about it"
not_held "a new major release the line didn't name as held" 3.0.0
major "  ^ held beta 2.0.0 -> 3.0.0 (major release)"
not_held "a held tool named without its kempt upgrade" 3.0.0
major "  ^ held beta 2.0.0 -> 4.0.0 (major release): run kempt upgrade beta"
not_held "a tool held at a release the list doesn't show" 3.0.0
major "$(plain beta 4.0.0 beta)"
not_held "a plain line naming a release the list doesn't show" 3.0.0
major "$(plain gamma 3.0.0 gamma)"
not_held "a plain line naming another tool" 3.0.0
major "$(plain beta 3.0.0 gamma)"
not_held "a plain line whose To take it names another tool" 3.0.0
major "$(printf '%s\n' 'Programs · 1' '  beta   2.0.0 → 3.0.0' '    To take it: kempt upgrade beta')"
not_held "a plain row that doesn't say a new major version" 3.0.0
major "$(printf '%s\n' 'Homebrew also moves · 1' '  beta   2.0.0 → 3.0.0   a new major version, not in your setup' '    To take it: kempt upgrade beta')"
not_held "a plain row for a program not in the setup" 3.0.0
major "  ^ held beta 2.0.0 -> 2.1.0 (major release): run kempt upgrade beta"
release beta 2.1.0 2.0.0 2.1.0
printf 'alpha\t1.1.0\t1.2.0\nbeta\t2.0.0\t2.1.0\n' >"$W/ev/previous.tsv"
not_held "a tool held at a release that isn't a new major" 2.1.0

major "  ^ $HELD"
tool beta 'echo "beta 3.0.0"'
WALK_CORE="alpha beta" run check_updated
rc=$?
[ "$rc" = 1 ] && grep -qF '==> FAILED check_updated: beta went from 2.0.0 to 3.0.0, a new major release, without kempt upgrade' "$W/out" &&
  ok "a tool the update took to a new major release fails" || fail "crossed (rc=$rc): $(cat "$W/out")"

# kempt itself: its update takes it to a new major release, never holds it.
kempt_major() {
  updated
  release kempt 1.0.0 0.9.0 1.0.0
  printf 'kempt\t0.9.0\t1.0.0\n' >"$W/ev/previous.tsv"
  printf 'held kempt 0.9.0 -> 1.0.0 (major release): run kempt upgrade kempt\n' >"$W/ev/setup-out.txt"
  tool kempt "echo 'kempt $1'"
}
kempt_major 1.0.0
WALK_CORE=kempt run check_updated && grep -qF 'moved to its latest release: kempt 0.9.0 -> 1.0.0' "$W/out" &&
  ok "kempt itself goes to its new major release" || fail "kempt major: $(cat "$W/out")"
kempt_major 0.9.0
WALK_CORE=kempt run check_updated
rc=$?
[ "$rc" = 1 ] && grep -qF '==> FAILED check_updated: kempt is still at 0.9.0' "$W/out" &&
  ok "kempt itself held fails" || fail "kempt held (rc=$rc): $(cat "$W/out")"

echo "upgrade_held"
# upgrading <kempt body>: beta is held, and kempt upgrade does this.
upgrading() {
  major "  ^ $HELD"
  printf 'beta\t2.0.0\t3.0.0\n' >"$W/ev/held.tsv"
  tool kempt "$1"
}
upgrading 'echo "$*" >>"$HOME/kempt.log"; printf "#!/bin/sh\necho beta 3.0.0\n" >"$HOME/.local/bin/beta"'
run upgrade_held && [ "$(cat "$W/home/kempt.log")" = "upgrade -yes beta" ] &&
  grep -qF '==> ok upgrade_held: kempt upgrade took each held tool to its new major release: beta 2.0.0 -> 3.0.0' "$W/out" &&
  ok "kempt upgrade takes the held tool to its new major release" || fail "upgrade: $(cat "$W/out")"

upgrading 'echo "everything up to date"'
run upgrade_held
rc=$?
[ "$rc" = 1 ] && grep -qF '==> FAILED upgrade_held: beta is at 2.0.0 after kempt upgrade beta, not at 3.0.0' "$W/out" &&
  ok "a tool kempt upgrade leaves behind fails" || fail "not upgraded (rc=$rc): $(cat "$W/out")"

upgrading 'exit 1'
run upgrade_held
rc=$?
[ "$rc" = 1 ] && grep -qF '==> FAILED upgrade_held: kempt upgrade beta exited 1' "$W/out" &&
  ok "a kempt upgrade that fails is named" || fail "upgrade failed (rc=$rc): $(cat "$W/out")"

upgrading 'echo "$*" >>"$HOME/kempt.log"'
: >"$W/ev/held.tsv"
run upgrade_held && [ ! -e "$W/home/kempt.log" ] && [ ! -e "$W/ev/steps.tsv" ] &&
  ok "with nothing held, kempt upgrade isn't run" || fail "nothing held: $(cat "$W/out")"

two
tool alpha 'echo "alpha 1.1.0"'
tool beta 'echo "beta 2.0.0"'
printf 'alpha\t1.1.0\t1.1.0\nbeta\t2.0.0\t2.0.0\n' >"$W/ev/previous.tsv"
WALK_CORE="alpha beta" run record_latest &&
  [ "$(cat "$W/ev/previous.tsv")" = "$(printf 'alpha\t1.1.0\t1.2.0\nbeta\t2.0.0\t2.1.0')" ] &&
  ok "record_latest puts each tool's latest, read now, in previous.tsv" || fail "record: $(cat "$W/out"; cat "$W/ev/previous.tsv")"

echo "release_published and starter_when"
api
echo '{}' >"$FAKE/receipt-kempt"
echo 'Sat, 12 Dec 2026 18:01:02 GMT' >"$FAKE/modified-kempt"
printf 'set -eu\n. "%s"\nstarter_when "$1"\nprintf "when=%%s\\n" "$when"\n' "$LIB" >"$W/when.sh"
when_run() { env -u XDG_CONFIG_HOME HOME="$W/home" WALK_EVIDENCE="$W/ev" WALK_PLATFORM=linux_amd64 PATH="$W/home/.local/bin:$PATH" sh "$W/when.sh" "$1" >"$W/out" 2>&1; }
when_run 0.134.0 &&
  grep -qx 'https://fake.invalid/dl/kempt/0.134.0/kempt_linux_amd64.tar.gz.receipt?Signature=x' "$FAKE/receipts" &&
  grep -qF "kempt 0.134.0 was published at Sat, 12 Dec 2026 18:01:02 GMT (its receipt's Last-Modified)" "$W/out" &&
  grep -qx 'when=Sat, 12 Dec 2026 18:01:02 GMT' "$W/out" &&
  ok "the starter's time is kempt's release's receipt's Last-Modified, fetched through a signed link" || fail "published: $(cat "$W/out")"
rm "$FAKE/modified-kempt"
when_run 0.134.0 && grep -qx 'when=day' "$W/out" && grep -qF "receipt has no Last-Modified" "$W/out" &&
  ok "a receipt with no Last-Modified falls back to the day, saying so" || fail "no header: $(cat "$W/out")"
rm "$FAKE/receipt-kempt"
when_run 0.134.0
rc=$?
[ "$rc" = 1 ] && grep -qF "==> FAILED install_previous: kempt 0.134.0's publish time: could not fetch kempt/0.134.0/kempt_linux_amd64.tar.gz.receipt" "$W/out" &&
  ok "a receipt that can't be fetched fails install_previous" || fail "no receipt (rc=$rc): $(cat "$W/out")"

echo "put_build"
# A fake pull request build: tarballs as go-release packages them, each
# holding a fake binary at its top that prints its version line, and whose
# serve --stop removes its page server's entry. The build's commit is
# abc1234…, the releases' fed9876; the fake access service lists 1.2.0 and
# 0.128.0 as releases.
PLAT=linux_amd64
COMMIT=abc1234def5678abc1234def5678abc1234def56
# tarball <tool> <platform> <version line> [script body]
tarball() {
  mkdir -p "$W/build" "$W/pack"
  printf '#!/bin/sh\ncase "$1" in version) echo "%s";; serve) echo "$*" >>"$HOME/serve.log"; rm -f "$HOME/.local/state/%s/live/serve.json";; esac\n%s\n' "$3" "$1" "${4:-}" >"$W/pack/$1"
  chmod 755 "$W/pack/$1"
  tar -C "$W/pack" -czf "$W/build/$1_$2.tar.gz" "$1"
  rm -f "$W/pack/$1"
}
build() {
  fresh
  api
  release alpha 1.2.0 1.1.0 1.2.0
  release kempt 0.128.0 0.127.0 0.128.0
  release cast 1.0.0 1.0.0
  rm -rf "$W/build"
  for p in linux_amd64 darwin_arm64; do
    tarball alpha "$p" "alpha 1.2.0 (abc1234, 2026-12-11)"
    tarball kempt "$p" "kempt 0.128.0 (abc1234, 2026-12-11)"
  done
  tool alpha 'echo "alpha 1.2.0 (fed9876, 2026-12-10)"'
  # Never the machine's own cast or tmux: no session to open again.
  tool cast 'echo "{\"sessions\":[]}"'
  tool tmux 'exit 0'
}
# put <when>: put_build for this fake machine, built from COMMIT.
put() { WALK_BUILD="$W/build" WALK_PLATFORM="$PLAT" WALK_BUILD_COMMIT="$COMMIT" run put_build "$1"; }

build
put after-line &&
  grep -qF '==> ok put_build: the build replaced what the line installed: alpha: alpha 1.2.0 (fed9876, 2026-12-10) -> alpha 1.2.0 (abc1234, 2026-12-11); kempt: none -> kempt 0.128.0 (abc1234, 2026-12-11)' "$W/out" &&
  [ "$("$W/home/.local/bin/alpha" version)" = "alpha 1.2.0 (abc1234, 2026-12-11)" ] &&
  grep -qF "$(printf 'alpha\tafter-line\talpha 1.2.0 (fed9876, 2026-12-10)\talpha 1.2.0 (abc1234, 2026-12-11)')" "$W/ev/build.tsv" &&
  ok "after the line every tool's binary is put in place, its versions before and after in one line and build.tsv" || fail "after-line: $(cat "$W/out")"

build
put before-line &&
  grep -q "^==> ok put_build: kempt's build is in place before the line: kempt: none -> kempt 0.128.0 (abc1234" "$W/out" &&
  [ "$("$W/home/.local/bin/alpha" version)" = "alpha 1.2.0 (fed9876, 2026-12-10)" ] &&
  ok "before the line only kempt's build is put in place" || fail "before-line: $(cat "$W/out")"

build
rm "$W/build/alpha_linux_amd64.tar.gz"
put after-line
rc=$?
[ "$rc" = 1 ] && grep -qF '==> FAILED put_build: the build has no tarball for this machine (linux_amd64) of: alpha_linux_amd64.tar.gz' "$W/out" &&
  [ "$("$W/home/.local/bin/alpha" version)" = "alpha 1.2.0 (fed9876, 2026-12-10)" ] &&
  ok "a tool with no tarball for this machine fails naming it, replacing nothing" || fail "missing (rc=$rc): $(cat "$W/out")"

build
WALK_BUILD_TOOLS="alpha gamma kempt" put after-line
rc=$?
[ "$rc" = 1 ] && grep -qF '==> FAILED put_build: the build has no tarball for this machine (linux_amd64) of: gamma_linux_amd64.tar.gz' "$W/out" &&
  ok "a tool the caller names with no tarball at all fails naming it" || fail "named missing (rc=$rc): $(cat "$W/out")"

build
printf 'x\n' >"$W/pack/other"
tar -C "$W/pack" -czf "$W/build/alpha_linux_amd64.tar.gz" other
put after-line
rc=$?
[ "$rc" = 1 ] && grep -qF '==> FAILED put_build: alpha_linux_amd64.tar.gz holds no alpha binary at its top' "$W/out" &&
  ok "a tarball without its tool's binary fails naming it" || fail "no binary (rc=$rc): $(cat "$W/out")"

build
WALK_BUILD="$W/build" WALK_PLATFORM="$PLAT" WALK_BUILD_COMMIT=0123456789abcdef run put_build after-line
rc=$?
[ "$rc" = 1 ] && grep -qF "==> FAILED put_build: alpha's build reports \"alpha 1.2.0 (abc1234, 2026-12-11)\", which doesn't carry the pull request's commit 0123456789ab" "$W/out" &&
  ok "a build whose version doesn't carry the caller's commit fails naming the tool" || fail "commit (rc=$rc): $(cat "$W/out")"

build
tarball alpha "$PLAT" "alpha 1.3.0 (abc1234, 2026-12-11)"
put after-line
rc=$?
[ "$rc" = 1 ] && grep -qF "==> FAILED put_build: alpha's build reports \"alpha 1.3.0 (abc1234, 2026-12-11)\", and 1.3.0 isn't a release of alpha (latest listed: 1.2.0): stamp the build with the latest release's version and your head commit" "$W/out" &&
  ok "a build stamped with a version that isn't a release fails, saying how to stamp it" || fail "unreleased (rc=$rc): $(cat "$W/out")"

build
mkdir -p "$W/home/.local/state/alpha/live"
: >"$W/home/.local/state/alpha/live/serve.json"
put after-line &&
  grep -qF 'stopped the page server the line started for alpha, so the build serves it' "$W/out" &&
  [ ! -e "$W/home/.local/state/alpha/live/serve.json" ] && grep -qx 'serve --stop' "$W/home/serve.log" &&
  ok "a tool whose page server is running has it stopped, so its page is the build's" || fail "serve stop: $(cat "$W/out")"

if [ "$(uname -s)" = Darwin ]; then
  build
  (cd "$W/pack" && tar -xzf "$W/build/alpha_$PLAT.tar.gz" && xattr -w com.apple.quarantine "0081;00000000;Safari;" alpha &&
    tar -czf "$W/build/alpha_$PLAT.tar.gz" alpha && rm alpha)
  put after-line &&
    grep -qF 'alpha: alpha 1.2.0 (fed9876, 2026-12-10) -> alpha 1.2.0 (abc1234, 2026-12-11) (its quarantine mark cleared' "$W/out" &&
    ! xattr -p com.apple.quarantine "$W/home/.local/bin/alpha" >/dev/null 2>&1 &&
    ok "a quarantined binary has its mark cleared, as a local build has none" || fail "quarantine: $(cat "$W/out")"
else
  echo "  SKIP the quarantine mark (macOS only)"
fi

echo "put_build: what the line left running"
# A process of the release the line left running: a small binary that
# sleeps, named for the tool in the person's ~/.local/bin, started before
# put_build. (Not a link to sleep: a multi-call coreutils reads its name.)
mkdir -p "$W/cc"
printf '#include <stdio.h>\n#include <string.h>\n#include <unistd.h>\nint main(int c, char **v) { if (c > 1 && !strcmp(v[1], "version")) { puts("alpha 1.2.0 (fed9876, 2026-12-10)"); return 0; } sleep(60); return 0; }\n' >"$W/cc/sleeper.c"
cc -o "$W/cc/sleeper" "$W/cc/sleeper.c" || echo "  (no cc: the tests below that need a real binary fail)"
release_proc() {
  cp "$W/cc/sleeper" "$W/home/.local/bin/alpha"
  "$W/home/.local/bin/alpha" 60 &
  echo $! >"$W/alpha.pid"
  sleep 0.5
}
build
release_proc
put after-line
rc=$?
kill "$(cat "$W/alpha.pid")" 2>/dev/null
[ "$rc" = 1 ] && grep -qF "==> FAILED put_build: still running the release after put_build: $(cat "$W/alpha.pid") $W/home/.local/bin/alpha 60" "$W/out" &&
  ok "a process of the release that nothing restarts fails the step, naming it" || fail "survivor (rc=$rc): $(cat "$W/out")"

# One that starts the build in its own process, as kempt's page does: the pid
# stays, and what it runs is the build.
build
printf '#include <stdio.h>\n#include <string.h>\n#include <sys/stat.h>\n#include <unistd.h>\nint main(int c, char **v) { struct stat a, b; if (c > 1 && !strcmp(v[1], "version")) { puts("alpha 1.2.0 (" SHA ", 2026-12-11)"); return 0; } stat(v[0], &a); for (int i = 0; i < 600; i++) { if (!stat(v[0], &b) && a.st_ino != b.st_ino) execv(v[0], v); usleep(100000); } return 0; }\n' >"$W/cc/again.c"
cc -DSHA='"fed9876"' -o "$W/home/.local/bin/alpha" "$W/cc/again.c" && cc -DSHA='"abc1234"' -o "$W/pack/alpha" "$W/cc/again.c" &&
  tar -C "$W/pack" -czf "$W/build/alpha_$PLAT.tar.gz" alpha
"$W/home/.local/bin/alpha" serve &
echo $! >"$W/alpha.pid"
sleep 0.5
put after-line
rc=$?
kill -0 "$(cat "$W/alpha.pid")" 2>/dev/null && alive=1 || alive=0
kill "$(cat "$W/alpha.pid")" 2>/dev/null
[ "$rc" = 0 ] && [ "$alive" = 1 ] &&
  ok "a process that starts the build under its own pid is not the release" || fail "same pid (rc=$rc, alive=$alive): $(cat "$W/out")"

build
release_proc
mkdir -p "$W/home/Library/LaunchAgents"
printf '<string>exec "$HOME/.local/bin/alpha" serve</string>\n' >"$W/home/Library/LaunchAgents/tools.alpha.serve.plist"
tool launchctl 'echo "$*" >>"$HOME/launchctl.log"; kill "$(cat "'"$W"'/alpha.pid")"'
put after-line &&
  grep -qF "restarted with the build: launchd's tools.alpha.serve" "$W/out" &&
  grep -q "^kickstart -k gui/[0-9]*/tools.alpha.serve$" "$W/home/launchctl.log" &&
  ok "a launchd service running a replaced tool is restarted with the build" || fail "launchd (rc=$?): $(cat "$W/out")"
kill "$(cat "$W/alpha.pid")" 2>/dev/null

echo "put_build: the page server"
# Real binaries, so the page's process runs a file whose inode put_build can
# check. The page server's entry is serve.json with its pid. The release's
# server: the sleeper, its entry written for it. The build's binary prints its
# version; serve writes its entry and stays; serve --stop logs, then stops
# the entry's process and removes the entry, unless the build is made with
# STOPS=0 (a stop that doesn't stop it).
printf '%s\n' '#include <stdio.h>' '#include <stdlib.h>' '#include <string.h>' '#include <signal.h>' '#include <unistd.h>' \
  'int main(int c, char **v) {' \
  '  char e[4096], l[4096]; snprintf(e, sizeof e, "%s/.local/state/alpha/live/serve.json", getenv("HOME"));' \
  '  snprintf(l, sizeof l, "%s/serve.log", getenv("HOME"));' \
  '  if (c > 1 && !strcmp(v[1], "version")) { puts("alpha 1.2.0 (abc1234, 2026-12-11)"); return 0; }' \
  '  if (c > 2 && !strcmp(v[2], "--stop")) { FILE *f = fopen(l, "a"); fputs("serve --stop\n", f); fclose(f);' \
  '    if (!STOPS) return 1; int p = 0; f = fopen(e, "r"); if (f) { fscanf(f, "{\"pid\": %d", &p); fclose(f); }' \
  '    if (p) kill(p, SIGTERM); unlink(e); return 0; }' \
  '  if (c > 1 && !strcmp(v[1], "serve")) { FILE *f = fopen(e, "w"); fprintf(f, "{\"pid\": %d}\n", getpid()); fclose(f); sleep(60); }' \
  '  return 0; }' >"$W/cc/server.c"
# served_build [stops]: the build's tarball holds the real server binary.
served_build() {
  build
  cc -DSTOPS="${1:-1}" -o "$W/pack/alpha" "$W/cc/server.c" && tar -C "$W/pack" -czf "$W/build/alpha_$PLAT.tar.gz" alpha && rm "$W/pack/alpha"
  mkdir -p "$W/home/.local/state/alpha/live"
}
# release_serving [binary]: the release's page server, from ~/.local/bin/alpha
# or binary, its entry naming it.
release_serving() {
  bin="${1:-$W/home/.local/bin/alpha}"
  cp "$W/cc/sleeper" "$bin"
  "$bin" 60 &
  echo $! >"$W/alpha.pid"
  printf '{"pid": %s}\n' "$(cat "$W/alpha.pid")" >"$W/home/.local/state/alpha/live/serve.json"
  sleep 0.5
}
stop_servers() {
  kill "$(cat "$W/alpha.pid")" "$(sed -n 's/.*"pid": \([0-9]*\).*/\1/p' "$W/home/.local/state/alpha/live/serve.json" 2>/dev/null)" 2>/dev/null
  true
}
plist_for_alpha() {
  mkdir -p "$W/home/Library/LaunchAgents"
  printf '<string>exec "$HOME/.local/bin/alpha" serve --foreground</string>\n' >"$W/home/Library/LaunchAgents/tools.alpha.serve.plist"
}

served_build
release_serving
plist_for_alpha
# kickstart -k: the service's process (the release's server) stops, and
# launchd starts the binary now in place, which serves the page.
tool launchctl 'echo "$*" >>"$HOME/launchctl.log"; kill "$(cat "'"$W"'/alpha.pid")"; "$HOME/.local/bin/alpha" serve >/dev/null 2>&1 </dev/null &'
put after-line
rc=$?
spid="$(sed -n 's/.*"pid": \([0-9]*\).*/\1/p' "$W/home/.local/state/alpha/live/serve.json")"
[ "$rc" = 0 ] && grep -qF "restarted the service that runs the page server, so the build serves it: launchd's tools.alpha.serve" "$W/out" &&
  grep -qF 'the page server of alpha runs the build' "$W/out" &&
  [ ! -e "$W/home/serve.log" ] && [ "$(grep -c kickstart "$W/home/launchctl.log")" = 1 ] &&
  [ -n "$spid" ] && [ "$spid" != "$(cat "$W/alpha.pid")" ] && kill -0 "$spid" &&
  ok "a page server a launchd service runs is restarted by the service, with no serve --stop, and its process runs the build" ||
  fail "service page (rc=$rc): $(cat "$W/out"; cat "$W/home/serve.log" 2>/dev/null)"
stop_servers

served_build
release_serving
put after-line
rc=$?
[ "$rc" = 0 ] && grep -qx 'serve --stop' "$W/home/serve.log" &&
  grep -qF 'stopped the page server the line started for alpha, so the build serves it' "$W/out" &&
  ! kill -0 "$(cat "$W/alpha.pid")" 2>/dev/null && [ ! -e "$W/home/.local/state/alpha/live/serve.json" ] &&
  ok "a page server no service runs is stopped with serve --stop" || fail "plain page (rc=$rc): $(cat "$W/out")"
stop_servers

# A page server that starts another binary in its place by itself, as kempt's
# does: a stop after the swap would come too late.
served_build
printf '#include <signal.h>\n#include <stdio.h>\n#include <string.h>\n#include <sys/stat.h>\n#include <unistd.h>\nint main(int c, char **v) { struct stat a, b; if (c > 1 && !strcmp(v[1], "version")) { puts("alpha 1.2.0 (fed9876, 2026-12-10)"); return 0; } stat(v[0], &a); for (int i = 0; i < 6000; i++) { if (!stat(v[0], &b) && a.st_ino != b.st_ino) { FILE *f = fopen(v[2], "w"); fclose(f); signal(SIGTERM, SIG_IGN); } usleep(10000); } return 0; }\n' >"$W/cc/page.c"
cc -o "$W/home/.local/bin/alpha" "$W/cc/page.c"
rm -f "$W/saw-swap"
"$W/home/.local/bin/alpha" serve "$W/saw-swap" &
echo $! >"$W/alpha.pid"
printf '{"pid": %s}\n' "$(cat "$W/alpha.pid")" >"$W/home/.local/state/alpha/live/serve.json"
sleep 0.5
put after-line
rc=$?
[ "$rc" = 0 ] && [ ! -e "$W/saw-swap" ] && ! kill -0 "$(cat "$W/alpha.pid")" 2>/dev/null &&
  ok "the page server is stopped, and gone, before the build goes in" || fail "stop first (rc=$rc): $(cat "$W/out")"
kill -9 "$(cat "$W/alpha.pid")" 2>/dev/null
stop_servers

# The release's server outside ~/.local/bin (so nothing else names it), a
# service whose restart leaves it, and a serve --stop that doesn't stop it.
served_build 0
mkdir -p "$W/rel"
release_serving "$W/rel/alpha"
plist_for_alpha
tool launchctl 'echo "$*" >>"$HOME/launchctl.log"'
WALK_SERVE_WAIT=2 put after-line
rc=$?
[ "$rc" = 1 ] && grep -qF "==> FAILED put_build: alpha's page server doesn't run the build at $W/home/.local/bin/alpha after 2s: pid $(cat "$W/alpha.pid") runs " "$W/out" &&
  grep -qF "rel/alpha" "$W/out" &&
  ok "a page server still on the release fails the step, naming the tool and the binary it runs" || fail "release page (rc=$rc): $(cat "$W/out")"
stop_servers

# The person's session: a fake cast (the build's) that lists the session and
# logs cast new and cast window; tmux logs kill-server; claude is on PATH.
build
for p in linux_amd64 darwin_arm64; do
  tarball cast "$p" "cast 1.0.0 (abc1234, 2026-12-11)" '
case "$1" in
  list) echo "{\"sessions\":[{\"name\":\"subaud-start/start\",\"socket\":\"cast-subaud-start\"}]}" ;;
  new) shift; echo "new $*" >>"$HOME/cast.log"; echo "{\"socket\":\"/tmp/s\",\"pane\":\"%1\"}" ;;
  window) shift; echo "window $*" >>"$HOME/cast.log" ;;
esac'
done
tool tmux 'echo "$*" >>"$HOME/tmux.log"'
tool claude 'exit 0'
put after-line &&
  grep -qx 'new subaud-start/start --agent claude --no-sidebar --json --command '"$W"'/home/.local/bin/claude Get me started with subaud.' "$W/home/cast.log" &&
  grep -qx 'window --socket /tmp/s --pane %1' "$W/home/cast.log" &&
  grep -qx -- '-L cast-subaud-start kill-server' "$W/home/tmux.log" &&
  grep -qF 'restarted with the build: the session subaud-start/start (cast new, as setup.sh opens it)' "$W/out" &&
  ok "cast's build opens the person's session again, as setup.sh opens it" || fail "session (rc=$?): $(cat "$W/out"; cat "$W/home/cast.log")"

echo "kempt_watch: which kempt the line's kempt commands ran"
# A real binary for kempt's build (a fake script runs as sh, not as kempt):
# version prints its line (after a second with SLOW set, so the watcher sees
# it); anything else takes a second.
if command -v cc >/dev/null 2>&1; then
  mkdir -p "$W/cc"
  printf '#include <stdio.h>\n#include <stdlib.h>\n#include <string.h>\n#include <unistd.h>\nint main(int c, char **v) { if (c > 1 && !strcmp(v[1], "version")) { if (getenv("SLOW")) sleep(1); puts(LINE); return 0; } sleep(1); return 0; }\n' >"$W/cc/k.c"
  cc -DLINE='"kempt 0.128.0 (abc1234, 2026-12-11)"' -o "$W/cc/kempt" "$W/cc/k.c"
  cc -DLINE='"kempt 0.128.0 (fed9876, 2026-12-10)"' -o "$W/cc/kempt-release" "$W/cc/k.c"
  kbuild() {
    build
    for p in linux_amd64 darwin_arm64; do
      cp "$W/cc/kempt" "$W/pack/kempt"
      tar -C "$W/pack" -czf "$W/build/kempt_$p.tar.gz" kempt
      rm -f "$W/pack/kempt"
    done
  }
  # The fake line runs kempt init with the kempt it finds, shows where kempt's
  # installer would install, then puts kempt's release in place as kempt
  # init's apply does; with release_first, before running kempt.
  kbuild
  printf '%s\n' 'echo "kempt installer into: ${KEMPT_INSTALL_DIR:-default}"' \
    '"$HOME/.local/bin/kempt" init -yes' \
    'cp "'"$W"'/cc/kempt-release" "$HOME/.local/bin/kempt.new" && mv -f "$HOME/.local/bin/kempt.new" "$HOME/.local/bin/kempt"' >"$W/site/line.sh"
  WALK_BUILD="$W/build" WALK_PLATFORM="$PLAT" WALK_BUILD_COMMIT="$COMMIT" WALK_KEMPT_ASIDE="$W/aside" \
    WALK_SETUP_URL="file://$W/site/missing.sh" WALK_SETUP_FILE="$W/site/line.sh" run run_setup_line &&
    grep -qF "kempt installer into: $W/aside" "$W/out" &&
    grep -qF "$(printf 'kempt\tline-ran\t%s/home/.local/bin/kempt init -yes\tbuild' "$W")" "$W/ev/build.tsv" &&
    grep -qF "$(printf 'kempt\tafter-line\tkempt 0.128.0 (fed9876, 2026-12-10)\tkempt 0.128.0 (abc1234, 2026-12-11)')" "$W/ev/build.tsv" &&
    grep -qF "the line ran kempt's build for: $W/home/.local/bin/kempt init -yes" "$W/out" &&
    [ "$("$W/home/.local/bin/kempt" version)" = "kempt 0.128.0 (abc1234, 2026-12-11)" ] &&
    [ "$("$W/home/.local/bin/alpha" version)" = "alpha 1.2.0 (abc1234, 2026-12-11)" ] &&
    ok "kempt's build runs the line's kempt command, seen by the inode it runs; after it every tool's build goes in, kempt's again" ||
    fail "kempt first: $(cat "$W/out"; cat "$W/ev/build.tsv")"

  kbuild
  printf '%s\n' '"$HOME/.local/bin/kempt" init -yes' \
    'cp "'"$W"'/cc/kempt-release" "$HOME/.local/bin/kempt.new" && mv -f "$HOME/.local/bin/kempt.new" "$HOME/.local/bin/kempt"' \
    '"$HOME/.local/bin/kempt" apply -yes' >"$W/site/line.sh"
  WALK_BUILD="$W/build" WALK_PLATFORM="$PLAT" WALK_BUILD_COMMIT="$COMMIT" WALK_KEMPT_ASIDE="$W/aside" \
    WALK_SETUP_URL="file://$W/site/missing.sh" WALK_SETUP_FILE="$W/site/line.sh" run run_setup_line
  rc=$?
  [ "$rc" = 1 ] && grep -qF "==> FAILED put_build: the line ran kempt's release, not its build, for: $W/home/.local/bin/kempt apply -yes" "$W/out" &&
    grep -qF "$(printf 'kempt\tline-ran\t%s/home/.local/bin/kempt init -yes\tbuild' "$W")" "$W/ev/build.tsv" &&
    ok "a kempt command the line ran after kempt's release was put back fails the step, naming it" || fail "release ran (rc=$rc): $(cat "$W/out")"

  # A probe (kempt version, as a session's status call runs it) started after
  # the line's apply put the release back runs the release: recorded, not
  # judged.
  kbuild
  printf '%s\n' '"$HOME/.local/bin/kempt" init -yes' \
    'cp "'"$W"'/cc/kempt-release" "$HOME/.local/bin/kempt.new" && mv -f "$HOME/.local/bin/kempt.new" "$HOME/.local/bin/kempt"' \
    'SLOW=1 "$HOME/.local/bin/kempt" version' >"$W/site/line.sh"
  WALK_BUILD="$W/build" WALK_PLATFORM="$PLAT" WALK_BUILD_COMMIT="$COMMIT" WALK_KEMPT_ASIDE="$W/aside" \
    WALK_SETUP_URL="file://$W/site/missing.sh" WALK_SETUP_FILE="$W/site/line.sh" run run_setup_line
  rc=$?
  [ "$rc" = 0 ] && grep -qF "==> ok put_build: the build replaced what the line installed" "$W/out" &&
    grep -qF "$(printf 'kempt\tprobe\t%s/home/.local/bin/kempt version\trelease' "$W")" "$W/ev/build.tsv" &&
    grep -qF "the line ran kempt's build for: $W/home/.local/bin/kempt init -yes" "$W/out" &&
    ! grep -qF "line-ran	$W/home/.local/bin/kempt version" "$W/ev/build.tsv" &&
    ok "a kempt version probe running the release after the line's apply is recorded as a probe and doesn't fail the step" ||
    fail "probe (rc=$rc): $(cat "$W/out"; cat "$W/ev/build.tsv")"
else
  echo "  SKIP kempt_watch (no cc to build a real binary)"
fi

echo "run_setup_line with a setup file"
fresh
printf 'echo "ran the pull request.s own setup"\n' >"$W/site/own-line.sh"
WALK_SETUP_URL="file://$W/site/missing.sh" WALK_SETUP_FILE="$W/site/own-line.sh" run run_setup_line &&
  grep -qF 'ran the pull request' "$W/out" && cmp -s "$W/site/own-line.sh" "$W/ev/setup.sh" &&
  grep -qF "==> ok run_setup_line: $W/site/own-line.sh, in place of file://$W/site/missing.sh, ran to the end" "$W/out" &&
  ok "a setup file runs in place of the fetched line, and is the evidence's setup.sh" || fail "setup file: $(cat "$W/out")"

echo "check_addresses"
fresh
tool alpha 'echo "alpha serve started: http://127.0.0.1:4321"'
tool curl 'printf 200'
WALK_PAGES="alpha" run check_addresses &&
  grep -q '^==> ok check_addresses: alpha http://127.0.0.1:4321: each serve printed its address' "$W/out" &&
  ok "a serve that prints its address, answered there, is one ok line" || fail "address ok: $(cat "$W/out")"

fresh
tool alpha 'echo "alpha: xdg-open: not found" >&2; exit 1'
WALK_PAGES="alpha" WALK_PAGE_WAIT=1 run check_addresses
rc=$?
[ "$rc" = 1 ] && grep -q '^==> FAILED check_addresses: alpha serve printed no http://127.0.0.1 address in 1s: alpha: xdg-open: not found' "$W/out" &&
  ok "a serve that printed no address fails naming the tool" || fail "no address (rc=$rc): $(cat "$W/out")"

fresh
tool alpha 'echo "alpha serve is running: http://127.0.0.1:5555"'
tool beta 'echo "beta: another daemon holds serve.lock; waiting to take over" >&2; sleep 30'
tool curl 'printf 200'
WALK_PAGES="alpha beta" WALK_PAGE_WAIT=1 run check_addresses
rc=$?
[ "$rc" = 1 ] && grep -qF '$ alpha serve' "$W/out" && grep -qF '$ beta serve' "$W/out" &&
  grep -q '^==> FAILED check_addresses: beta serve printed no http://127.0.0.1 address in 1s: beta: another daemon holds serve.lock' "$W/out" &&
  ! grep -q 'FAILED check_addresses:.*alpha' "$W/out" &&
  ok "every tool's serve is run, one already running passes on its address, one that prints none fails naming it" || fail "serve each (rc=$rc): $(cat "$W/out")"

echo "check_clean_path"
fresh
env -u XDG_CONFIG_HOME HOME="$W/home" WALK_EVIDENCE="$W/ev" PATH="$W/home/.local/bin:/usr/bin:/bin" \
  sh "$W/person.sh" check_clean_path >"$W/out" 2>&1
rc=$?
if command -v /usr/bin/node /bin/node >/dev/null 2>&1; then
  echo "  SKIP the clean-path pass case (this machine has node in /usr/bin or /bin)"
else
  [ "$rc" = 0 ] && grep -q '^==> ok check_clean_path: the person.s shell finds no node' "$W/out" &&
    ok "a person's PATH with none of the walk's tools passes" || fail "clean path (rc=$rc): $(cat "$W/out")"
fi
fresh
tool node 'exit 0'
env -u XDG_CONFIG_HOME HOME="$W/home" WALK_EVIDENCE="$W/ev" PATH="$W/home/.local/bin:/usr/bin:/bin" \
  sh "$W/person.sh" check_clean_path >"$W/out" 2>&1
rc=$?
[ "$rc" = 1 ] && grep -qF "==> FAILED check_clean_path: the person's shell finds the walk's own tools before the line: $W/home/.local/bin/node" "$W/out" &&
  ok "node on the person's PATH before the line fails naming it" || fail "node found (rc=$rc): $(cat "$W/out")"

echo "check_service_skipped"
fresh
tool kempt 'printf "package cast\n  ! service tools.cast.serve (systemd backend requires systemctl)\n0 changes, 3 ok, 0 skipped, 1 blocked\n"'
run check_service_skipped &&
  grep -q '^==> ok check_service_skipped: kempt plan names each service it can.t set up, with why: ! service tools.cast.serve (systemd backend requires systemctl)' "$W/out" &&
  ok "a blocked service with its reason passes" || fail "service reason: $(cat "$W/out")"

fresh
tool kempt 'printf "package tackle/setup/cast\n  - service (skipped: os != darwin)\n0 changes, 3 ok, 1 skipped, 0 blocked\n"'
run check_service_skipped &&
  grep -q '^==> ok check_service_skipped: kempt plan names each service it can.t set up, with why: - service (skipped: os != darwin)' "$W/out" &&
  ok "a service skipped for another system, with its reason, passes" || fail "service skipped: $(cat "$W/out")"

fresh
tool kempt 'printf "0 changes, 40 ok, 0 skipped, 0 blocked\n"'
run check_service_skipped &&
  grep -q '^==> ok check_service_skipped: no tool declares a service step for this machine' "$W/out" &&
  ok "no service declared passes, saying so" || fail "no service: $(cat "$W/out")"

fresh
tool kempt 'printf "package x\n  ! service tools.x.serve (failed: exit 1)\n0 changes, 3 ok, 0 skipped, 1 blocked\n"'
run check_service_skipped
rc=$?
[ "$rc" = 1 ] && grep -q "^==> FAILED check_service_skipped: kempt plan names a service it neither sets up nor skips with kempt's reason .*: ! service tools.x.serve (failed: exit 1)" "$W/out" &&
  ok "a service that failed, not skipped, fails" || fail "failed service (rc=$rc): $(cat "$W/out")"

fresh
tool kempt 'printf "package x\n  ! service tools.x.serve\n0 changes, 3 ok, 0 skipped, 1 blocked\n"'
run check_service_skipped
rc=$?
[ "$rc" = 1 ] && grep -q "^==> FAILED check_service_skipped: kempt plan names a service it neither sets up nor skips with kempt's reason .*: ! service tools.x.serve$" "$W/out" &&
  ok "a service named with no reason fails" || fail "no reason (rc=$rc): $(cat "$W/out")"

echo "video_time and the summary"
fresh
cat >"$W/ev/terminal.cast" <<'EOF'
{"version":3,"term":{"cols":120,"rows":32}}
[1.0,"o","a"]
[10.0,"o","b"]
[2.0,"o","c"]
EOF
run video_time "$W/ev/terminal.cast" 12.5
[ "$(cat "$W/out")" = 6 ] && ok "a pause longer than the idle limit is shortened in the video's time" ||
  fail "video_time: $(cat "$W/out")"

printf 'ok\trun_setup_line\t11\tthe line ran\nFAIL\tcheck_kempt\t12\tkempt doctor exited 1: x\n' >"$W/ev/steps.tsv"
WALK_PERSON=new-to-kempt WALK_SYSTEM=ubuntu run walk_summary ""
grep -qF '### Walk: new-to-kempt on ubuntu' "$W/out" &&
  grep -qF '| **failed** | `check_kempt` | 0:12 | kempt doctor exited 1: x |' "$W/out" &&
  grep -qF '**Failed at `check_kempt`**, 0:12 into the walk: 0:06 into `terminal.mp4`.' "$W/out" &&
  ok "the summary lists each step and where in the video the walk failed" || fail "summary: $(cat "$W/out")"

echo "collect"
# fake recorders: agg and ffmpeg write their output file, logging each call.
fakes() {
  tool agg 'echo "agg $*" >>"$HOME/rec.log"; for a; do last="$a"; done; : >"$last"'
  tool ffmpeg 'echo "ffmpeg $*" >>"$HOME/rec.log"; for a; do last="$a"; done; : >"$last"'
}
fresh
fakes
printf 'ok\tprepare_token\t0\tthe token\n' >"$W/ev/steps.tsv"
mkdir -p "$W/ev/pages"
printf '{"version":3}\n[0.1,"o","token sbt_SECRET"]\n' >"$W/ev/terminal.cast"
printf 'token sbt_SECRET\n' >"$W/ev/terminal.txt"
printf 'shows sbt_SECRET\n' >"$W/ev/pages/kempt.txt"
: >"$W/ev/pages/kempt.webm"; : >"$W/ev/pages/kempt.png"
printf 'clean\n' >"$W/ev/pages/diazo.txt"; : >"$W/ev/pages/diazo.webm"
printf 'clean\n' >"$W/ev/fine.txt"
SUBAUD_TOKEN=sbt_SECRET WALK_AGG=agg WALK_FFMPEG=ffmpeg run collect
rc=$?
[ "$rc" = 1 ] && [ ! -e "$W/ev/terminal.cast" ] && [ ! -e "$W/ev/terminal.mp4" ] &&
  [ ! -e "$W/ev/pages/kempt.webm" ] && [ ! -e "$W/ev/pages/kempt.mp4" ] && [ ! -e "$W/ev/pages/kempt.png" ] &&
  [ -e "$W/ev/pages/diazo.mp4" ] && [ -e "$W/ev/fine.txt" ] &&
  ! grep -q 'terminal\|kempt' "$W/home/rec.log" &&
  grep -qF 'no video was made of it' "$W/ev/summary.md" &&
  ok "a recording holding the token is deleted before any video is made of it, and collect fails" ||
  fail "leak guard (rc=$rc): $(cat "$W/out"; cat "$W/home/rec.log"; ls -R "$W/ev")"

echo
echo "$pass passed, $failn failed"
[ "$failn" = 0 ]
