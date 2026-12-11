#!/bin/sh
# walk/wsl-stand-in.sh: Linux standing in for WSL, inside a plain Ubuntu
# container (the reusable workflow's ubuntu-container system): no systemd,
# no xdg-open. The line runs as for a person on Ubuntu; the walk checks each
# page's serve prints its address with no browser to open, and that kempt
# says why it skips a service it can't set up. The pages are opened from a
# browser outside, on the runner, by this script's pages mode.
#
#   WALK_EVIDENCE=<dir> SUBAUD_TOKEN=<token> sh walk/wsl-stand-in.sh   # inside
#   WALK_EVIDENCE=<dir> XDG_STATE_HOME=<home>/.local/state sh walk/wsl-stand-in.sh pages
#   WALK_EVIDENCE=<dir> sh walk/wsl-stand-in.sh collect
#
# See lib.sh for the steps and README.md for how a repo calls a walk.
set -eu
# shellcheck source=/dev/null  # lib.sh, beside this script
. "$(dirname -- "$0")/lib.sh"

person() {
  check_clean_path
  run_setup_line
  check_service_skipped
  check_addresses
  check_kempt
  check_tools
  check_session
}

walk_main "$@"
