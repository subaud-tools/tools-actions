#!/bin/sh
# SSH only asks the installed helper for a login-session run. Never run setup
# as the SSH client, even if the launch agent is absent or refuses the job.
set -eu
umask 077
case ${1-} in
    new-to-kempt) exec /usr/local/libexec/walk-guest submit "${2:?guest marker required}" ;;
    record|inside) ;;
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
if [ "$1" = record ]; then
    walk_begin
    SUBAUD_TOKEN=$(cat /usr/local/etc/walk/entitlement)
    [ -n "$SUBAUD_TOKEN" ] || exit 1
    prepare_token
    walk_record_terminal
    exit 0
fi

# walk_record_terminal re-enters here under asciinema's private PTY.
run_setup_line
[ -s "$WALK_EVIDENCE/setup-out.txt" ] || exit 1
check_kempt
check_tools
check_session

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
