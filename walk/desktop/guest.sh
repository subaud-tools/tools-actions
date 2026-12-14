#!/bin/sh
# SSH only asks the installed helper for a login-session run. Never run setup
# as the SSH client, even if the launch agent is absent or refuses the job.
set -eu
umask 077
case ${1-} in
    new-to-kempt) exec /usr/local/libexec/walk-guest submit "${2:?guest marker required}" ;;
    # The helper opens Terminal and runs record-delayed there.
    new-to-kempt-delayed) exec /usr/local/libexec/walk-guest submit "${2:?guest marker required}" delayed ;;
    record|inside|record-delayed|inside-delayed) ;;
    *) exit 2 ;;
esac
[ "${WALK_GUEST_RUN:?}" = "$PWD" ] || exit 1
[ -f raw/authorized ] || exit 1
[ "$(cat /usr/local/etc/walk/marker)" = "${WALK_GUEST_MARKER:?}" ] || exit 1
WALK_EVIDENCE=$PWD/raw
WALK_NODE=/usr/local/libexec/walk-tools/node
WALK_ASCIINEMA=/usr/local/libexec/walk-tools/asciinema
WALK_BUILD=$PWD
WALK_SETUP_FILE=$PWD/setup.sh
WALK_BUILD_TOOLS=$($WALK_NODE -p 'require("./pins.json").tool')
WALK_BUILD_COMMIT=$($WALK_NODE -p 'require("./pins.json").revision')
export WALK_EVIDENCE WALK_NODE WALK_ASCIINEMA WALK_BUILD WALK_SETUP_FILE WALK_BUILD_TOOLS WALK_BUILD_COMMIT
# shellcheck source=/dev/null
. "$PWD/lib.sh"
# GitHub's setup failure diagnostics include an unfiltered screenshot and
# keychain inspection. Only the helper may capture anything on the desktop.
walk_after_setup_failed() { :; }

# The delayed story's terminal is Terminal's own window: asciinema runs
# without --headless, so the Return typed there reaches setup's read from
# /dev/tty. Its transcript isn't printed again into that window.
walk_record_visible() {
    rc=0
    "$WALK_ASCIINEMA" rec --quiet --return --overwrite \
        --title "walk: $WALK_PERSON on $WALK_SYSTEM" \
        -c "sh '$WALK_SELF' inside-delayed" "$WALK_EVIDENCE/terminal.cast" || rc=$?
    "$WALK_ASCIINEMA" convert --overwrite "$WALK_EVIDENCE/terminal.cast" "$WALK_EVIDENCE/terminal.txt" >/dev/null 2>&1 || :
    walk_elapsed >"$WALK_EVIDENCE/.elapsed"
    if [ "$rc" != 0 ] && ! grep -q '^FAIL' "$WALK_EVIDENCE/steps.tsv"; then
        walk_record FAIL walk "the walk stopped (exit $rc) before a step said why"
    fi
    return "$rc"
}

# setup_unmarked <command...>: setup.sh asks for Return only when neither
# WALK_PERSON nor CI is in its environment. This shell keeps WALK_PERSON;
# the command's children see neither.
setup_unmarked() {
    walk_person=$WALK_PERSON
    unset WALK_PERSON CI
    WALK_PERSON=$walk_person
    "$@"
    export WALK_PERSON
}

# check_one_session: the delayed story's one session and one install. The
# cast list holds exactly subaud-start/start, and setup said "Installing the
# suite…" once (a second session or a reinstall fails the story).
check_one_session() {
    list=$WALK_EVIDENCE/cast-list.json
    names=$("$WALK_NODE" -e 'const s = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).sessions || []; console.log(s.map(x => x.name).join(","))' "$list") \
        || step_fail check_one_session "cast-list.json can't be read"
    [ "$names" = subaud-start/start ] \
        || step_fail check_one_session "cast lists ${names:-no sessions}, not only subaud-start/start"
    installs=$(grep -c 'Installing the suite…' "$WALK_EVIDENCE/setup-out.txt" || :)
    [ "$installs" = 1 ] \
        || step_fail check_one_session "setup installed the suite $installs times, not once"
    step_ok check_one_session "cast lists only subaud-start/start and setup installed the suite once"
}

case $1 in
    record|record-delayed)
        walk_begin
        SUBAUD_TOKEN=$(cat /usr/local/etc/walk/entitlement)
        [ -n "$SUBAUD_TOKEN" ] || exit 1
        prepare_token
        ;;
esac
# The record paths re-enter as inside under asciinema's PTY: hidden, or for
# the delayed story inside the visible Terminal window.
case $1 in
    record) walk_record_terminal ;;
    record-delayed) walk_record_visible ;;
    inside) run_setup_line ;;
    inside-delayed) setup_unmarked run_setup_line ;;
esac
case $1 in record*) exit 0 ;; esac
[ -s "$WALK_EVIDENCE/setup-out.txt" ] || exit 1
check_kempt
check_tools
check_session
case $1 in
    inside-delayed) check_one_session ;;
esac

# Verify the installed executable byte for byte, not just the archive label.
archive="${WALK_BUILD_TOOLS}_darwin_arm64.tar.gz"
tar -xOf "$archive" "$WALK_BUILD_TOOLS" > raw/expected-bin
cmp -s raw/expected-bin "$WALK_BIN/$WALK_BUILD_TOOLS" || exit 1
version=$(bin_version "$WALK_BIN/$WALK_BUILD_TOOLS")
carries_commit "$version" "$WALK_BUILD_COMMIT" || exit 1
for tool in $WALK_TOOLS "$WALK_BUILD_TOOLS"; do
    version=$(bin_version "$WALK_BIN/$tool")
    printf '%s\t%s\n' "$tool" "$version" >> raw/versions
done
git -C "$WALK_KEMPT_REPO" rev-parse HEAD > raw/starter
