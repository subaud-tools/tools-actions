#!/usr/bin/env bash
# Prints the Go version a go.mod asks for: the newest stable patch of its `go`
# line's minor (go 1.26.4 gives 1.26.12 once that is out), so a repo never
# falls behind on Go's fixes. A `toolchain` line is used exactly as written:
# it is how a repo holds one version.
#
# Usage: newest.sh [go.mod]     (stdout: the bare version, like 1.26.12)
# When the version list can't be read it fails and prints no version.
#
# Env: GO_DL_JSON (default https://go.dev/dl/?mode=json&include=all),
#      GO_DL_RETRIES (default 3),
#      GO_NEWEST_CACHE: a folder to keep each answer in, and to take the last
#      one from when the list can't be read. For local runs offline; CI and
#      releases leave it unset.
set -euo pipefail
die() { echo "::error::setup-go: $*" >&2; exit 1; }
mod="${1:-go.mod}"
[ -f "$mod" ] || die "no $mod"

held="$(awk '$1=="toolchain"{sub(/^go/,"",$2); print $2; exit}' "$mod")"
if [ -n "$held" ]; then printf '%s\n' "$held"; exit 0; fi

line="$(awk '$1=="go"{print $2; exit}' "$mod")"
[ -n "$line" ] || die "$mod has no go line"
minor="$(printf '%s' "$line" | grep -oE '^[0-9]+\.[0-9]+' || true)"
[ -n "$minor" ] || die "$mod: can't read the go line '$line'"

url="${GO_DL_JSON:-https://go.dev/dl/?mode=json&include=all}"
# A transfer that fails halfway leaves part of the list: never read that.
# -S: curl's own error lands in the log beside ours.
list="$(curl -fsSL --retry "${GO_DL_RETRIES:-3}" --retry-all-errors --connect-timeout 5 --max-time 60 "$url")" || list=""
newest="$(printf '%s' "$list" | grep -oE "\"go${minor//./\\.}\.[0-9]+\"" | tr -d '"' | sed 's/^go//' | sort -t. -k3,3n | tail -1 || true)"

if [ -n "$newest" ]; then
  if [ -n "${GO_NEWEST_CACHE:-}" ]; then mkdir -p "$GO_NEWEST_CACHE"; printf '%s\n' "$newest" > "$GO_NEWEST_CACHE/$minor"; fi
elif [ -n "${GO_NEWEST_CACHE:-}" ] && [ -f "$GO_NEWEST_CACHE/$minor" ]; then
  newest="$(cat "$GO_NEWEST_CACHE/$minor")"
  echo "setup-go: $url can't be read; using the last known Go $minor, $newest" >&2
elif [ -z "$list" ]; then
  die "can't read Go's version list at $url, so the newest Go $minor is unknown"
else
  die "Go's version list at $url names no stable Go $minor"
fi
printf '%s\n' "$newest"
