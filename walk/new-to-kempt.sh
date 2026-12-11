#!/bin/sh
# walk/new-to-kempt.sh: someone new to kempt, on a fresh machine. Nothing is
# prepared before the line: the test account's token goes where the setup line
# looks, the line runs, and the walk checks what that person would see.
#
#   WALK_EVIDENCE=<dir> SUBAUD_TOKEN=<token> sh walk/new-to-kempt.sh
#   WALK_EVIDENCE=<dir> sh walk/new-to-kempt.sh collect
#
# See lib.sh for the steps and README.md for how a repo calls a walk.
set -eu
# shellcheck source=/dev/null  # lib.sh, beside this script
. "$(dirname -- "$0")/lib.sh"

person() {
  run_setup_line
  check_kempt
  check_tools
  check_session
  open_pages
}

walk_main "$@"
