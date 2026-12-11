#!/bin/sh
# walk/own-setup.sh: someone who keeps their own setup in a kempt repo of
# their own. Before the line, kempt follows their repo (the fixture
# fixtures/own-setup/, a dotfile and their Claude Code rules as links) and they
# have edited their rules file by hand. The line adds the starter as a layer
# under their repo; the walk checks their links and their edit are kept.
#
#   WALK_EVIDENCE=<dir> SUBAUD_TOKEN=<token> sh walk/own-setup.sh
#   WALK_EVIDENCE=<dir> sh walk/own-setup.sh collect
#
# See lib.sh for the steps and README.md for how a repo calls a walk.
set -eu
# shellcheck source=/dev/null  # lib.sh, beside this script
. "$(dirname -- "$0")/lib.sh"

person() {
  follow_own_repo
  run_setup_line
  check_own_setup
  check_kempt
  check_tools
  check_session
  open_pages
}

walk_main "$@"
