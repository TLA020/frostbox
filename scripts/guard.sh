#!/usr/bin/env bash
# Terminate the Pod when the deadline passes, even if nobody is watching.
# Run this in its own terminal, under tmux, or as a systemd user service.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

DEADLINE=$(read_state deadline "")
[ -n "$DEADLINE" ] || die "no deadline recorded. Run 'make up' first, or pass MAX_HOURS to it."

LOG="$STATE_DIR/guard.log"
trap 'printf "%s guard stopped, Pod left running\n" "$(date -Is)" >> "$LOG"' EXIT

printf '%s guarding until %s\n' "$(date -Is)" "$(date -d "@$DEADLINE" -Is)" >> "$LOG"
while :; do
  LEFT=$(( DEADLINE - $(date +%s) ))
  [ "$LEFT" -le 0 ] && break
  sleep $(( LEFT < 60 ? LEFT : 60 ))
done

printf '%s deadline reached, terminating\n' "$(date -Is)" >> "$LOG"
"$REPO_DIR/scripts/down.sh" --terminate >> "$LOG" 2>&1 || true
trap - EXIT
printf '%s done\n' "$(date -Is)" >> "$LOG"
