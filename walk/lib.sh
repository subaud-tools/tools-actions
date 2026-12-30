# shellcheck shell=sh
# walk/lib.sh: the steps every walk is built from. A walk plays one person
# setting up the subaud tools on a fresh machine, from the setup line the site
# gives to the moment the agent's session opens, and keeps a video of it.
#
# A person's script (new-to-kempt.sh) sources this file, defines person(), the
# steps that person takes in order, and calls walk_main "$@":
#
#   sh walk/<person>.sh            prepare the token, then run person() inside
#                                  a terminal recording (asciinema)
#   sh walk/<person>.sh collect    turn the recordings into videos and write
#                                  the summary (needs agg and ffmpeg)
#
# Each step prints one line saying what it checked; a failed step prints what
# failed and stops the walk with the step's name. Everything the walk keeps
# goes in $WALK_EVIDENCE: steps.tsv (status, step, seconds since the recording
# started, line), the terminal recording and video, each page's screenshot and
# video, and the logs. See README.md beside this file.
#
# Settings, from the environment:
#   WALK_EVIDENCE   the evidence folder (required)
#   SUBAUD_TOKEN    the test account's machine token (prepare_token)
#   WALK_PERSON     the person's name, for the summary (default: the script's)
#   WALK_SYSTEM     the system's name, for the summary (default: uname -s)
#   WALK_SETUP_URL  the setup line's script (default: https://subaud.tools/setup.sh)
#   WALK_ASCIINEMA, WALK_AGG, WALK_FFMPEG   the recorders (default: on PATH)
#   WALK_NODE       the node the walk's own commands run (default: on PATH);
#                   in the WSL stand-in's container, the runner's, kept off
#                   the person's PATH
#   WALK_PLAYWRIGHT playwright-core's index.mjs, for pages.mjs
#   WALK_CHROME     Chrome's executable (default: playwright's chrome channel)
#   WALK_FROM       the updating person's releases, tool=version pairs
#                   (default: each core tool's release before latest)
#   WALK_API        the access service (default: https://api.subaud.tools)
#   WALK_BUILD      a folder holding a pull request's build, one
#                   <tool>_<os>_<arch>.tar.gz per tool and system, as the
#                   release step packages them (put_build)
#   WALK_BUILD_TOOLS the tools the caller built, space-separated (default:
#                   each the build holds a tarball of)
#   WALK_BUILD_COMMIT the caller's head commit, which each build's version
#                   must carry
#   WALK_SETUP_FILE a setup.sh to run in place of the one fetched from
#                   WALK_SETUP_URL (a pull request's own setup line)
#   WALK_STARTER_REF a branch of the starter for kempt to follow before the
#                   line, or to add as a layer for own-setup
#   WALK_STARTER_COMMIT the pull request head required for that layer
#   WALK_PLATFORM   <os>_<arch> of this machine's tarballs (default: from
#                   uname, as go-release names them: darwin_arm64, linux_amd64)

WALK_LIB_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
WALK_SELF="$WALK_LIB_DIR/$(basename -- "$0")"
WALK_PERSON="${WALK_PERSON:-$(basename -- "$0" .sh)}"
WALK_SYSTEM="${WALK_SYSTEM:-$(uname -s)}"
WALK_SETUP_URL="${WALK_SETUP_URL:-https://subaud.tools/setup.sh}"
WALK_ASCIINEMA="${WALK_ASCIINEMA:-asciinema}"
WALK_AGG="${WALK_AGG:-agg}"
WALK_FFMPEG="${WALK_FFMPEG:-ffmpeg}"
WALK_NODE="${WALK_NODE:-node}"
# The core tools, each checked to start and be signed in, and the ones of them
# that serve a page (creel has none: it is a masked popup).
WALK_TOOLS="${WALK_TOOLS:-kempt cast diazo galley muster creel billet}"
WALK_PAGES="${WALK_PAGES:-kempt cast diazo galley muster billet}"
# Older cast and creel builds open a picker or popup for login. Tackle tests
# the shared login routes with fake handlers; keep those calls out of the walk.
WALK_NO_LOGIN="${WALK_NO_LOGIN:-cast creel}"
# How long one tool command gets before the walk calls it hung.
WALK_CMD_WAIT="${WALK_CMD_WAIT:-60}"
# What setup.sh's last step opens.
WALK_SESSION="subaud-start/start"
WALK_PROMPT="Get me started with subaud."
WALK_AGENT="${WALK_AGENT:-claude}"
WALK_AGENT_WAIT="${WALK_AGENT_WAIT:-30}"
# The terminal's size, and agg's idle time limit (the video skips longer
# pauses, so a time in the walk maps to an earlier time in the video).
WALK_SIZE="120x32"
WALK_IDLE=5
# How long a page server gets to write its entry.
WALK_PAGE_WAIT="${WALK_PAGE_WAIT:-30}"
# How long put_build gives a replaced tool's page server to run the build
# (a service's takeover gets a third of it, at least a second).
WALK_SERVE_WAIT="${WALK_SERVE_WAIT:-30}"
# The starter and kempt's installer, for the people already on kempt; kempt's
# checkout of its base; and the own-setup person's repo and their own edit.
WALK_STARTER="${WALK_STARTER:-https://github.com/subaud-tools/starter.git}"
WALK_KEMPT_INSTALL="${WALK_KEMPT_INSTALL:-https://kempt.subaud.tools/install.sh}"
WALK_KEMPT_REPO="${WALK_KEMPT_REPO:-$HOME/.config/kempt/repo}"
walk_tmp="${TMPDIR:-/tmp}"
WALK_OWN_REPO="${WALK_OWN_REPO:-${walk_tmp%/}/walk-own-kempt}"
WALK_OWN_EDIT="- my own rule, added by hand"
WALK_CLAUDE_INSTALL="${WALK_CLAUDE_INSTALL:-https://claude.ai/install.sh}"
WALK_FIXTURES="${WALK_FIXTURES:-$WALK_LIB_DIR/fixtures}"
# The updating person: the core tools kempt downloads (the starter's suite),
# the access service that lists each one's releases and names its latest, and
# the walk's from input (tool=version pairs; any tool left out takes its
# release before latest).
WALK_CORE="${WALK_CORE:-kempt muster galley cast scratch creel diazo billet}"
WALK_API="${WALK_API:-https://api.subaud.tools}"
WALK_FROM="${WALK_FROM:-}"
# A pull request's build, setup line and starter branch (each empty: what is
# live), and where put_build puts each binary: where kempt installs them.
WALK_BUILD="${WALK_BUILD:-}"
WALK_SETUP_FILE="${WALK_SETUP_FILE:-}"
WALK_BUILD_TOOLS="${WALK_BUILD_TOOLS:-}"
WALK_BUILD_COMMIT="${WALK_BUILD_COMMIT:-}"
WALK_STARTER_REF="${WALK_STARTER_REF:-}"
WALK_STARTER_COMMIT="${WALK_STARTER_COMMIT:-}"
WALK_BIN="${WALK_BIN:-$HOME/.local/bin}"
# While kempt's build runs the line, kempt's installer (which the line runs
# again for someone keeping their own setup) installs here instead.
WALK_KEMPT_ASIDE="${WALK_KEMPT_ASIDE:-${walk_tmp%/}/walk-kempt-installer}"
export WALK_PERSON WALK_SYSTEM WALK_SETUP_URL WALK_ASCIINEMA WALK_AGG WALK_FFMPEG WALK_NODE WALK_TOOLS WALK_PAGES WALK_NO_LOGIN WALK_CMD_WAIT

# ---- reporting -----------------------------------------------------------------

walk_elapsed() {
  t0="$(cat "$WALK_EVIDENCE/.t0" 2>/dev/null)" || t0=""
  [ -n "$t0" ] || t0="$(date +%s)"
  echo $(($(date +%s) - t0))
}

# walk_record <ok|FAIL> <step> <line>: one line on the terminal, one in steps.tsv.
walk_record() {
  line="$(printf '%s' "$3" | tr '\t\n' '  ')"
  printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$(walk_elapsed)" "$line" >>"$WALK_EVIDENCE/steps.tsv"
  if [ "$1" = ok ]; then
    printf '\n==> ok %s: %s\n\n' "$2" "$line"
  else
    printf '\n==> FAILED %s: %s\n\n' "$2" "$line"
  fi
}

step_ok() { walk_record ok "$1" "$2"; }

# step_fail <step> <line>: records the failure and stops the walk.
step_fail() {
  walk_record FAIL "$1" "$2"
  exit 1
}

# walk_run <out-file> <command...>: runs command with no terminal input, its
# output in out-file, stopping it after $WALK_CMD_WAIT seconds so a command
# that waits on a person (a picker, a prompt) fails instead of hanging the
# walk. Returns the command's status, 124 when it was stopped.
walk_run() {
  out_file="$1"
  shift
  "$@" >"$out_file" 2>&1 </dev/null &
  pid=$!
  (
    n=0
    while [ "$n" -lt "$WALK_CMD_WAIT" ] && kill -0 "$pid" 2>/dev/null; do
      sleep 1
      n=$((n + 1))
    done
    if kill -0 "$pid" 2>/dev/null; then
      : >"$out_file.hung"
      kill "$pid" 2>/dev/null
    fi
  ) >/dev/null 2>&1 </dev/null &
  dog=$!
  rc=0
  wait "$pid" || rc=$?
  wait "$dog" 2>/dev/null || true
  if [ -e "$out_file.hung" ]; then
    rm -f "$out_file.hung"
    return 124
  fi
  return "$rc"
}

# said <rc> <file>: how a command ended, for a failure's one line.
said() {
  if [ "$1" = 124 ]; then
    printf 'still running after %ss, stopped' "$WALK_CMD_WAIT"
  else
    printf 'exited %s: %s' "$1" "$(last_line "$2")"
  fi
}

# last_line <file>: its last non-empty line, for a failure's one line.
last_line() { grep -v '^[[:space:]]*$' "$1" 2>/dev/null | tail -n 1; }

# ---- the person's environment --------------------------------------------------

# walk_login_env: what a terminal opened after the setup line has on PATH:
# ~/.local/bin, and Homebrew on a Mac.
walk_login_env() {
  for b in /opt/homebrew/bin/brew /usr/local/bin/brew; do
    if [ -x "$b" ]; then
      eval "$("$b" shellenv)"
      break
    fi
  done
  case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) PATH="$HOME/.local/bin:$PATH" ;; esac
  export PATH
}

# walk_new_terminal <command>: runs command in the login shell a new terminal
# opens, with nothing of this walk's environment.
walk_new_terminal() {
  case "$(uname -s)" in
    Darwin) login_shell=/bin/zsh ;;
    *) login_shell="$(getent passwd "$(id -un)" 2>/dev/null | cut -d: -f7)" ;;
  esac
  [ -n "$login_shell" ] || login_shell=/bin/sh
  env -i HOME="$HOME" USER="$(id -un)" LOGNAME="$(id -un)" TERM="${TERM:-xterm-256color}" \
    PATH=/usr/bin:/bin:/usr/sbin:/sbin "$login_shell" -lc "$1"
}

# walk_state_dir: where the family keeps state (pageserve's root).
walk_state_dir() {
  case "${XDG_STATE_HOME:-}" in
    /*) printf '%s\n' "$XDG_STATE_HOME" ;;
    *) printf '%s\n' "$HOME/.local/state" ;;
  esac
}

# ---- the steps -----------------------------------------------------------------

# linux_profile <profile directory>: keep the profile itself out of the artifacts.
linux_profile() {
  if [ "$WALK_SYSTEM:$WALK_PERSON" = ubuntu:new-to-kempt ]; then
    [ -f "$1/.bash_profile" ] && [ -r "$1/.bash_profile" ] ||
      step_fail stock_machine "expected a readable runner ~/.bash_profile for new-to-kempt"
    step_ok stock_machine "kept the runner's existing ~/.bash_profile for the clean Bash login"
    return
  fi
  if [ -r "$1/.bash_login" ]; then
    step_fail stock_machine "an existing ~/.bash_login would hide the ordinary ~/.profile case"
  fi
  if [ -f "$1/.bash_profile" ]; then
    backup="$(mktemp "$1/.bash_profile.walk.XXXXXX")" ||
      step_fail stock_machine "could not reserve a backup for ~/.bash_profile"
    mv "$1/.bash_profile" "$backup" ||
      step_fail stock_machine "could not set aside the runner image's ~/.bash_profile"
    printf '%s\n' "Set aside as ${backup##*/} in the runner's home" >"$WALK_EVIDENCE/runner-bash_profile.txt"
  fi
  step_ok stock_machine "no ~/.bash_profile or ~/.bash_login hides ~/.profile"
}

# stock_machine: makes GitHub's runner look like a person's machine where the
# image differs in a way that changes what the person would see.
# - Ubuntu: the image puts a ~/.bash_profile in every home (from /etc/skel,
#   for nvm). Keep it for new-to-kempt; the others use stock Ubuntu's ~/.profile.
# - macOS: cast opens the session's window by AppleScript to Google Chrome,
#   and macOS asks the person to allow that once (they click OK). No one can
#   click on a runner, so the walk allows it in TCC beforehand, as GitHub's
#   image does for Safari: for the runner's agent (the responsible process
#   of everything a job runs), osascript and bash. Chrome's first launch
#   shows its first-run dialog, which holds every AppleEvent until the person
#   clicks Start; the walk writes the "First Run" file that click leaves.
#   And GitHub's image installs Chrome with Homebrew, so its first launch
#   asks "Google Chrome is an app downloaded from the Internet. Are you sure
#   you want to open it?", which also holds every AppleEvent; the walk
#   removes the quarantine mark that the person's Open click removes.
stock_machine() {
  case "$(uname -s)" in
    Linux)
      linux_profile "$HOME"
      ;;
    Darwin)
      now="$(date +%s)"
      allowed=0
      for db in "$HOME/Library/Application Support/com.apple.TCC/TCC.db" "/Library/Application Support/com.apple.TCC/TCC.db"; do
        for client in /opt/hca/hosted-compute-agent /usr/bin/osascript /bin/bash; do
          # shellcheck disable=SC2024  # the log is the walk's, written as the walk
          if sudo -n sqlite3 "$db" "INSERT OR REPLACE INTO access VALUES('kTCCServiceAppleEvents','$client',1,2,3,1,NULL,NULL,0,'com.google.Chrome',NULL,NULL,$now,NULL,NULL,'UNUSED',$now);" \
            >>"$WALK_EVIDENCE/tcc.log" 2>&1; then
            allowed=$((allowed + 1))
          fi
        done
      done
      sudo -n killall tccd >/dev/null 2>&1 || true
      killall tccd >/dev/null 2>&1 || true
      chrome_dir="$HOME/Library/Application Support/Google/Chrome"
      if ! { mkdir -p "$chrome_dir" && : >"$chrome_dir/First Run"; }; then
        step_fail stock_machine "could not write Chrome's First Run file"
      fi
      if [ -d "/Applications/Google Chrome.app" ]; then
        # shellcheck disable=SC2024  # the log is the walk's, written as the walk
        sudo -n xattr -dr com.apple.quarantine "/Applications/Google Chrome.app" >>"$WALK_EVIDENCE/tcc.log" 2>&1 ||
          step_fail stock_machine "could not clear Google Chrome's quarantine mark (tcc.log)"
      fi
      if [ "$allowed" -gt 0 ]; then
        step_ok stock_machine "allowed the runner to control Google Chrome by AppleScript, and passed Gatekeeper's question and Chrome's first-run dialog, as a person clicks OK, Open and Start"
      else
        step_ok stock_machine "passed Gatekeeper's question and Chrome's first-run dialog, but could not allow the runner to control Chrome (tcc.log): cast's window may not open"
      fi
      ;;
    *) step_ok stock_machine "nothing of the runner image's to set aside" ;;
  esac
}

# prepare_token: the test account's token where setup.sh's connect step looks
# before it asks for a key, so the line runs with no key. $SUBAUD_TOKEN is then
# unset: every tool reads it before the file, and the walk checks the file.
prepare_token() {
  [ -n "${SUBAUD_TOKEN:-}" ] || step_fail prepare_token "SUBAUD_TOKEN is empty: there is no test account to sign in as"
  case "${SUBAUD_HOME:-}" in
    /*) cfg="$SUBAUD_HOME/config" ;;
    *) case "${XDG_CONFIG_HOME:-}" in /*) cfg="$XDG_CONFIG_HOME/subaud" ;; *) cfg="$HOME/.config/subaud" ;; esac ;;
  esac
  (umask 077 && mkdir -p "$cfg" && chmod 700 "$cfg" && printf '%s\n' "$SUBAUD_TOKEN" >"$cfg/token" && chmod 600 "$cfg/token") ||
    step_fail prepare_token "could not write $cfg/token"
  unset SUBAUD_TOKEN
  step_ok prepare_token "the test account's token is in $cfg/token (mode 600), where the setup line looks first"
}

# run_setup_line: the line the site gives, with no key, as a person pastes it:
# the script is fetched to the evidence folder, then that copy is run. With
# WALK_SETUP_FILE (a pull request's own setup.sh) that file is the copy, in
# place of the fetched one. Before it, follow_starter_ref or (for own-setup)
# prepare_starter_layer with WALK_STARTER_REF, and kempt's build (put_build
# before-line), watched while the line runs (kempt_watch); after it, the
# rest of the build (put_build after-line).
run_setup_line() {
  kempt_first=0
  build_has kempt && kempt_first=1
  if [ -n "$WALK_STARTER_REF" ] && [ "$WALK_PERSON" != own-setup ]; then
    # kempt's build, when there is one, is the kempt that first follows the
    # starter's branch too; that kempt init puts its release back, so the
    # build goes in again below.
    [ "$kempt_first" = 0 ] || put_build before-line
    follow_starter_ref
  fi
  [ "$kempt_first" = 0 ] || put_build before-line
  if [ -n "$WALK_SETUP_FILE" ]; then
    printf '$ sh -s -- < %s   (in place of curl -fsSL %s)\n' "$WALK_SETUP_FILE" "$WALK_SETUP_URL"
    cp "$WALK_SETUP_FILE" "$WALK_EVIDENCE/setup.sh" ||
      step_fail run_setup_line "could not read the setup line's file $WALK_SETUP_FILE"
  else
    printf '$ curl -fsSL %s | sh -s --\n' "$WALK_SETUP_URL"
    # Fetched once and run from the saved copy, as sh reads it from the pipe:
    # a failed fetch then stops the step (a pipe into sh would hide it), and
    # the copy in the evidence is the script that ran.
    curl -fsSL "$WALK_SETUP_URL" -o "$WALK_EVIDENCE/setup.sh" ||
      step_fail run_setup_line "could not fetch $WALK_SETUP_URL"
  fi
  set -- sh -s --
  layer_remote=""
  if [ -n "$WALK_STARTER_REF" ] && [ "$WALK_PERSON" = own-setup ]; then
    prepare_starter_layer
    # Only setup and its children see the rewrite, never the walk's own git. It
    # is their system config: of two insteadOf rules as long, git takes the one
    # it reads first, and kempt (0.182.5 on) keeps one of its own, that sends
    # the starter's address to itself, in the clone.
    printf '[url "file://%s"]\n\tinsteadOf = %s\n' "$layer_remote" "$WALK_STARTER" >"$layer_remote.gitconfig" ||
      step_fail prepare_starter_layer "could not write the starter's rewrite"
    set -- env GIT_CONFIG_SYSTEM="$layer_remote.gitconfig" "$@"
  fi
  # Its output goes straight to the terminal, as a person's does. For the
  # failure's one line it is read back from the recording, which asciinema
  # writes as it goes: the events written after this point.
  cast="$WALK_EVIDENCE/terminal.cast"
  from=0
  [ ! -f "$cast" ] || from="$(wc -c <"$cast" | tr -d ' ')"
  rc=0
  if [ "$kempt_first" = 1 ]; then
    # kempt's build runs the line. setup.sh runs kempt's installer again for
    # someone keeping their own setup, before kempt layer add: it installs
    # the release aside, so the build is the kempt that adds the layer, as
    # the installer will install it once the build is released. The line
    # runs in the background so kempt_watch can see which kempt each of its
    # kempt commands runs.
    KEMPT_INSTALL_DIR="$WALK_KEMPT_ASIDE" "$@" <"$WALK_EVIDENCE/setup.sh" &
    line_pid=$!
    kempt_watch_start "$line_pid"
    wait "$line_pid" || rc=$?
    kempt_watch_stop
  else
    "$@" <"$WALK_EVIDENCE/setup.sh" || rc=$?
  fi
  if [ -n "$layer_remote" ]; then
    rm -rf "$layer_remote" "$layer_remote.gitconfig"
    trap - EXIT
  fi
  # What the line printed is kept in setup-out.txt, for the failure's one
  # line and for a person's own checks (which branch of setup.sh it took).
  out="$WALK_EVIDENCE/setup-out.txt"
  sleep 1
  cast_output_since "$cast" "$from" >"$out" 2>/dev/null || : >"$out"
  if [ "$rc" != 0 ]; then
    # The FAILED line, and the step's time in the video, come straight after
    # the line's own words; the walk's checks follow under their own heading.
    walk_record FAIL run_setup_line "$(setup_failed_line "$rc" "$out")"
    printf "==> the walk's own checks after the failure:\n\n"
    walk_after_setup_failed
    exit 1
  fi
  walk_login_env
  if [ -n "$WALK_SETUP_FILE" ]; then
    step_ok run_setup_line "$WALK_SETUP_FILE, in place of $WALK_SETUP_URL, ran to the end (sh -s --)"
  else
    step_ok run_setup_line "curl -fsSL $WALK_SETUP_URL | sh -s -- ran to the end"
  fi
  [ "$kempt_first" = 0 ] || kempt_line_verdict
  put_build after-line
}

# ---- a pull request's build ----------------------------------------------------

# walk_platform: <os>_<arch> as go-release names a tarball for this machine.
walk_platform() {
  if [ -n "${WALK_PLATFORM:-}" ]; then
    printf '%s\n' "$WALK_PLATFORM"
    return 0
  fi
  case "$(uname -m)" in
    x86_64 | amd64) a=amd64 ;;
    arm64 | aarch64) a=arm64 ;;
    *) a="$(uname -m)" ;;
  esac
  printf '%s_%s\n' "$(uname -s | tr '[:upper:]' '[:lower:]')" "$a"
}

# build_tools: the tools of the build: the caller's list (WALK_BUILD_TOOLS),
# else each tool the build holds a tarball of, one a line.
build_tools() {
  if [ -n "$WALK_BUILD_TOOLS" ]; then
    # shellcheck disable=SC2086  # one word per tool
    printf '%s\n' $WALK_BUILD_TOOLS
    return 0
  fi
  for f in "$WALK_BUILD"/*_*_*.tar.gz; do
    [ -f "$f" ] || continue
    b="${f##*/}"
    b="${b%.tar.gz}"
    printf '%s\n' "${b%_*_*}"
  done | sort -u
}

# build_has <tool>: the build holds the tool.
build_has() {
  [ -n "$WALK_BUILD" ] || return 1
  build_tools | grep -qxF -- "$1"
}

# bin_version <path>: the first line its `version` prints, or none when it
# isn't there. Prints why, and returns 1, when it doesn't run.
bin_version() {
  if [ ! -e "$1" ]; then
    printf 'none\n'
    return 0
  fi
  vo="$WALK_EVIDENCE/.build-version"
  rc=0
  walk_run "$vo" "$1" version || rc=$?
  if [ "$rc" != 0 ]; then
    printf 'version %s' "$(said "$rc" "$vo")"
    rm -f "$vo"
    return 1
  fi
  head -n 1 "$vo"
  rm -f "$vo"
}

# carries_commit <version line> <commit>: one of the line's hex words, seven
# characters or more, begins the commit (a stamp's short commit).
carries_commit() {
  for w in $(printf '%s' "$1" | tr -c '0-9a-f' ' '); do
    [ "${#w}" -ge 7 ] || continue
    case "$2" in "$w"*) return 0 ;; esac
  done
  return 1
}

# walk_procs: pid, ppid and arguments of every process, from ps, else /proc
# (the WSL stand-in's container has no ps).
walk_procs() {
  if command -v ps >/dev/null 2>&1; then
    ps -A -o pid=,ppid=,args= 2>/dev/null
    return 0
  fi
  for d in /proc/[0-9]*; do
    pp="$(sed -n 's/^PPid:[[:space:]]*//p' "$d/status" 2>/dev/null)" || continue
    a="$(tr '\0' ' ' <"$d/cmdline" 2>/dev/null)" || continue
    [ -z "$pp" ] || [ -z "$a" ] || printf '%s %s %s\n' "${d#/proc/}" "$pp" "$a"
  done
}

# procs_named <procs-file> <names> [root]: the lines (pid ppid args) whose
# command's base name is one of names, among root's descendants when root is
# given.
procs_named() {
  awk -v names=" $2 " -v root="${3:-}" '
    { pid[NR] = $1; ppid[NR] = $2; line[NR] = $0
      cmd = $3; sub(/.*\//, "", cmd); cmd_of[NR] = cmd }
    END {
      if (root != "") {
        inside[root] = 1
        changed = 1
        while (changed) {
          changed = 0
          for (j = 1; j <= NR; j++)
            if ((ppid[j] in inside) && !(pid[j] in inside)) { inside[pid[j]] = 1; changed = 1 }
        }
      }
      for (j = 1; j <= NR; j++)
        if ((root == "" || (pid[j] in inside)) && index(names, " " cmd_of[j] " ")) print line[j]
    }' "$1"
}

# file_inode <path>: the inode of the file (through a link).
file_inode() { stat -L -c %i "$1" 2>/dev/null || stat -L -f %i "$1" 2>/dev/null; }

# exe_inodes <pid>: the inodes of the files the process runs, one a line: on
# Linux /proc/<pid>/exe's, which still reads after the file was replaced; on
# a Mac each of lsof's txt entries (the binary, and dyld's). Nothing when the
# process is gone.
exe_inodes() {
  if [ -e "/proc/$1/exe" ]; then
    stat -L -c %i "/proc/$1/exe" 2>/dev/null
    return 0
  fi
  lsof -a -p "$1" -d txt -Fi 2>/dev/null | sed -n 's/^i//p'
}

# runs_inode <pid> <inode>: the process runs the file with that inode.
runs_inode() { exe_inodes "$1" | grep -qxF -- "$2"; }

# kempt_watch_start <line-pid>: while the line runs, every kempt process
# under it is recorded with the inode of the binary it runs (.kempt-seen:
# pid, build or release, arguments), each time it is seen: kempt update's self-update
# re-execs in the same process. kempt_watch_stop ends it. kempt's own apply
# replaces the build on disk with its release (its download step's "replace
# a local build"), which a kempt started after that runs.
kempt_watch_start() {
  kempt_build_inode="$(file_inode "$WALK_BIN/kempt")"
  : >"$WALK_EVIDENCE/.kempt-seen"
  : >"$WALK_EVIDENCE/.kempt-watch"
  (
    while [ -f "$WALK_EVIDENCE/.kempt-watch" ]; do
      walk_procs >"$WALK_EVIDENCE/.kempt-procs" 2>/dev/null
      procs_named "$WALK_EVIDENCE/.kempt-procs" kempt "$1" | while read -r pid _ args; do
        inos="$(exe_inodes "$pid")" || inos=""
        [ -n "$inos" ] || continue
        if printf '%s\n' "$inos" | grep -qxF -- "$kempt_build_inode"; then w=build; else w=release; fi
        printf '%s\t%s\t%s\n' "$pid" "$w" "$args"
      done >>"$WALK_EVIDENCE/.kempt-seen"
      sleep 0.2
    done
  ) >/dev/null 2>&1 </dev/null &
  kempt_watcher=$!
}
kempt_watch_stop() {
  rm -f "$WALK_EVIDENCE/.kempt-watch"
  wait "$kempt_watcher" 2>/dev/null || true
  rm -f "$WALK_EVIDENCE/.kempt-procs"
}

# kempt_setup_command <args>: the kempt command line (its binary and
# arguments) is one the setup line runs to set the machine up: kempt init,
# update, layer, adopt or apply (its first word after the binary that isn't a
# flag). Anything else (kempt version, kempt doctor, a session's status
# calls) is a read-only probe.
kempt_setup_command() {
  sub="$(printf '%s\n' "$1" | awk '{ for (i = 2; i <= NF; i++) if (substr($i, 1, 1) != "-") { print $i; exit } }')"
  case "$sub" in init | update | layer | adopt | apply) return 0 ;; esac
  return 1
}

# kempt_line_verdict: which kempt each kempt command seen under the line ran,
# from kempt_watch, into build.tsv: the line's setup commands (kempt_setup_command)
# as kempt, line-ran, its arguments, build or release; every other kempt
# seen (a probe: kempt version, a session's status calls) as kempt, probe,
# its arguments, build or release, for the evidence only, since a probe
# started after the line's apply put kempt's release back runs the release
# by design. The step fails when the line ran kempt's release for any setup
# command (a kempt started after the line's apply put the release back, or
# kempt update's self-update re-exec), or when no setup command was seen.
kempt_line_verdict() {
  seen="$WALK_EVIDENCE/.kempt-seen"
  ran_build=""
  ran_release=""
  : >"$WALK_EVIDENCE/.kempt-ran"
  if [ -s "$seen" ]; then
    sort -u "$seen" | while IFS="$(printf '\t')" read -r _ w args; do
      if kempt_setup_command "$args"; then
        printf 'kempt\tline-ran\t%s\t%s\n' "$args" "$w"
      else
        printf 'kempt\tprobe\t%s\t%s\n' "$args" "$w"
      fi
    done | sort -u >"$WALK_EVIDENCE/.kempt-ran"
  fi
  cat "$WALK_EVIDENCE/.kempt-ran" >>"$WALK_EVIDENCE/build.tsv"
  while IFS="$(printf '\t')" read -r _ kind args w; do
    [ "$kind" = line-ran ] || continue
    case "$w" in
      build) ran_build="$ran_build${ran_build:+; }$args" ;;
      *) ran_release="$ran_release${ran_release:+; }$args" ;;
    esac
  done <"$WALK_EVIDENCE/.kempt-ran"
  rm -f "$seen" "$WALK_EVIDENCE/.kempt-ran"
  [ -n "$ran_build$ran_release" ] ||
    step_fail put_build "no kempt setup command of the line (init, update, layer, adopt, apply) was seen running, so whether the line ran kempt's build is unknown"
  [ -z "$ran_release" ] ||
    step_fail put_build "the line ran kempt's release, not its build, for: $ran_release (kempt put the release back during the line)"
  kempt_line_ran="$ran_build"
}

# released_version <tool> <version line>: the X.Y.Z of the line is one of the
# tool's releases the access service lists. Prints why not, and returns 1.
released_version() {
  v="$(printf '%s\n' "$2" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1)"
  walk_api_open || {
    printf 'no token at %s to ask the access service for the releases of %s' "$(walk_token_file)" "$1"
    return 1
  }
  listed="$(tool_versions "$1")" || {
    walk_api_close
    printf '%s' "$listed"
    return 1
  }
  walk_api_close
  if [ -z "$v" ] || ! printf '%s\n' "$listed" | grep -qxF -- "$v"; then
    printf "%s's build reports \"%s\", and %s isn't a release of %s (latest listed: %s): stamp the build with the latest release's version and your head commit, since kempt's setup step looks for the release by the version the binary reports" \
      "$1" "$2" "${v:-no version}" "$1" "$(printf '%s\n' "$listed" | tail -n 1)"
    return 1
  fi
}

# stop_page <tool> <binary>: stops the tool's page server with binary's serve
# --stop, and waits until its process is gone. The step fails when it stays.
stop_page() {
  so="$WALK_EVIDENCE/.build-serve"
  page_pid="$(serve_pid "$1")"
  rc=0
  walk_run "$so" "$2" serve --stop || rc=$?
  [ "$rc" = 0 ] || step_fail put_build "$1 serve --stop, to stop the page server the line started, $(said "$rc" "$so")"
  rm -f "$so"
  n=0
  while [ -n "$page_pid" ] && kill -0 "$page_pid" 2>/dev/null; do
    n=$((n + 1))
    [ "$n" -le "$WALK_SERVE_WAIT" ] || step_fail put_build "$1's page server (pid $page_pid) still runs ${WALK_SERVE_WAIT}s after serve --stop said it stopped"
    sleep 1
  done
}

# put_build <before-line|after-line>: puts the pull request's build in place
# at $WALK_BIN/<tool>, from WALK_BUILD's <tool>_<os>_<arch>.tar.gz for this
# machine: before the line only kempt's (the line runs kempt), after it every
# tool's, kempt's again included (the line's kempt replaces itself with its
# release). The tools are the caller's (WALK_BUILD_TOOLS); a tool with no
# tarball fails the step. Each tool's `version` must carry the caller's
# commit (WALK_BUILD_COMMIT) and a version the access service lists as a
# release; before and after go in build.tsv (tool, when, before, after).
# A replaced tool's page server: one a launchd or systemd service the line
# installed runs is restarted by restarting that service, not with serve
# --stop (cast's login service waits on a serve cast window started and takes
# over when it goes, so serve --stop's own check finds a server still there);
# one with no service is stopped with serve --stop before the build goes in.
# Then each such page's
# process (its live serve.json pid) must run the build (pages_on_build).
# After the line, every process the line left running a replaced binary is
# restarted with the build (restart_replaced), or the step fails naming it.
# On a Mac, go build signs a binary ad hoc, and one that isn't quarantined
# (download-artifact and tar mark nothing) runs with no question from
# Gatekeeper; a quarantine mark, which a local build never has, is cleared.
# One that doesn't run fails the step, with what codesign says.
put_build() {
  [ -n "$WALK_BUILD" ] || return 0
  when="$1"
  [ -d "$WALK_BUILD" ] || step_fail put_build "the build folder $WALK_BUILD isn't there"
  all="$(build_tools)"
  [ -n "$all" ] || step_fail put_build "the build ($WALK_BUILD) holds no <tool>_<os>_<arch>.tar.gz"
  if [ "$when" = before-line ]; then
    tools=kempt
  else
    tools="$(printf '%s' "$all" | tr '\n' ' ')"
  fi
  plat="$(walk_platform)"
  missing=""
  for t in $tools; do
    [ -f "$WALK_BUILD/${t}_$plat.tar.gz" ] || missing="$missing${missing:+, }${t}_$plat.tar.gz"
  done
  if [ -n "$missing" ]; then
    has=""
    for f in "$WALK_BUILD"/*.tar.gz; do
      if [ -f "$f" ]; then has="$has${has:+, }${f##*/}"; fi
    done
    step_fail put_build "the build has no tarball for this machine ($plat) of: $missing (it has: ${has:-nothing})"
  fi
  mkdir -p "$WALK_BIN" || step_fail put_build "could not make $WALK_BIN"
  # What the line left running from the binaries about to be replaced: the
  # processes named for a tool that run its file in $WALK_BIN.
  old="$WALK_EVIDENCE/.build-old"
  : >"$old"
  walk_procs >"$WALK_EVIDENCE/.build-procs" 2>/dev/null
  for t in $tools; do
    ino="$(file_inode "$WALK_BIN/$t")" || ino=""
    [ -n "$ino" ] || continue
    procs_named "$WALK_EVIDENCE/.build-procs" "$t" | while read -r pid rest; do
      if runs_inode "$pid" "$ino"; then printf '%s %s\n' "$pid" "$rest"; fi
    done >>"$old"
  done
  rm -f "$WALK_EVIDENCE/.build-procs"
  state="$(walk_state_dir)"
  said_line=""
  stopped=""
  served=""
  service_served=""
  by_service=""
  svc_restarted=""
  for t in $tools; do
    tarball="$WALK_BUILD/${t}_$plat.tar.gz"
    before="$(bin_version "$WALK_BIN/$t")" || before="one that doesn't run ($before)"
    x="$(mktemp -d "${walk_tmp%/}/walk-build.XXXXXX")" || step_fail put_build "could not make a folder to unpack $tarball"
    tar -xzf "$tarball" -C "$x" 2>"$x.err" || {
      why="$(last_line "$x.err")"
      rm -rf "$x" "$x.err"
      step_fail put_build "could not unpack ${tarball##*/}: $why"
    }
    rm -f "$x.err"
    if [ ! -f "$x/$t" ] || [ ! -s "$x/$t" ]; then
      rm -rf "$x"
      step_fail put_build "${tarball##*/} holds no $t binary at its top, as go-release packages it"
    fi
    # Before the build goes in: kempt's page starts a new kempt by itself, and a
    # stop that lands in those seconds may not hold.
    if [ -f "$state/$t/live/serve.json" ] && [ -z "$(tool_services "$t")" ]; then
      stop_page "$t" "$x/$t"
      served="$served $t"
      stopped="$stopped${stopped:+, }$t"
    fi
    if ! { cp "$x/$t" "$WALK_BIN/.$t.walk-build" && chmod 755 "$WALK_BIN/.$t.walk-build" &&
      mv -f "$WALK_BIN/.$t.walk-build" "$WALK_BIN/$t"; }; then
      rm -rf "$x"
      step_fail put_build "could not put $t's build at $WALK_BIN/$t"
    fi
    rm -rf "$x"
    # A binary built on the machine has no quarantine mark; one marked (a
    # download the browser made) is killed by Gatekeeper when it runs.
    cleared=""
    if command -v xattr >/dev/null 2>&1 && xattr -p com.apple.quarantine "$WALK_BIN/$t" >/dev/null 2>&1; then
      xattr -d com.apple.quarantine "$WALK_BIN/$t" || step_fail put_build "could not clear the quarantine mark on $t's build"
      cleared=" (its quarantine mark cleared, as a local build has none)"
    fi
    after="$(bin_version "$WALK_BIN/$t")" || {
      sig=""
      if command -v codesign >/dev/null 2>&1; then
        sig="; codesign -v says: $(codesign -v "$WALK_BIN/$t" 2>&1 | tail -n 1)"
      fi
      step_fail put_build "$t's build at $WALK_BIN/$t doesn't run: $after$sig"
    }
    if [ -n "$WALK_BUILD_COMMIT" ] && ! carries_commit "$after" "$WALK_BUILD_COMMIT"; then
      step_fail put_build "$t's build reports \"$after\", which doesn't carry the pull request's commit $(printf '%s' "$WALK_BUILD_COMMIT" | cut -c1-12): its tarball isn't this pull request's build"
    fi
    why="$(released_version "$t" "$after")" || step_fail put_build "$why"
    printf '%s\t%s\t%s\t%s\n' "$t" "$when" "$before" "$after" >>"$WALK_EVIDENCE/build.tsv"
    svcs="$(tool_services "$t")"
    if [ -n "$svcs" ] && [ -f "$state/$t/live/serve.json" ]; then
      served="$served $t"
      # The service restarted runs the build; a serve it doesn't run (one
      # cast window started, which cast's login service waits on) is
      # stopped, and the service takes the page over, so serve --stop's
      # own check (the entry gone) can't be met: the page's process is.
      while read -r kind name; do
        why="$(restart_service "$t" "$kind" "$name")" || step_fail put_build "$why"
        svc_restarted="$svc_restarted $name"
        by_service="$by_service${by_service:+, }$kind's $name"
      done <<EOF
$svcs
EOF
      if ! serving_build "$t" "$((WALK_SERVE_WAIT / 3 + 1))" >/dev/null; then
        spid="$(serve_pid "$t")"
        if [ -n "$spid" ] && kill -0 "$spid" 2>/dev/null; then
          walk_run "$WALK_EVIDENCE/.build-serve-$t" "$WALK_BIN/$t" serve --stop || true
          stopped="$stopped${stopped:+, }$t (pid $spid, outside its service)"
        fi
      fi
      service_served="$service_served $t"
    fi
    said_line="$said_line${said_line:+; }$t: $before -> $after$cleared"
  done
  [ -z "$by_service" ] || said_line="$said_line; restarted the service that runs the page server, so the build serves it: $by_service"
  [ -z "$stopped" ] || said_line="$said_line; stopped the page server the line started for $stopped, so the build serves it"
  if [ "$when" = before-line ]; then
    rm -f "$old"
    why="$(pages_on_build "$served" "$service_served")" || step_fail put_build "$why"
    step_ok put_build "kempt's build is in place before the line: $said_line"
    return 0
  fi
  restarted="$(restart_replaced "$tools" "$old")" || step_fail put_build "$restarted"
  rm -f "$old"
  [ -z "$restarted" ] || said_line="$said_line; $restarted"
  why="$(pages_on_build "$served" "$service_served")" || step_fail put_build "$why"
  rm -f "$WALK_EVIDENCE"/.build-serve-*
  [ -z "$served" ] || said_line="$said_line; the page server of$served runs the build"
  [ -z "${kempt_line_ran:-}" ] || said_line="$said_line; the line ran kempt's build for: $kempt_line_ran"
  step_ok put_build "the build replaced what the line installed: $said_line"
}

# tool_services <tool>: each launchd or systemd user service the line
# installed whose program is the tool in ~/.local/bin, one a line: "launchd
# <label>" or "systemd <unit>" (only an active unit).
tool_services() {
  if [ -d "$HOME/Library/LaunchAgents" ] && command -v launchctl >/dev/null 2>&1; then
    for plist in "$HOME/Library/LaunchAgents"/*.plist; do
      [ -f "$plist" ] || continue
      grep -qE "\.local/bin/$1([^A-Za-z0-9_.-]|\$)" "$plist" || continue
      printf 'launchd %s\n' "$(basename "$plist" .plist)"
    done
  fi
  if [ -d "$HOME/.config/systemd/user" ] && command -v systemctl >/dev/null 2>&1; then
    for unit in "$HOME/.config/systemd/user"/*.service; do
      [ -f "$unit" ] || continue
      grep -qE "\.local/bin/$1([^A-Za-z0-9_.-]|\$)" "$unit" || continue
      systemctl --user is-active --quiet "${unit##*/}" 2>/dev/null || continue
      printf 'systemd %s\n' "${unit##*/}"
    done
  fi
}

# restart_service <tool> <launchd|systemd> <name>: restarts the service, so it
# runs the binary now in place; prints why not, and returns 1.
restart_service() {
  if [ "$2" = launchd ]; then
    launchctl kickstart -k "gui/$(id -u)/$3" >/dev/null 2>&1 && return 0
  else
    systemctl --user restart "$3" >/dev/null 2>&1 && return 0
  fi
  printf 'could not restart the %s service %s, which runs the release of %s' "$2" "$3" "$1"
  return 1
}

# serve_pid <tool>: the pid in the tool's live serve.json; nothing when there
# is none.
serve_pid() {
  sed -n 's/.*"pid"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' "$(walk_state_dir)/$1/live/serve.json" 2>/dev/null | head -n 1
}

# exe_path <pid>: the path of the binary the process runs.
exe_path() {
  if [ -e "/proc/$1/exe" ]; then
    readlink "/proc/$1/exe" 2>/dev/null
    return 0
  fi
  lsof -a -p "$1" -d txt -Fn 2>/dev/null | sed -n 's/^n//p' | head -n 1
}

# serving_build <tool> <seconds> [needed]: waits up to seconds for the
# process in the tool's live serve.json to run the build at $WALK_BIN/<tool>
# (its inode). With needed, a page nobody serves waits too; without it, no
# page server is as good (nothing serves the release). Prints what serves it
# when it isn't the build, and returns 1.
serving_build() {
  want="$(file_inode "$WALK_BIN/$1")"
  n=0
  while :; do
    pid="$(serve_pid "$1")"
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
      runs_inode "$pid" "$want" && return 0
      seen="pid $pid runs $(exe_path "$pid" || true)"
    elif [ -z "${3:-}" ]; then
      return 0
    else
      seen="no page server is running"
    fi
    n=$((n + 1))
    if [ "$n" -gt "$2" ]; then
      printf '%s' "$seen"
      return 1
    fi
    sleep 1
  done
}

# pages_on_build <tools> <service-run tools>: the page of each tool put_build
# found served runs the build within WALK_SERVE_WAIT (a service-run one must
# be served again), or this prints which doesn't, and returns 1.
pages_on_build() {
  for t in $1; do
    needed=""
    case " $2 " in *" $t "*) needed=1 ;; esac
    seen="$(serving_build "$t" "$WALK_SERVE_WAIT" ${needed:+"$needed"})" || {
      printf "%s's page server doesn't run the build at %s after %ss: %s" "$t" "$WALK_BIN/$t" "$WALK_SERVE_WAIT" "$seen"
      if [ -s "$WALK_EVIDENCE/.build-serve-$t" ]; then
        printf ' (its serve --stop said: %s)' "$(last_line "$WALK_EVIDENCE/.build-serve-$t")"
      fi
      return 1
    }
  done
}

# restart_replaced <tools> <old-procs>: every process the line left running a
# binary put_build replaced (old-procs: pid ppid args, before it) runs the
# build after this, or this prints which still run the release and returns
# 1. A launchd or systemd user service whose program is one of the tools is
# restarted; the person's session (subaud-start/start, where the agent and
# its channels run the tools) is opened again as setup.sh's open_session
# opens it, when cast is replaced or a process of the release outlives the
# rest. Prints what it restarted.
restart_replaced() {
  done_what=""
  for t in $1; do
    svcs="$(tool_services "$t")"
    [ -n "$svcs" ] || continue
    while read -r kind name; do
      case " ${svc_restarted:-} " in *" $name "*) continue ;; esac
      restart_service "$t" "$kind" "$name" || return 1
      done_what="$done_what${done_what:+, }$kind's $name"
    done <<EOF
$svcs
EOF
  done
  left="$(release_left "$2" 3)"
  reopen=0
  case " $1 " in *" cast "*) reopen=1 ;; esac
  [ -z "$left" ] || reopen=1
  if [ "$reopen" = 1 ]; then
    why="$(reopen_session)" || {
      printf '%s' "$why"
      return 1
    }
    [ -z "$why" ] || done_what="$done_what${done_what:+, }$why"
    left="$(release_left "$2" 15)"
  fi
  if [ -n "$left" ]; then
    printf 'still running the release after put_build: %s' "$left"
    return 1
  fi
  [ -z "$done_what" ] || printf 'restarted with the build: %s' "$done_what"
}

# not_build: of the processes on stdin (pid args), those that don't run the
# build put_build put in place. A page of kempt's starts the build in its own
# process, so its pid stays.
not_build() {
  while read -r pid cmd rest; do
    want="$(file_inode "$WALK_BIN/${cmd##*/}")" || want=""
    if [ -n "$want" ] && runs_inode "$pid" "$want"; then continue; fi
    printf '%s %s%s\n' "$pid" "$cmd" "${rest:+ $rest}"
  done
}

# release_left <old-procs> <seconds>: waits up to seconds for every process
# of old-procs to end or to run the build, then prints those still running the
# release (pid and arguments, separated by "; ").
release_left() {
  n=0
  old_procs="$1"
  wait_s="$2"
  while :; do
    walk_procs >"$WALK_EVIDENCE/.build-now" 2>/dev/null
    still="$(awk 'NR == FNR { alive[$1] = 1; next } ($1 in alive) { $2 = ""; sub(/  /, " "); print }' \
      "$WALK_EVIDENCE/.build-now" "$old_procs" | not_build | tr '\n' ';' | sed 's/;$//; s/;/; /g')"
    rm -f "$WALK_EVIDENCE/.build-now"
    [ -n "$still" ] || return 0
    n=$((n + 1))
    if [ "$n" -gt "$wait_s" ]; then
      printf '%s' "$still"
      return 0
    fi
    sleep 1
  done
}

# reopen_session: the person's session opened again with the build, as
# setup.sh's open_session opens it: the session's tmux server (cast's socket
# for it) is stopped, then cast new with the same arguments, and cast window
# (which must work on a Mac). Prints what it did; prints why not, and
# returns 1, when it can't.
reopen_session() {
  command -v cast >/dev/null 2>&1 || return 0
  list="$WALK_EVIDENCE/.cast-list"
  rc=0
  walk_run "$list" cast list --json || rc=$?
  if [ "$rc" != 0 ]; then
    printf 'cast list --json, to find the session to open again, %s' "$(said "$rc" "$list")"
    return 1
  fi
  socket="$("$WALK_NODE" -e '
const [file, name] = process.argv.slice(1);
const s = (JSON.parse(require("fs").readFileSync(file, "utf8")).sessions || []).find((x) => x.name === name);
console.log(s ? s.socket || "" : "");
' "$list" "$WALK_SESSION")" || socket=""
  rm -f "$list"
  [ -n "$socket" ] || return 0
  case "$socket" in */*) sock_flag=-S ;; *) sock_flag=-L ;; esac
  printf '$ tmux %s %s kill-server\n' "$sock_flag" "$socket" >&2
  tmux "$sock_flag" "$socket" kill-server >/dev/null 2>&1 || true
  agent_path="$(command -v "$WALK_AGENT")" || {
    printf '%s is not on PATH to open the session again' "$WALK_AGENT"
    return 1
  }
  printf '$ cast new %s --agent %s --no-sidebar --json --command %s "%s"\n' "$WALK_SESSION" "$WALK_AGENT" "$agent_path" "$WALK_PROMPT" >&2
  new="$WALK_EVIDENCE/.cast-new"
  rc=0
  cast new "$WALK_SESSION" --agent "$WALK_AGENT" --no-sidebar --json --command "$agent_path" "$WALK_PROMPT" >"$new" 2>&1 </dev/null || rc=$?
  if [ "$rc" != 0 ] && [ "$rc" != 3 ]; then
    printf 'cast new, opening the session again with the build, exited %s: %s' "$rc" "$(last_line "$new")"
    rm -f "$new"
    return 1
  fi
  pane="$("$WALK_NODE" -e '
try { const o = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); console.log((o.socket || "") + " " + (o.pane || "")); } catch { console.log(""); }
' "$new")" || pane=""
  rm -f "$new"
  # shellcheck disable=SC2086  # socket and pane, two words
  set -- $pane
  if [ "$#" != 2 ]; then
    printf 'cast new opened the session again but did not name it'
    return 1
  fi
  if ! cast window --socket "$1" --pane "$2" >/dev/null 2>&1 </dev/null && [ "$(uname -s)" = Darwin ]; then
    printf "cast window couldn't open the session opened again with the build"
    return 1
  fi
  printf 'the session %s (cast new, as setup.sh opens it)' "$WALK_SESSION"
}

# build_line_left <tool>: the version the line left before put_build
# replaced it (build.tsv's after-line row), or nothing for a tool the build
# doesn't hold.
build_line_left() {
  [ -f "$WALK_EVIDENCE/build.tsv" ] || return 0
  awk -F'\t' -v t="$1" '$1 == t && $2 == "after-line" { print $3 }' "$WALK_EVIDENCE/build.tsv"
}

# git_installed: git is on PATH before the walk runs kempt init or git
# itself. Stock WSL Ubuntu ships git, but the WSL stand-in's container
# doesn't, so it is installed as setup.sh installs it on Linux (apt-get, with
# sudo -n when not root), with a line saying so; one that can't be fails
# follow_starter_ref.
git_installed() {
  command -v git >/dev/null 2>&1 && return 0
  command -v apt-get >/dev/null 2>&1 || step_fail follow_starter_ref "git isn't installed, and there is no apt-get to install it with"
  sudo=""
  [ "$(id -u)" = 0 ] || sudo="sudo -n "
  printf "git isn't installed (stock WSL Ubuntu ships it): installing it as setup.sh does\n"
  printf '$ %sapt-get update && %sapt-get install -y git\n' "$sudo" "$sudo"
  $sudo apt-get update -qq || step_fail follow_starter_ref "apt-get update, to install git, failed (above)"
  $sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq git || step_fail follow_starter_ref "could not install git with apt-get (above)"
  command -v git >/dev/null 2>&1 || step_fail follow_starter_ref "apt-get installed git, but it isn't on PATH"
}

# Let the line add the starter for the first time, under the personal base.
# A normal clone of this temporary remote checks out the proposal as main.
prepare_starter_layer() {
  [ -n "$WALK_STARTER_COMMIT" ] || step_fail prepare_starter_layer "no pull request head for $WALK_STARTER_REF"
  layer_remote="$(mktemp -d "${walk_tmp%/}/walk-starter.XXXXXXXX")" ||
    step_fail prepare_starter_layer "could not make a temporary starter repo"
  trap 'rm -rf "$layer_remote" "$layer_remote.gitconfig"' EXIT
  git init -q --bare -b main "$layer_remote" || step_fail prepare_starter_layer "could not initialize the starter repo"
  git -C "$layer_remote" fetch --quiet "$WALK_STARTER" "refs/heads/$WALK_STARTER_REF:refs/heads/main" ||
    step_fail prepare_starter_layer "could not fetch the starter's branch $WALK_STARTER_REF as main"
  fetched="$(git -C "$layer_remote" rev-parse --verify HEAD)" || fetched=""
  commits="expected $WALK_STARTER_COMMIT, fetched ${fetched:-nothing}"
  [ "$fetched" = "$WALK_STARTER_COMMIT" ] || step_fail prepare_starter_layer "$commits"
  step_ok prepare_starter_layer "starter branch $WALK_STARTER_REF: $commits"
}

# follow_starter_ref: kempt follows the starter's branch $WALK_STARTER_REF
# when the line runs, as follow_starter puts it at its previous release: its
# checkout (still on main) is reset to the branch's head, and the line's
# kempt update (git pull --rebase) puts main under the branch's commits,
# which is what merging the branch makes. setup.sh's kempt init clones the
# starter's main, so someone whose kempt follows nothing yet gets kempt (the
# build's, when there is one; else kempt's installer) and kempt init with
# the starter first, and the line takes kempt update. An unexpected base fails here;
# own-setup uses prepare_starter_layer instead.
follow_starter_ref() {
  ref="$WALK_STARTER_REF"
  git_installed
  base="$(kempt_state_field repo_url)"
  if [ -z "$base" ]; then
    walk_login_env
    [ -x "$WALK_BIN/kempt" ] || install_kempt follow_starter_ref
    printf '$ kempt init -yes -profile suite %s\n' "$WALK_STARTER"
    kempt init -yes -profile suite "$WALK_STARTER" || step_fail follow_starter_ref "kempt init of the starter failed (above)"
    base="$(kempt_state_field repo_url)"
  fi
  is_starter "$base" ||
    step_fail follow_starter_ref "kempt follows ${base:-nothing}, not the starter: the starter's branch $ref can only be followed by a kempt whose base is the starter"
  printf '$ git -C %s fetch origin %s && git reset --hard origin/%s\n' "$WALK_KEMPT_REPO" "$ref" "$ref"
  git -C "$WALK_KEMPT_REPO" fetch --quiet origin "+refs/heads/$ref:refs/remotes/origin/$ref" ||
    step_fail follow_starter_ref "could not fetch the starter's branch $ref"
  git -C "$WALK_KEMPT_REPO" reset --quiet --hard "origin/$ref" ||
    step_fail follow_starter_ref "could not reset the starter's checkout to its branch $ref"
  head="$(git -C "$WALK_KEMPT_REPO" rev-parse --short=12 HEAD)"
  step_ok follow_starter_ref "kempt follows the starter at its branch $ref ($head): its checkout was reset to the branch, for the line's kempt update to put main under it"
}

# cast_output_since <cast> <byte-offset>: the terminal output an asciinema
# recording holds after the offset, as plain lines: escape sequences removed,
# and a line redrawn after a carriage return keeps only its last drawing.
# Prints nothing when the recording isn't there.
cast_output_since() {
  [ -f "$1" ] || return 0
  "$WALK_NODE" -e '
const fs = require("fs");
const [file, from] = process.argv.slice(1);
const buf = fs.readFileSync(file);
let text = buf.subarray(Math.min(Number(from) || 0, buf.length)).toString("utf8");
if (Number(from) > 0 && buf[Number(from) - 1] !== 0x0a) text = text.slice(text.indexOf("\n") + 1);
let out = "";
for (const l of text.split("\n")) {
  let e;
  try { e = JSON.parse(l); } catch { continue; }
  if (Array.isArray(e) && e[1] === "o" && typeof e[2] === "string") out += e[2];
}
out = out
  .replace(/\x1b\][^\x07\x1b]*(\x07|\x1b\\)/g, "")
  .replace(/\x1b\[[0-9;?<>=]*[ -\/]*[@-~]/g, "")
  .replace(/\x1b[()][0-9A-Za-z]/g, "")
  .replace(/\x1b[@-_]/g, "")
  .replace(/\r+\n/g, "\n")
  .split("\n").map((l) => l.slice(l.lastIndexOf("\r") + 1)).join("\n");
process.stdout.write(out);
' "$1" "$2"
}

# setup_failed_line <rc> <out-file>: the failed setup line's one line, from
# its output (cast_output_since). setup.sh's own errors begin "subaud setup: "
# (its fail()); any other last line means it stopped without one (set -e
# ending it on an unchecked command).
setup_failed_line() {
  last="$(grep -v '^[[:space:]]*$' "$2" 2>/dev/null | tail -n 1)"
  case "$last" in
    "subaud setup: "*) printf 'the setup line failed with exit %s: %s' "$1" "$last" ;;
    "") printf 'the setup line stopped with exit %s and no message; it printed nothing' "$1" ;;
    *) printf 'the setup line stopped with exit %s and no message; its last line was: %s' "$1" "$last" ;;
  esac
}

# walk_after_setup_failed: what the machine looked like when the line
# stopped, for finding why: setup.sh runs under set -e, so a command it
# doesn't check can end it with no message. Kept in after-setup.txt.
walk_after_setup_failed() {
  walk_login_env
  {
    for t in kempt cast; do
      printf '$ command -v %s\n' "$t"
      command -v "$t" || true
    done
    if command -v cast >/dev/null 2>&1; then
      printf '$ cast serve --stop\n'
      rc=0
      walk_run "$WALK_EVIDENCE/.diag" cast serve --stop || rc=$?
      cat "$WALK_EVIDENCE/.diag"
      printf '(exit %s)\n$ cast serve --no-open\n' "$rc"
      rc=0
      walk_run "$WALK_EVIDENCE/.diag" cast serve --no-open || rc=$?
      cat "$WALK_EVIDENCE/.diag"
      printf '(exit %s)\n' "$rc"
      rm -f "$WALK_EVIDENCE/.diag"
    fi
    printf '$ ls ~/.local/state/cast/live\n'
    ls -la "$(walk_state_dir)/cast/live" 2>&1 || true
    if command -v launchctl >/dev/null 2>&1; then
      printf '$ launchctl list | grep tools.\n'
      launchctl list 2>&1 | grep 'tools\.' || true
    fi
    if command -v screencapture >/dev/null 2>&1; then
      # What is on the Mac's screen: a dialog holding Chrome shows here.
      printf '$ screencapture screen.png\n'
      screencapture -x "$WALK_EVIDENCE/screen.png" 2>&1 || true
      printf '$ windows of Google Chrome (System Events)\n'
      walk_run "$WALK_EVIDENCE/.diag" osascript -e 'tell application "System Events" to get {name, title of every window} of every process whose name contains "Chrome" or name contains "Keychain" or name contains "Security"' || true
      cat "$WALK_EVIDENCE/.diag"
      printf '$ security show-keychain-info login.keychain\n'
      security show-keychain-info login.keychain 2>&1 || true
      rm -f "$WALK_EVIDENCE/.diag"
    fi
  } >"$WALK_EVIDENCE/after-setup.txt" 2>&1
  cat "$WALK_EVIDENCE/after-setup.txt"
}

# check_kempt: kempt doctor reports nothing wrong.
check_kempt() {
  out="$WALK_EVIDENCE/kempt-doctor.txt"
  printf '$ kempt doctor\n'
  rc=0
  walk_run "$out" kempt doctor || rc=$?
  cat "$out"
  [ "$rc" = 0 ] || step_fail check_kempt "kempt doctor $(said "$rc" "$out")"
  step_ok check_kempt "kempt doctor reports nothing wrong"
}

# check_tools: each core tool starts (version), says this machine is signed in
# (login exits 0 only with a token; not for $WALK_NO_LOGIN), and a new
# terminal finds it on PATH.
check_tools() {
  out="$WALK_EVIDENCE/tools.txt"
  tmp="$WALK_EVIDENCE/.tool-out"
  : >"$out"
  seen=""
  for t in $WALK_TOOLS; do
    command -v "$t" >/dev/null 2>&1 || step_fail check_tools "$t isn't on PATH after the setup line"
    printf '$ %s version\n' "$t"
    rc=0
    walk_run "$tmp" "$t" version || rc=$?
    tee -a "$out" <"$tmp"
    [ "$rc" = 0 ] || step_fail check_tools "$t version $(said "$rc" "$tmp")"
    v="$(head -n 1 "$tmp")"
    case " $WALK_NO_LOGIN " in
      *" $t "*) v="$v (no login command)" ;;
      *)
        printf '$ %s login\n' "$t"
        rc=0
        walk_run "$tmp" "$t" login || rc=$?
        tee -a "$out" <"$tmp"
        [ "$rc" = 0 ] || step_fail check_tools "$t login, asked whether this machine is signed in, $(said "$rc" "$tmp")"
        ;;
    esac
    walk_new_terminal "command -v $t" >>"$out" 2>&1 ||
      step_fail check_tools "a new terminal ($login_shell -l) doesn't find $t: the setup line's PATH lines didn't reach its login shell"
    seen="$seen${seen:+, }$v"
  done
  rm -f "$tmp"
  step_ok check_tools "$seen: each starts, says it is signed in, and a new terminal finds it"
}

# In a recorded Linux walk, compare the printed command as text, not shell input.
session_socket() {
  "$WALK_NODE" - "$1" "$WALK_SESSION" "${linux_handoff:-}" <<'JS'
const fs = require("fs");
const [file, name, output] = process.argv.slice(2);
const s = (JSON.parse(fs.readFileSync(file, "utf8")).sessions || []).find((x) => x.name === name);
if (!s) process.exit(1);
if (output) {
  const quote = x => `'${x.replaceAll("'", "'\\''")}'`;
  const command = `tmux -L ${quote(s.socket || "")} attach -t ${quote(s.name)}`;
  if (!s.socket || !fs.existsSync(output) || !fs.readFileSync(output, "utf8").split("\n")
      .some(line => line.trim() === command || line.trimEnd().endsWith("with: " + command))) process.exit(2);
}
console.log(s.socket || "");
JS
}

# check_session: cast lists the session setup.sh opened, and what was typed in
# it opens the agent on the first prompt.
check_session() {
  list="$WALK_EVIDENCE/cast-list.json"
  printf '$ cast list --json\n'
  rc=0
  walk_run "$list" cast list --json || rc=$?
  cat "$list"
  [ "$rc" = 0 ] || step_fail check_session "cast list --json $(said "$rc" "$list")"
  socket="$(session_socket "$list")" || {
    [ "$?" != 2 ] || step_fail check_session "setup-out.txt lacks the tmux -L instruction for $WALK_SESSION and its socket in cast-list.json"
    session_diag
    step_fail check_session "cast lists no session $WALK_SESSION (session-diag.txt)"
  }
  pane="$WALK_EVIDENCE/session-pane.txt"
  # cast names a socket by its tmux label (cast-<workspace>), or by its path.
  case "$socket" in */*) sock_flag=-S ;; *) sock_flag=-L ;; esac
  printf '$ tmux %s %s capture-pane -p -t %s\n' "$sock_flag" "$socket" "$WALK_SESSION"
  tmux "$sock_flag" "$socket" capture-pane -p -J -S - -t "=$WALK_SESSION:" >"$pane" 2>&1 || true
  cat "$pane"
  # The agent must be running under one of the session's panes. It gets
  # $WALK_AGENT_WAIT seconds to start.
  procs="$WALK_EVIDENCE/processes.txt"
  n=0
  agent=""
  while :; do
    panes="$(tmux "$sock_flag" "$socket" list-panes -s -t "=$WALK_SESSION" -F '#{pane_pid}' 2>/dev/null)" || panes=""
    ps -A -o pid=,ppid=,args= >"$procs" 2>&1 || true
    agent="$(agent_under "$procs" "$WALK_AGENT" "$panes")" || agent=""
    [ -z "$agent" ] || break
    n=$((n + 1))
    [ "$n" -le "$WALK_AGENT_WAIT" ] ||
      step_fail check_session "cast lists $WALK_SESSION, but no $WALK_AGENT runs under its panes (${panes:-no panes}) after ${WALK_AGENT_WAIT}s"
    sleep 1
  done
  agent_pid="$(printf '%s' "$agent" | awk '{print $1}')"
  # The words are read from the agent's own arguments (as cast starts it): the
  # agent's full-screen first screen clears the pane, taking the typed line
  # with it. The pane is read only when the arguments can't be.
  args="$(process_args "$agent_pid")" || args=""
  if [ -n "$args" ]; then
    printf '%s\n' "$args" | grep -qF "$WALK_PROMPT" ||
      step_fail check_session "cast lists $WALK_SESSION and $WALK_AGENT runs under it (pid $agent_pid), but its arguments don't carry \"$WALK_PROMPT\""
    how="the arguments of its $WALK_AGENT process (pid $agent_pid) carry \"$WALK_PROMPT\""
  else
    grep -qF "$WALK_PROMPT" "$pane" ||
      step_fail check_session "cast lists $WALK_SESSION and $WALK_AGENT runs under it (pid $agent_pid), but its arguments can't be read and its pane shows no \"$WALK_PROMPT\" typed"
    how="its pane shows \"$WALK_PROMPT\" typed (the process's arguments couldn't be read) and $WALK_AGENT runs under it (pid $agent_pid)"
  fi
  printf '%s\n' "$agent" >"$WALK_EVIDENCE/agent-process.txt"
  if [ -n "${linux_handoff:-}" ]; then how="$how; setup printed the matching tmux -L instruction"; fi
  step_ok check_session "cast lists $WALK_SESSION, and $how"
}

# process_args <pid>: the process's argument list, from ps (macOS and Linux),
# else /proc where there is no ps; nothing, and status 1, when neither reads.
process_args() {
  out="$(ps -o args= -p "$1" 2>/dev/null)" || out=""
  if [ -z "$out" ] && [ -r "/proc/$1/cmdline" ]; then
    out="$(tr '\0' ' ' <"/proc/$1/cmdline" 2>/dev/null)" || out=""
  fi
  [ -n "$out" ] || return 1
  printf '%s\n' "$out"
}

# session_diag: why cast lists no session, kept in session-diag.txt: tmux's
# sockets and their sessions, the processes (from /proc when there is no
# ps), and cast's logs.
session_diag() {
  {
    sockdir="${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)"
    printf '$ ls -la %s\n' "$sockdir"
    ls -la "$sockdir" 2>&1 || true
    for s in "$sockdir"/*; do
      [ -S "$s" ] || continue
      printf '$ tmux -S %s list-sessions\n' "$s"
      tmux -S "$s" list-sessions 2>&1 || true
    done
    printf '$ processes\n'
    if command -v ps >/dev/null 2>&1; then
      ps -A -o pid=,ppid=,args= 2>&1 || true
    else
      for d in /proc/[0-9]*; do
        [ -r "$d/cmdline" ] || continue
        printf '%s %s\n' "${d#/proc/}" "$(tr '\0' ' ' <"$d/cmdline" 2>/dev/null)"
      done
    fi
    cdir="$(walk_state_dir)/cast"
    printf "\$ find %s -ls\\n" "$cdir"
    find "$cdir" -ls 2>&1 | head -n 80 || true
    for f in "$cdir"/*.log "$cdir"/*/*.log; do
      [ -f "$f" ] || continue
      printf '$ tail -n 60 %s\n' "$f"
      tail -n 60 "$f" 2>&1 || true
    done
  } >"$WALK_EVIDENCE/session-diag.txt" 2>&1
  cat "$WALK_EVIDENCE/session-diag.txt"
}

# agent_under <ps-file> <agent> <pane-pids>: the first process line (pid
# ppid args) whose command is the agent, among the descendants of the panes'
# shells; nothing, and status 1, when none is.
agent_under() {
  file="$1"
  name="$2"
  roots="$(printf '%s' "$3" | tr '\n' ' ')"
  [ -n "$roots" ] || return 1
  awk -v name="$name" -v roots="$roots" '
    { pid[NR] = $1; ppid[NR] = $2; line[NR] = $0
      cmd = $3; sub(/.*\//, "", cmd); cmd_of[NR] = cmd }
    END {
      n = split(roots, r, " ")
      for (i = 1; i <= n; i++) inside[r[i]] = 1
      changed = 1
      while (changed) {
        changed = 0
        for (j = 1; j <= NR; j++)
          if ((ppid[j] in inside) && !(pid[j] in inside)) { inside[pid[j]] = 1; changed = 1 }
      }
      for (j = 1; j <= NR; j++)
        if ((pid[j] in inside) && cmd_of[j] == name) { print line[j]; exit 0 }
      exit 1
    }' "$file"
}

# open_pages: each tool that has a page serves it. Starts each page server as
# a person's `<tool> serve --no-open` does (galley's and muster's stay in the
# foreground, so all run in the background here), waits for its entry, then
# pages.mjs opens each in headless Chrome, recording video and a screenshot.
# open_pages outside: only opens the pages of servers already running, from
# a browser outside the person's machine (the WSL stand-in's pages mode, on
# the runner, where no tool is installed).
open_pages() {
  dir="$WALK_EVIDENCE/pages"
  mkdir -p "$dir"
  state="$(walk_state_dir)"
  from_outside=0
  [ "${1:-}" != outside ] || from_outside=1
  for t in $WALK_PAGES; do
    [ "$from_outside" = 0 ] || break
    command -v "$t" >/dev/null 2>&1 || step_fail open_pages "$t isn't on PATH"
    if [ ! -f "$state/$t/live/serve.json" ]; then
      printf '$ %s serve --no-open\n' "$t"
      nohup "$t" serve --no-open >"$dir/$t-serve.log" 2>&1 </dev/null &
    fi
  done
  for t in $WALK_PAGES; do
    n=0
    while [ ! -f "$state/$t/live/serve.json" ]; do
      n=$((n + 1))
      [ "$n" -le "$WALK_PAGE_WAIT" ] ||
        step_fail open_pages "$t serve wrote no page entry in ${WALK_PAGE_WAIT}s: $(last_line "$dir/$t-serve.log")"
      sleep 1
    done
  done
  rc=0
  # shellcheck disable=SC2086  # one word per tool
  "$WALK_NODE" "$WALK_LIB_DIR/pages.mjs" "$dir" $WALK_PAGES || rc=$?
  [ "$rc" = 0 ] || step_fail open_pages "$(cat "$dir/failed.txt" 2>/dev/null || echo "pages.mjs exited $rc")"
  where=""
  [ "$from_outside" = 0 ] || where=", from a browser outside the machine"
  step_ok open_pages "$(printf '%s' "$WALK_PAGES" | sed 's/ /, /g'): each page opened$where, showed its first screen, and its server answered every request"
}

# ---- the people's own steps ----------------------------------------------------

# walk_kempt_state: kempt's state.json (XDG_DATA_HOME, else ~/.local/share).
walk_kempt_state() {
  case "${XDG_DATA_HOME:-}" in
    /*) printf '%s\n' "$XDG_DATA_HOME/kempt/state.json" ;;
    *) printf '%s\n' "$HOME/.local/share/kempt/state.json" ;;
  esac
}

# kempt_state_field <field>: from state.json, repo_url, repo_dir, or layers
# (each layer as name=source-url, space-separated), or subaud_dir (the
# subaud layer checkout). Prints nothing for a missing state or field.
kempt_state_field() {
  f="$(walk_kempt_state)"
  [ -f "$f" ] || return 0
  # shellcheck disable=SC2016  # the backticks are JavaScript's
  "$WALK_NODE" -e '
const [file, field] = process.argv.slice(1);
const s = JSON.parse(require("fs").readFileSync(file, "utf8"));
if (field === "layers") console.log((s.layers || []).map((l) => `${l.name}=${(l.source && (l.source.url || l.source.dir)) || ""}`).join(" "));
else if (field === "subaud_dir") console.log(s.layers?.find(l => l.name === "subaud")?.source?.dir || "");
else console.log(s[field] || "");
' "$f" "$1"
}

# is_starter <url>: the starter's git url, with or without .git.
is_starter() {
  [ "$1" = "$WALK_STARTER" ] || [ "$1" = "${WALK_STARTER%.git}" ]
}

# install_kempt <step>: kempt's installer, as a person runs it (gated: after
# prepare_token). Fetched to the evidence, then run, as the setup line is.
install_kempt() {
  printf '$ curl -fsSL %s | sh\n' "$WALK_KEMPT_INSTALL"
  curl -fsSL "$WALK_KEMPT_INSTALL" -o "$WALK_EVIDENCE/kempt-install.sh" ||
    step_fail "$1" "could not fetch $WALK_KEMPT_INSTALL"
  sh "$WALK_EVIDENCE/kempt-install.sh" || step_fail "$1" "kempt's installer failed (above)"
  walk_login_env
  command -v kempt >/dev/null 2>&1 || step_fail "$1" "kempt's installer ran, but kempt isn't on PATH"
}

# previous_starter: the starter's previous release, from the starter's
# checkout in kempt's repo dir. The starter has no release tags, so it is the commit before the newest
# that changed kempt.toml: the second line of git log -2 -- kempt.toml.
previous_starter() {
  git -C "$WALK_KEMPT_REPO" log -2 --format=%H -- kempt.toml | sed -n 2p
}

# follow_starter [before]: someone already on kempt, following the starter
# as they would have had it: kempt's installer, the starter cloned into
# kempt's repo dir (as kempt init clones it) and put at a commit, then kempt
# init with the starter's suite profile, which applies that commit and never
# main. The commit is the starter's previous release (previous_starter); with
# before (a date git reads), the newest commit on the starter's main no later
# than it (day: before the day `kempt version` names): the starter as it
# stood when an older kempt was the latest, which
# that kempt can apply, as today's main may need a newer kempt.
# kempt init reuses a checkout whose origin is the URL it is given, after
# fetching it and fast-forwarding the branch to its upstream (kempt's
# internal/cli/init.go updateCheckout); it has no flag to skip that. So for
# init alone the branch's upstream is itself (branch.<b>.remote "."), which
# leaves it where it is; then the upstream is origin's again, as a clone of
# that time has it, for the line's kempt update to bring main.
follow_starter() {
  before="${1:-}"
  install_kempt follow_starter
  if [ "$before" = day ]; then
    day="$(kempt version 2>&1 | grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}' | head -n 1)"
    [ -n "$day" ] || step_fail follow_starter "kempt version names no day to take the starter at: $(kempt version 2>&1 | tail -n 1)"
    before="$day 00:00 +0000"
  fi
  [ ! -e "$WALK_KEMPT_REPO" ] || step_fail follow_starter "$WALK_KEMPT_REPO is already there: kempt follows something before the starter was cloned"
  printf '$ git clone %s %s\n' "$WALK_STARTER" "$WALK_KEMPT_REPO"
  git clone --quiet "$WALK_STARTER" "$WALK_KEMPT_REPO" || step_fail follow_starter "could not clone the starter (above)"
  if [ -n "$before" ]; then
    commit="$(git -C "$WALK_KEMPT_REPO" rev-list -1 --first-parent --before="$before" HEAD)"
    [ -n "$commit" ] || step_fail follow_starter "the starter's main has no commit from before $before"
    which="as it stood at $before"
  else
    commit="$(previous_starter)"
    [ -n "$commit" ] || step_fail follow_starter "the starter's checkout has no previous change to kempt.toml"
    which="at its previous release"
  fi
  branch="$(git -C "$WALK_KEMPT_REPO" symbolic-ref --short HEAD)" || step_fail follow_starter "the starter's checkout is on no branch"
  printf '$ git -C %s reset --hard %s\n' "$WALK_KEMPT_REPO" "$commit"
  git -C "$WALK_KEMPT_REPO" reset --quiet --hard "$commit" || step_fail follow_starter "could not put the starter's checkout at $commit"
  git -C "$WALK_KEMPT_REPO" config "branch.$branch.remote" . ||
    step_fail follow_starter "could not keep kempt init from fast-forwarding the starter's checkout to main"
  printf '$ kempt init -yes -profile suite %s\n' "$WALK_STARTER"
  kempt init -yes -profile suite "$WALK_STARTER" || step_fail follow_starter "kempt init of the starter at $commit failed (above)"
  git -C "$WALK_KEMPT_REPO" config "branch.$branch.remote" origin ||
    step_fail follow_starter "could not give the starter's checkout its upstream origin/$branch back"
  head="$(git -C "$WALK_KEMPT_REPO" rev-parse HEAD)"
  [ "$head" = "$(git -C "$WALK_KEMPT_REPO" rev-parse "$commit")" ] ||
    step_fail follow_starter "kempt init moved the starter's checkout to $head, not $commit"
  step_ok follow_starter "kempt follows the starter $which, $(printf '%s' "$commit" | cut -c1-12), applied by kempt init; main was never applied"
}

# check_followed: the line took setup.sh's update branch ("Checking the
# suite…", not kempt init), kempt still follows the starter as its base with
# no subaud layer, and the starter's checkout is at origin/main's head.
check_followed() {
  grep -qF "Checking the suite" "$WALK_EVIDENCE/setup-out.txt" 2>/dev/null ||
    step_fail check_followed "the setup line didn't print \"Checking the suite…\": it didn't take kempt update for a machine that follows the starter"
  base="$(kempt_state_field repo_url)"
  is_starter "$base" || step_fail check_followed "kempt's base is ${base:-nothing}, not the starter"
  for l in $(kempt_state_field layers); do
    [ "${l%%=*}" != subaud ] || step_fail check_followed "kempt has a subaud layer ($l): the starter was added again under itself"
  done
  head="$(git -C "$WALK_KEMPT_REPO" rev-parse HEAD 2>/dev/null)" || head=""
  want="$(git -C "$WALK_KEMPT_REPO" rev-parse origin/main 2>/dev/null)" || want=""
  if [ -n "$WALK_STARTER_REF" ]; then
    # Following the starter's branch: origin/main's head with every commit
    # of the branch on it (git cherry marks one missing from HEAD with +).
    ref="$WALK_STARTER_REF"
    git -C "$WALK_KEMPT_REPO" merge-base --is-ancestor origin/main HEAD 2>/dev/null ||
      step_fail check_followed "the starter's checkout is at ${head:-nothing}, which doesn't hold origin/main's head ${want:-unknown}"
    fork="$(git -C "$WALK_KEMPT_REPO" merge-base origin/main "origin/$ref" 2>/dev/null)" ||
      step_fail check_followed "the starter's checkout has no origin/$ref to compare with"
    lost="$(git -C "$WALK_KEMPT_REPO" cherry HEAD "origin/$ref" "$fork" | grep -c '^+')" || lost=0
    [ "$lost" = 0 ] || step_fail check_followed "the starter's checkout at $(printf '%s' "$head" | cut -c1-12) lacks $lost of the branch $ref's commits"
    step_ok check_followed "the line took kempt update, kempt still follows the starter as its base with no subaud layer, and its checkout ($(printf '%s' "$head" | cut -c1-12)) is origin/main with the branch $ref's commits on it"
    return 0
  fi
  if [ -z "$head" ] || [ "$head" != "$want" ]; then
    step_fail check_followed "the starter's checkout is at ${head:-nothing}, not origin/main's head ${want:-unknown}"
  fi
  step_ok check_followed "the line took kempt update, kempt still follows the starter as its base with no subaud layer, and its checkout is at origin/main ($(printf '%s' "$head" | cut -c1-12))"
}

# follow_own_repo: someone keeping their own setup. The fixture (their own
# kempt repo: a dotfile and their Claude Code rules, as links) becomes a git
# repo with one commit in $WALK_OWN_REPO, outside the home, standing in for
# their GitHub repo; kempt's installer and kempt init with its profile mine;
# then their own edit to ~/.claude/CLAUDE.md, through the link into their
# checkout, as their editor makes it.
follow_own_repo() {
  rm -rf "$WALK_OWN_REPO"
  if ! { mkdir -p "$WALK_OWN_REPO" && cp -R "$WALK_FIXTURES/own-setup/." "$WALK_OWN_REPO/"; }; then
    step_fail follow_own_repo "could not copy the fixture to $WALK_OWN_REPO"
  fi
  printf '$ git init %s && git commit -m "my setup"\n' "$WALK_OWN_REPO"
  {
    git -C "$WALK_OWN_REPO" init -q -b main &&
      git -C "$WALK_OWN_REPO" add -A &&
      git -C "$WALK_OWN_REPO" -c user.name=walk -c user.email=walk@example.invalid commit -q -m "my setup"
  } || step_fail follow_own_repo "could not make $WALK_OWN_REPO a git repo"
  # Someone who keeps their Claude Code rules in their repo has Claude Code:
  # kempt links nothing into ~/.claude without it. Anthropic's installer, as
  # setup.sh runs it.
  printf '$ curl -fsSL %s | bash\n' "$WALK_CLAUDE_INSTALL"
  curl -fsSL "$WALK_CLAUDE_INSTALL" -o "$WALK_EVIDENCE/claude-install.sh" ||
    step_fail follow_own_repo "could not fetch $WALK_CLAUDE_INSTALL"
  bash "$WALK_EVIDENCE/claude-install.sh" || step_fail follow_own_repo "Claude Code's installer failed (above)"
  install_kempt follow_own_repo
  printf '$ kempt init -yes -profile mine %s\n' "$WALK_OWN_REPO"
  kempt init -yes -profile mine "$WALK_OWN_REPO" || step_fail follow_own_repo "kempt init of their own repo failed (above)"
  [ -L "$HOME/.claude/CLAUDE.md" ] || step_fail follow_own_repo "kempt init didn't link ~/.claude/CLAUDE.md into their checkout"
  printf '$ echo "%s" >> ~/.claude/CLAUDE.md\n' "$WALK_OWN_EDIT"
  printf '%s\n' "$WALK_OWN_EDIT" >>"$HOME/.claude/CLAUDE.md" || step_fail follow_own_repo "could not edit ~/.claude/CLAUDE.md"
  step_ok follow_own_repo "kempt follows their own repo ($WALK_OWN_REPO, profile mine), and they added a line of their own to ~/.claude/CLAUDE.md"
}

# own_link_ok <target> <from>: the target is still a link to <from> in their
# checkout ($repo_dir), holding every line of the fixture's file. Prints why
# not, and returns 1, when it isn't.
own_link_ok() {
  if [ ! -L "$1" ]; then
    printf '%s is no longer a link into their checkout' "$1"
    return 1
  fi
  to="$(readlink "$1")"
  case "$to" in
    "$repo_dir/$2") ;;
    *)
      printf '%s links to %s, not %s' "$1" "$to" "$repo_dir/$2"
      return 1
      ;;
  esac
  while IFS= read -r want || [ -n "$want" ]; do
    [ -z "$want" ] || grep -qxF -- "$want" "$1" || {
      printf '%s lost the line "%s" of their file' "$1" "$want"
      return 1
    }
  done <"$WALK_FIXTURES/own-setup/$2"
}

# check_own_setup: kempt still follows their repo as its base, with the
# starter as the layer subaud; their dotfile and rules file are still links
# into their checkout with their text; and their own line is still there.
check_own_setup() {
  base="$(kempt_state_field repo_url)"
  [ "$base" = "$WALK_OWN_REPO" ] || step_fail check_own_setup "kempt's base is ${base:-nothing}, not their repo $WALK_OWN_REPO"
  layer=""
  for l in $(kempt_state_field layers); do
    [ "${l%%=*}" != subaud ] || layer="${l#*=}"
  done
  is_starter "$layer" || step_fail check_own_setup "kempt has no layer subaud following the starter (layers: $(kempt_state_field layers))"
  layer_result=""
  if [ -n "$WALK_STARTER_REF" ]; then
    layer_dir="$(kempt_state_field subaud_dir)"
    installed=""
    if [ -n "$layer_dir" ] && [ -e "$layer_dir/.git" ]; then
      installed="$(git -C "$layer_dir" rev-parse --verify HEAD 2>/dev/null)" || installed=""
    fi
    layer_result="; subaud source.dir ${layer_dir:-missing}: expected $WALK_STARTER_COMMIT, installed ${installed:-nothing}"
    [ -n "$installed" ] && [ "$installed" = "$WALK_STARTER_COMMIT" ] || step_fail check_own_setup "wrong layer$layer_result"
  fi
  repo_dir="$(kempt_state_field repo_dir)"
  why="$(own_link_ok "$HOME/.config/own/aliases" config/own/aliases)" || step_fail check_own_setup "$why"
  why="$(own_link_ok "$HOME/.claude/CLAUDE.md" claude/CLAUDE.md)" || step_fail check_own_setup "$why"
  grep -qxF -- "$WALK_OWN_EDIT" "$HOME/.claude/CLAUDE.md" ||
    step_fail check_own_setup "$HOME/.claude/CLAUDE.md lost their own line \"$WALK_OWN_EDIT\""
  step_ok check_own_setup "kempt follows their repo with the starter as the layer subaud under it; ~/.config/own/aliases and ~/.claude/CLAUDE.md are still links into their checkout with their text, and their own line is kept$layer_result"
}

# walk_token_file: where prepare_token left the test account's token, as
# setup.sh and every tool read it.
walk_token_file() {
  case "${SUBAUD_HOME:-}" in
    /*) printf '%s\n' "$SUBAUD_HOME/config/token" ;;
    *) case "${XDG_CONFIG_HOME:-}" in /*) printf '%s\n' "$XDG_CONFIG_HOME/subaud/token" ;; *) printf '%s\n' "$HOME/.config/subaud/token" ;; esac ;;
  esac
}

# walk_api_open: a private folder ($api_dir) for asking the access service,
# its token in a curl config (auth), as kempt's installer keeps it: the token
# never reaches a command line, the output or the evidence. walk_api_close
# removes it.
walk_api_open() {
  tf="$(walk_token_file)"
  [ -s "$tf" ] || return 1
  api_dir="$(mktemp -d "${walk_tmp%/}/walk-api.XXXXXX")" || return 1
  # A step that fails exits the walk: the folder goes with it.
  trap 'rm -rf "$api_dir"' EXIT
  chmod 700 "$api_dir" &&
    (umask 077 && printf 'header = "Authorization: Bearer %s"\n' "$(tr -d ' \t\r\n' <"$tf")" >"$api_dir/auth")
}
walk_api_close() {
  rm -rf "${api_dir:?}"
  trap - EXIT
}

# tool_product <tool>: the product a tool's downloads belong to (tackle's
# cast, scratch and creel are tackle's).
tool_product() {
  case "$1" in cast | scratch | creel) echo tackle ;; *) echo "$1" ;; esac
}

# tool_versions <tool>: its released versions, oldest first, one a line, from
# the access service's GET /versions/<tool>. Prints why not, and returns 1,
# when the service doesn't list them.
tool_versions() {
  code="$(curl -sS -o "$api_dir/resp" -w '%{http_code}' -K "$api_dir/auth" "$WALK_API/versions/$1" 2>/dev/null)" || code=""
  if [ "$code" != 200 ]; then
    printf 'the access service answered %s to GET /versions/%s: %s' "${code:-nothing}" "$1" "$(head -c 200 "$api_dir/resp" 2>/dev/null)"
    return 1
  fi
  "$WALK_NODE" -e '
for (const v of JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).versions || []) console.log(v);
' "$api_dir/resp"
}

# dl_link <tool> <path>: a signed link to <path> under the tool's /dl, from
# the access service's POST /links, as kempt's installer asks for one, kept
# in $api_dir/get as a curl config (the link is never on a command line).
# Prints why not, and returns 1, when the service won't give one.
dl_link() {
  printf '{"product":"%s","path":"%s"}' "$(tool_product "$1")" "$2" >"$api_dir/body"
  code="$(curl -sS -o "$api_dir/resp" -w '%{http_code}' -K "$api_dir/auth" -H 'Content-Type: application/json' \
    --data-binary @"$api_dir/body" "$WALK_API/links" 2>/dev/null)" || code=""
  if [ "$code" != 200 ]; then
    printf 'the access service answered %s to a link for %s: %s' "${code:-nothing}" "$2" "$(head -c 200 "$api_dir/resp" 2>/dev/null)"
    return 1
  fi
  url="$("$WALK_NODE" -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).url || "")' "$api_dir/resp")"
  (umask 077 && printf 'url = "%s"\n' "$(printf '%s' "$url" | sed 's/[\\"]/\\&/g')" >"$api_dir/get")
}

# tool_latest <tool>: the release /dl/<tool>/latest names, read as kempt's
# installer reads it: a signed link from POST /links, then the pointer. Prints
# why not, and returns 1, when it can't.
tool_latest() {
  dl_link "$1" "$1/latest" || return 1
  v="$(curl -fsSL -K "$api_dir/get" 2>/dev/null | tr -d ' \t\r\n')"
  if [ -z "$v" ]; then
    printf 'could not read %s/latest' "$1"
    return 1
  fi
  printf '%s\n' "${v#v}"
}

# release_published <tool> <version>: when the release was published, to the
# second: the Last-Modified of its receipt for this machine's tarball
# (<tool>/<version>/<tool>_<os>_<arch>.tar.gz.receipt), fetched through a
# signed link. The receipt itself holds no time (tool, version, file,
# sha256: go-release's sign-receipts.sh), and go-release uploads receipts
# just after the tarballs and before moving latest. Prints nothing when the
# download has no Last-Modified; prints why not, and returns 1, when it
# can't be fetched.
release_published() {
  f="$1/$2/$1_$(walk_platform).tar.gz.receipt"
  dl_link "$1" "$f" || return 1
  curl -fsS -o /dev/null -D "$api_dir/headers" -K "$api_dir/get" 2>/dev/null || {
    printf 'could not fetch %s through its signed link' "$f"
    return 1
  }
  tr -d '\r' <"$api_dir/headers" | sed -n 's/^[Ll]ast-[Mm]odified:[[:space:]]*//p' | tail -n 1
}

# choose_version <tool> <latest> <listed>: the release the updating person
# starts from: the one the walk's from input names for the tool, which must
# be listed and not the latest; else the listed release just before latest.
# Prints why not, and returns 1, when there is none.
choose_version() {
  want=""
  for p in $(printf '%s' "$WALK_FROM" | tr ',' ' '); do
    [ "${p%%=*}" != "$1" ] || want="${p#*=}"
  done
  shown="$(printf '%s' "$3" | tr '\n' ' ' | sed 's/ $//; s/ /, /g')"
  if [ -n "$want" ]; then
    want="${want#v}"
    printf '%s\n' "$3" | grep -qxF -- "$want" || {
      printf "from names %s %s, which isn't a listed release of %s (listed: %s)" "$1" "$want" "$1" "${shown:-none}"
      return 1
    }
    [ "$want" != "$2" ] || {
      printf 'from names %s %s, its latest release: there is nothing to update from' "$1" "$want"
      return 1
    }
    printf '%s\n' "$want"
    return 0
  fi
  n="$(printf '%s\n' "$3" | grep -c .)" || n=0
  if [ "$n" -le 1 ]; then
    printf '%s has only one listed release (%s): there is no release before latest to update from' "$1" "${shown:-none}"
    return 1
  fi
  prev="$(printf '%s\n' "$3" | awk -v l="$2" '$0 == l { print p; f = 1; exit } { p = $0 } END { exit !f }')" || {
    printf "%s's latest release, %s, isn't among its listed releases (%s)" "$1" "$2" "$shown"
    return 1
  }
  [ -n "$prev" ] || {
    printf "%s's latest release, %s, is its oldest listed release (%s): there is none before it" "$1" "$2" "$shown"
    return 1
  }
  printf '%s\n' "$prev"
}

# choose_previous: for each core tool, the release to start from
# (choose_version) and its latest, asked of the access service, kept in
# previous.tsv (tool, from, latest) for install_previous and check_updated.
choose_previous() {
  for p in $(printf '%s' "$WALK_FROM" | tr ',' ' '); do
    case "$p" in
      [a-z]*=[0-9]*) ;;
      *) step_fail install_previous "from takes tool=version pairs; \"$p\" isn't one" ;;
    esac
    case " $WALK_CORE " in
      *" ${p%%=*} "*) ;;
      *) step_fail install_previous "from names ${p%%=*}, which isn't a core tool ($WALK_CORE)" ;;
    esac
  done
  walk_api_open || step_fail install_previous "no token at $(walk_token_file) to ask the access service with"
  prev_file="$WALK_EVIDENCE/previous.tsv"
  : >"$prev_file"
  for t in $WALK_CORE; do
    latest="$(tool_latest "$t")" || step_fail install_previous "$latest"
    listed="$(tool_versions "$t")" || step_fail install_previous "$listed"
    v="$(choose_version "$t" "$latest" "$listed")" || step_fail install_previous "$v"
    printf '%s\t%s\t%s\n' "$t" "$v" "$latest" >>"$prev_file"
  done
  walk_api_close
}

# previous_of <tool>: the release previous.tsv starts the tool from.
previous_of() { awk -F'\t' -v t="$1" '$1 == t { print $2 }' "$WALK_EVIDENCE/previous.tsv"; }

# apply_pinned: the starter's checkout with each core tool's download step
# pinned to its previous.tsv release (version = "X.Y.Z", which with setup =
# true takes that release's setup too), kempt apply -yes, then the checkout
# put back (git checkout -- kempt.toml), so it is the starter's own file
# again and the line's kempt update finds nothing of the walk's in it.
apply_pinned() {
  toml="$WALK_KEMPT_REPO/kempt.toml"
  while IFS="$(printf '\t')" read -r t v _; do
    if ! grep -qE "^[[:space:]]*tool = \"$t\"[[:space:]]*\$" "$toml"; then
      git -C "$WALK_KEMPT_REPO" checkout -- kempt.toml
      step_fail install_previous "the starter's kempt.toml at $(git -C "$WALK_KEMPT_REPO" rev-parse --short=12 HEAD) has no download step for $t"
    fi
    awk -v t="$t" -v v="$v" '
      { print }
      $0 ~ "^[[:space:]]*tool = \"" t "\"[[:space:]]*$" {
        match($0, /^[[:space:]]*/)
        printf "%sversion = \"%s\"\n", substr($0, 1, RLENGTH), v
      }' "$toml" >"$toml.walk" && mv "$toml.walk" "$toml"
  done <"$WALK_EVIDENCE/previous.tsv"
  printf '$ git -C %s diff\n' "$WALK_KEMPT_REPO"
  git -C "$WALK_KEMPT_REPO" --no-pager diff
  printf '$ kempt apply -yes\n'
  rc=0
  kempt apply -yes || rc=$?
  printf '$ git -C %s checkout -- kempt.toml\n' "$WALK_KEMPT_REPO"
  git -C "$WALK_KEMPT_REPO" checkout -- kempt.toml ||
    step_fail install_previous "could not put the starter's kempt.toml back"
  [ "$rc" = 0 ] || step_fail install_previous "kempt apply with each core tool pinned to its previous release failed (above)"
}

# installed_version <tool>: the X.Y.Z `<tool> version` reports. Prints why
# not, and returns 1, when it reports none.
installed_version() {
  vo="$WALK_EVIDENCE/.version-$1"
  rc=0
  walk_run "$vo" "$1" version || rc=$?
  if [ "$rc" != 0 ]; then
    printf '%s version %s' "$1" "$(said "$rc" "$vo")"
    rm -f "$vo"
    return 1
  fi
  iv="$(grep -oE '[0-9]+\.[0-9]+\.[0-9]+' "$vo" | head -n 1)"
  last="$(last_line "$vo")"
  rm -f "$vo"
  [ -n "$iv" ] || {
    printf '%s version names no version: %s' "$1" "$last"
    return 1
  }
  printf '%s\n' "$iv"
}

# starter_when <kempt version>: sets when, the time the updating person's
# starter is taken at: kempt's release's publish time (release_published,
# to the second). A download with no Last-Modified falls back to the day
# its kempt names in `kempt version` (after follow_starter installs it): the
# starter's newest commit before that day (when = "<day> 00:00 +0000"),
# with a line saying so. A release whose receipt can't be fetched fails.
starter_when() {
  walk_api_open || step_fail install_previous "no token at $(walk_token_file) to ask the access service with"
  when="$(release_published kempt "$1")" || step_fail install_previous "kempt $1's publish time: $when"
  walk_api_close
  if [ -n "$when" ]; then
    printf "kempt %s was published at %s (its receipt's Last-Modified): the starter is taken as it stood then\n" "$1" "$when"
  else
    when=day
    printf "kempt %s's receipt has no Last-Modified: the starter is taken as it stood before the day its kempt names\n" "$1"
  fi
}

# install_previous: someone updating from an older install: the
# already-on-kempt machine with every core tool at an earlier release, signed
# in. Each tool's release comes from choose_previous (the access service's
# list; the walk's from input, or the release before latest). kempt's
# installer at kempt's (KEMPT_VERSION), follow_starter with the starter as
# it stood when that kempt was published (starter_when), then apply_pinned.
# Each tool must then report the release it was pinned to.
install_previous() {
  choose_previous
  KEMPT_VERSION="$(previous_of kempt)"
  export KEMPT_VERSION
  starter_when "$KEMPT_VERSION"
  follow_starter "$when"
  unset KEMPT_VERSION
  apply_pinned
  held=""
  while IFS="$(printf '\t')" read -r t v latest; do
    now="$(installed_version "$t")" || step_fail install_previous "$now"
    [ "$now" = "$v" ] || step_fail install_previous "$t reports $now after kempt apply, not the release it was pinned to, $v"
    held="$held${held:+, }$t $v (latest $latest)"
  done <"$WALK_EVIDENCE/previous.tsv"
  record_latest
  step_ok install_previous "kempt follows the starter with every core tool at an earlier release: $held"
}

# record_latest: each core tool's latest, read again just before the setup
# line runs, put in previous.tsv's third column. The line installs whatever is
# latest while it runs, and a release can land after that: check_updated
# compares with this, not with a latest read after the line.
record_latest() {
  walk_api_open || step_fail install_previous "no token at $(walk_token_file) to ask the access service with"
  : >"$WALK_EVIDENCE/previous.tsv.new"
  while IFS="$(printf '\t')" read -r t v _; do
    latest="$(tool_latest "$t")" || step_fail install_previous "$latest"
    printf '%s\t%s\t%s\n' "$t" "$v" "$latest" >>"$WALK_EVIDENCE/previous.tsv.new"
  done <"$WALK_EVIDENCE/previous.tsv"
  walk_api_close
  mv "$WALK_EVIDENCE/previous.tsv.new" "$WALK_EVIDENCE/previous.tsv"
}

# listed_after <listed> <release> <version>: the version comes after the
# release in the access service's list (tool_versions, oldest first).
listed_after() {
  printf '%s\n' "$1" | awk -v l="$2" -v n="$3" '$0 == l { seen = 1; next } seen && $0 == n { ok = 1 } END { exit !ok }'
}

# new_major <from> <to>: to's major version is higher, kempt's own rule for a
# release update holds. 0.52.0 to 0.53.0 isn't one.
new_major() { [ "${2%%.*}" -gt "${1%%.*}" ] 2>/dev/null; }

# held_at <tool> <version>: the release the line's kempt update named when it
# held the tool at the version, from kempt's own words in setup-out.txt:
#   held muster 0.52.0 -> 1.0.0 (major release): run kempt upgrade muster
# alone on a line, or after "  ^ " in kempt's plan (a tool with a release
# setup); or, from a kempt that prints plain words, these two lines together:
#   muster            0.52.0 → 1.0.0   a new major version
#     To take it: kempt upgrade muster
# awk reads those as bytes (LC_ALL=C), so → needs no UTF-8 locale. Prints
# nothing when the line named none.
held_at() {
  {
    sed -n 's/^[[:space:]]*\(\^ \)\{0,1\}held \([^ ]*\) \([^ ]*\) -> \([^ ]*\) (major release): run kempt upgrade \([^ ]*\)[[:space:]]*$/\2 \3 \4 \5/p' \
      "$WALK_EVIDENCE/setup-out.txt"
    LC_ALL=C awk '
      row != "" && NF == 6 && /^ *To take it: kempt upgrade / { print row, $6 }
      { row = "" }
      NF == 8 && $3 == "→" && /  a new major version *$/ { row = $1 " " $2 " " $4 }
    ' "$WALK_EVIDENCE/setup-out.txt"
  } 2>/dev/null |
    awk -v t="$1" -v v="$2" '$1 == t && $2 == v && $4 == t { to = $3 } END { if (to != "") print to }'
}

# check_updated: each core tool now reports a release other than the one
# install_previous installed, and it is the latest release recorded in
# previous.tsv just before the line ran, or a later release the access service
# lists (one released while the line ran). One exception, for every tool but
# kempt itself (which updates itself to any release): kempt update never takes
# a tool to a new major release. Such a tool must still be at its earlier
# release, and the line must have named it as held, with that release and the
# kempt upgrade that takes it; it is kept in held.tsv (tool, from, to) for
# upgrade_held. Every tool is checked; the step fails naming each that is
# wrong.
check_updated() {
  [ -s "$WALK_EVIDENCE/previous.tsv" ] || step_fail check_updated "install_previous left no previous.tsv"
  walk_api_open || step_fail check_updated "no token at $(walk_token_file) to ask the access service with"
  : >"$WALK_EVIDENCE/held.tsv"
  moved=""
  bad=""
  while IFS="$(printf '\t')" read -r t v latest; do
    # A tool of the pull request's build: the version the line left, before
    # put_build replaced it.
    left="$(build_line_left "$t")"
    if [ -n "$left" ]; then
      now="$(printf '%s\n' "$left" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1)"
      [ -n "$now" ] || now="$left"
    else
      now="$(installed_version "$t")" || {
        bad="$bad${bad:+; }$now"
        continue
      }
    fi
    if [ "$now" = "$v" ]; then
      to=""
      [ "$t" = kempt ] || to="$(held_at "$t" "$v")"
      if [ -n "$to" ] && [ "$to" != "$latest" ]; then
        listed="$(tool_versions "$t")" || step_fail check_updated "$listed"
        listed_after "$listed" "$latest" "$to" || to=""
      fi
      if [ -n "$to" ] && new_major "$v" "$to"; then
        printf '%s\t%s\t%s\n' "$t" "$v" "$to" >>"$WALK_EVIDENCE/held.tsv"
        moved="$moved${moved:+, }$t held at $v (kempt upgrade $t takes $to)"
        continue
      fi
      bad="$bad${bad:+; }$t is still at $v, the release it was installed at (latest is $latest)"
      if [ "$t" != kempt ] && new_major "$v" "$latest"; then
        bad="$bad, and the line didn't say \"held $t $v -> $latest (major release): run kempt upgrade $t\""
      fi
    elif [ "$t" != kempt ] && new_major "$v" "$now"; then
      bad="$bad${bad:+; }$t went from $v to $now, a new major release, without kempt upgrade"
    elif [ "$now" = "$latest" ]; then
      moved="$moved${moved:+, }$t $v -> $now"
    else
      listed="$(tool_versions "$t")" || step_fail check_updated "$listed"
      if listed_after "$listed" "$latest" "$now"; then
        moved="$moved${moved:+, }$t $v -> $now (newer than $latest, the latest before the line ran)"
      else
        bad="$bad${bad:+; }$t moved from $v to $now, not to its latest release $latest"
      fi
    fi
  done <"$WALK_EVIDENCE/previous.tsv"
  walk_api_close
  [ -z "$bad" ] || step_fail check_updated "$bad"
  if [ -s "$WALK_EVIDENCE/held.tsv" ]; then
    step_ok check_updated "every core tool moved to its latest release, or was held at a new major one: $moved"
  else
    step_ok check_updated "every core tool moved to its latest release: $moved"
  fi
}

# upgrade_held: for each tool check_updated found held, the command kempt
# named, kempt upgrade <tool> (-yes: the person's yes to its question), then
# the tool must report the release it was held from, or a later one the access
# service lists. A tool of the pull request's build isn't upgraded: put_build
# already put the build in its place. Nothing held: no step.
upgrade_held() {
  [ -s "$WALK_EVIDENCE/held.tsv" ] || return 0
  walk_api_open || step_fail upgrade_held "no token at $(walk_token_file) to ask the access service with"
  took=""
  bad=""
  # The list is read on fd 3: kempt keeps the terminal as its input.
  while IFS="$(printf '\t')" read -r t v to <&3; do
    if [ -n "$(build_line_left "$t")" ]; then
      took="$took${took:+, }$t not upgraded (the pull request's build is in its place)"
      continue
    fi
    printf '$ kempt upgrade -yes %s\n' "$t"
    rc=0
    kempt upgrade -yes "$t" 3<&- || rc=$?
    if [ "$rc" != 0 ]; then
      bad="$bad${bad:+; }kempt upgrade $t exited $rc (above)"
      continue
    fi
    now="$(installed_version "$t")" || {
      bad="$bad${bad:+; }$now"
      continue
    }
    if [ "$now" != "$to" ]; then
      listed="$(tool_versions "$t")" || step_fail upgrade_held "$listed"
      listed_after "$listed" "$to" "$now" || {
        bad="$bad${bad:+; }$t is at $now after kempt upgrade $t, not at $to"
        continue
      }
    fi
    took="$took${took:+, }$t $v -> $now"
  done 3<"$WALK_EVIDENCE/held.tsv"
  walk_api_close
  [ -z "$bad" ] || step_fail upgrade_held "$bad"
  step_ok upgrade_held "kempt upgrade took each held tool to its new major release: $took"
}

# check_clean_path: before the line, the person's shell finds none of the
# walk's own tools (node, asciinema, agg): the WSL stand-in's container must
# be the plain machine, with the walk's tools only on its own commands.
check_clean_path() {
  found=""
  for c in node asciinema agg; do
    p="$(command -v "$c" 2>/dev/null)" || p=""
    [ -z "$p" ] || found="$found${found:+, }$p"
  done
  [ -z "$found" ] || step_fail check_clean_path "the person's shell finds the walk's own tools before the line: $found"
  step_ok check_clean_path "the person's shell finds no node, asciinema or agg before the line"
}

# check_addresses: each tool with a page, started as a person starts it,
# `<tool> serve` with no --no-open (there is no xdg-open on WSL), even one
# already serving: within $WALK_PAGE_WAIT seconds it prints a loopback
# address (its own, or the running server's, as "is running: <addr>"), and
# a server answers there. Every tool is checked; the step fails naming each
# that didn't, with what it printed.
check_addresses() {
  dir="$WALK_EVIDENCE/pages"
  mkdir -p "$dir"
  for t in $WALK_PAGES; do
    command -v "$t" >/dev/null 2>&1 || step_fail check_addresses "$t isn't on PATH"
    printf '$ %s serve\n' "$t"
    nohup "$t" serve >"$dir/$t-serve.log" 2>&1 </dev/null &
  done
  seen=""
  bad=""
  for t in $WALK_PAGES; do
    n=0
    addr=""
    while :; do
      addr="$(grep -o 'http://127\.0\.0\.1:[0-9][0-9]*' "$dir/$t-serve.log" 2>/dev/null | head -n 1)" || addr=""
      [ -z "$addr" ] || break
      n=$((n + 1))
      [ "$n" -le "$WALK_PAGE_WAIT" ] || break
      sleep 1
    done
    cat "$dir/$t-serve.log"
    if [ -z "$addr" ]; then
      bad="$bad${bad:+; }$t serve printed no http://127.0.0.1 address in ${WALK_PAGE_WAIT}s: $(last_line "$dir/$t-serve.log")"
      continue
    fi
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$addr/" 2>/dev/null)" || code=""
    case "$code" in
      [1-5][0-9][0-9]) seen="$seen${seen:+, }$t $addr" ;;
      *) bad="$bad${bad:+; }$t serve printed $addr, but nothing answers there" ;;
    esac
  done
  [ -z "$bad" ] || step_fail check_addresses "$bad"
  step_ok check_addresses "$seen: each serve printed its address and answers there, with no browser to open"
}

# check_service_skipped: kempt plan names every service step it can't set up
# with kempt's reason for it: "(skipped: <only-clause>)" for one declared for
# another system, or a backend's "(… requires …)" (with no systemd, "(systemd
# backend requires systemctl)"). Anything else (a failure, a change) fails.
check_service_skipped() {
  out="$WALK_EVIDENCE/kempt-plan.txt"
  printf '$ kempt plan\n'
  rc=0
  walk_run "$out" kempt plan || rc=$?
  cat "$out"
  [ "$rc" = 0 ] || step_fail check_service_skipped "kempt plan $(said "$rc" "$out")"
  # A service step's line: "  ! service <label> (why)", or "  - service
  # (skipped: why)" for one declared for another system.
  services="$(grep -E '^[[:space:]]+[^[:space:]]+ service( |$)' "$out" | grep -v '✓')" || services=""
  if [ -z "$services" ]; then
    step_ok check_service_skipped "no tool declares a service step for this machine, so kempt plan has none to skip"
    return 0
  fi
  printf '%s\n' "$services" | while IFS= read -r line; do
    case "$line" in
      *" service"*"(skipped: "*")"* | *" service"*"("*" requires "*")"*) ;;
      *) printf '%s\n' "$line" ;;
    esac
  done >"$WALK_EVIDENCE/.no-reason"
  if [ -s "$WALK_EVIDENCE/.no-reason" ]; then
    bad="$(head -n 1 "$WALK_EVIDENCE/.no-reason" | sed 's/^[[:space:]]*//')"
    rm -f "$WALK_EVIDENCE/.no-reason"
    step_fail check_service_skipped "kempt plan names a service it neither sets up nor skips with kempt's reason (skipped: … or … requires …): $bad"
  fi
  rm -f "$WALK_EVIDENCE/.no-reason"
  step_ok check_service_skipped "kempt plan names each service it can't set up, with why: $(printf '%s' "$services" | sed 's/^[[:space:]]*//' | tr '\n' ';' | sed 's/;$//; s/;/; /g')"
}

# ---- after the walk ------------------------------------------------------------

# video_time <cast> <seconds>: where a time in the walk falls in agg's video,
# which shortens every pause to $WALK_IDLE seconds.
video_time() {
  "$WALK_NODE" -e '
const [file, at, limit] = process.argv.slice(1);
const lines = require("fs").readFileSync(file, "utf8").split("\n").filter(Boolean);
const head = JSON.parse(lines[0]);
let raw = 0, video = 0, prev = 0;
for (const l of lines.slice(1)) {
  const e = JSON.parse(l);
  if (!Array.isArray(e)) continue;
  const gap = head.version >= 3 ? e[0] : e[0] - prev;
  prev = head.version >= 3 ? 0 : e[0];
  if (raw + gap > Number(at)) break;
  raw += gap;
  video += Math.min(gap, Number(limit));
}
console.log(Math.round(video));
' "$1" "$2" "$WALK_IDLE"
}

# mmss <seconds>
mmss() { printf '%d:%02d' $(($1 / 60)) $(($1 % 60)); }

# to_mp4 <in> <out>: a video any browser plays.
to_mp4() {
  "$WALK_FFMPEG" -v error -y -i "$1" -an -movflags +faststart -pix_fmt yuv420p \
    -vf 'scale=trunc(iw/2)*2:trunc(ih/2)*2' -c:v libx264 -preset veryfast -crf 26 "$2"
}

# collect: checks every recording and log for the token, then makes videos
# of the clean recordings, and writes the summary. Runs with or without a
# failed walk. A recording that holds the token is deleted with every file
# made from it, no video is made of it, and collect fails.
collect() {
  ev="$WALK_EVIDENCE"
  problems=""
  if [ -n "${SUBAUD_TOKEN:-}" ]; then
    tf="$(mktemp)"
    (umask 077 && printf '%s\n' "$SUBAUD_TOKEN" >"$tf")
    leaked="$(grep -rlF -f "$tf" "$ev" 2>/dev/null || true)"
    rm -f "$tf"
    if [ -n "$leaked" ]; then
      count="$(printf '%s\n' "$leaked" | wc -l | tr -d ' ')"
      printf '%s\n' "$leaked" | while IFS= read -r f; do
        case "$f" in
          # The terminal: its recording and its text are one recording.
          "$ev"/terminal.*) rm -f "$ev"/terminal.* ;;
          # A page: its text, log, screenshot and video are one recording.
          "$ev"/pages/*.txt | "$ev"/pages/*.log)
            base="${f%.*}"
            rm -f "$base.txt" "$base.log" "$base.png" "$base.webm" "$base.mp4"
            ;;
          *) rm -f "$f" ;;
        esac
      done
      problems="${problems}- the token was found in ${count} evidence file(s): each, and every recording made with it, was deleted and no video was made of it\n"
    fi
  fi

  if [ -s "$ev/terminal.cast" ]; then
    if "$WALK_AGG" --quiet --no-loop --idle-time-limit "$WALK_IDLE" "$ev/terminal.cast" "$ev/terminal.gif" &&
      to_mp4 "$ev/terminal.gif" "$ev/terminal.mp4"; then
      rm -f "$ev/terminal.gif"
    else
      problems="${problems}- the terminal video could not be made from terminal.cast\n"
    fi
  fi
  for w in "$ev"/pages/*.webm; do
    [ -f "$w" ] || continue
    if to_mp4 "$w" "${w%.webm}.mp4"; then rm -f "$w"; else problems="${problems}- could not make ${w##*/} an mp4\n"; fi
  done

  walk_summary "$problems" >"$ev/summary.md"
  cat "$ev/summary.md"
  [ -z "$problems" ]
}

# walk_summary <problems>: the run's summary in Markdown.
# shellcheck disable=SC2016  # the backticks are Markdown's
walk_summary() {
  ev="$WALK_EVIDENCE"
  printf '### Walk: %s on %s\n\n' "$WALK_PERSON" "$WALK_SYSTEM"
  if [ -s "$ev/steps.tsv" ]; then
    printf '| | Step | At | What it checked |\n|---|---|---|---|\n'
    while IFS="$(printf '\t')" read -r status step at line; do
      mark="ok"
      [ "$status" = ok ] || mark="**failed**"
      printf '| %s | `%s` | %s | %s |\n' "$mark" "$step" "$(mmss "$at")" "$(printf '%s' "$line" | sed 's/|/\\|/g')"
    done <"$ev/steps.tsv"
    printf '\n'
  else
    printf 'No step ran.\n\n'
  fi
  failed="$(grep '^FAIL' "$ev/steps.tsv" 2>/dev/null | head -n 1)" || failed=""
  if [ -n "$failed" ]; then
    step="$(printf '%s' "$failed" | cut -f2)"
    at="$(printf '%s' "$failed" | cut -f3)"
    if [ -s "$ev/terminal.cast" ]; then
      vt="$(video_time "$ev/terminal.cast" "$at" 2>/dev/null)" || vt=""
      if [ -n "$vt" ]; then
        printf '**Failed at `%s`**, %s into the walk: %s into `terminal.mp4`.\n\n' "$step" "$(mmss "$at")" "$(mmss "$vt")"
      else
        printf '**Failed at `%s`**, %s into the walk.\n\n' "$step" "$(mmss "$at")"
      fi
    else
      printf '**Failed at `%s`**, before the terminal recording began.\n\n' "$step"
    fi
  elif [ -s "$ev/.elapsed" ]; then
    printf 'Every step passed, in %s.\n\n' "$(mmss "$(cat "$ev/.elapsed")")"
  fi
  if [ -n "$1" ]; then
    printf 'Problems collecting the evidence:\n\n'
    printf '%b' "$1"
    printf '\n'
  fi
}

# ---- the walk ------------------------------------------------------------------

walk_begin() {
  : "${WALK_EVIDENCE:?set WALK_EVIDENCE to the folder the evidence goes in}"
  mkdir -p "$WALK_EVIDENCE"
  WALK_EVIDENCE="$(CDPATH='' cd -- "$WALK_EVIDENCE" && pwd)"
  export WALK_EVIDENCE
  : >"$WALK_EVIDENCE/steps.tsv"
  date +%s >"$WALK_EVIDENCE/.t0"
  for c in "$WALK_ASCIINEMA" "$WALK_NODE" curl; do
    command -v "$c" >/dev/null 2>&1 || step_fail walk "$c is needed to run a walk and isn't on PATH"
  done
  TERM=xterm-256color
  export TERM
}

# walk_record_terminal: runs this script's person() inside a terminal
# recording, prints what the terminal showed, and exits with the walk's status.
walk_record_terminal() {
  rc=0
  "$WALK_ASCIINEMA" rec --headless --window-size "$WALK_SIZE" --return --overwrite \
    --title "walk: $WALK_PERSON on $WALK_SYSTEM" \
    -c "sh '$WALK_SELF' inside" "$WALK_EVIDENCE/terminal.cast" || rc=$?
  "$WALK_ASCIINEMA" convert --overwrite "$WALK_EVIDENCE/terminal.cast" "$WALK_EVIDENCE/terminal.txt" >/dev/null 2>&1 &&
    cat "$WALK_EVIDENCE/terminal.txt"
  walk_elapsed >"$WALK_EVIDENCE/.elapsed"
  if [ "$rc" != 0 ] && ! grep -q '^FAIL' "$WALK_EVIDENCE/steps.tsv"; then
    walk_record FAIL walk "the walk stopped (exit $rc) before a step said why"
  fi
  return "$rc"
}

walk_main() {
  case "${1:-}" in
    "")
      walk_begin
      stock_machine
      prepare_token
      walk_record_terminal
      ;;
    inside)
      : "${WALK_EVIDENCE:?}"
      date +%s >"$WALK_EVIDENCE/.t0"
      if [ "$(uname -s)" = Linux ]; then linux_handoff="$WALK_EVIDENCE/setup-out.txt"; fi
      person
      ;;
    pages)
      # From outside the person's machine (the WSL stand-in's container),
      # while it is still up: open its pages, already served, recording into
      # the same steps.tsv. XDG_STATE_HOME points into the person's home.
      : "${WALK_EVIDENCE:?}"
      open_pages outside
      ;;
    collect)
      : "${WALK_EVIDENCE:?}"
      collect
      ;;
    *)
      printf 'usage: sh %s [pages|collect]\n' "$0" >&2
      exit 2
      ;;
  esac
}
