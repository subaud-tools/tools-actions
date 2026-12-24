#!/bin/sh
# walk/updating.sh: someone updating from an older install. Before the line,
# the already-on-kempt machine with every core tool at an earlier release:
# each tool's release before latest, or the one the walk's from input names
# (WALK_FROM, tool=version pairs), as the access service lists them. The
# line's kempt update brings them up to date; the walk checks each is now at
# its latest release. A tool whose latest is a new major release (0.x to 1.0)
# is held instead, kempt itself excepted: the walk checks the line named it,
# then runs the kempt upgrade it names.
#
#   WALK_EVIDENCE=<dir> SUBAUD_TOKEN=<token> [WALK_FROM='muster=0.48.1'] sh walk/updating.sh
#   WALK_EVIDENCE=<dir> sh walk/updating.sh collect
#
# See lib.sh for the steps and README.md for how a repo calls a walk.
set -eu
# shellcheck source=/dev/null  # lib.sh, beside this script
. "$(dirname -- "$0")/lib.sh"

person() {
  install_previous
  run_setup_line
  check_updated
  upgrade_held
  check_kempt
  check_tools
  check_session
  open_pages
}

walk_main "$@"
