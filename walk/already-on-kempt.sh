#!/bin/sh
# walk/already-on-kempt.sh: someone already on kempt, following the starter
# at its previous release. Before the line, kempt's installer, the starter
# cloned at the commit before the newest change to its kempt.toml, and kempt
# init with it, which applies that commit and never main. The line takes
# kempt update; the walk checks it
# still follows the starter, now at its newest commit.
#
#   WALK_EVIDENCE=<dir> SUBAUD_TOKEN=<token> sh walk/already-on-kempt.sh
#   WALK_EVIDENCE=<dir> sh walk/already-on-kempt.sh collect
#
# See lib.sh for the steps and README.md for how a repo calls a walk.
set -eu
# shellcheck source=/dev/null  # lib.sh, beside this script
. "$(dirname -- "$0")/lib.sh"

person() {
  follow_starter
  run_setup_line
  check_followed
  check_kempt
  check_tools
  check_session
  open_pages
}

walk_main "$@"
