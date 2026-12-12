#!/usr/bin/env bash
# Terminate the Pod when the deadline passes, even if nobody is watching.
# up.sh starts this in the background as soon as a Pod exists, so a failed
# install cannot leave something billing.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

DEADLINE=$(read_state deadline "")
[ -n "$DEADLINE" ] || die "no deadline recorded. Run 'make up' first."

LOG="$STATE_DIR/guard.log"
PIDFILE="$STATE_DIR/guard.pid"

# Only one guard. Running 'make up' twice should not start two race-to-terminate
# processes, and the older one already holds the deadline.
if [ -f "$PIDFILE" ]; then
  other=$(cat "$PIDFILE" 2>/dev/null || true)
  if [ -n "$other" ] && kill -0 "$other" 2>/dev/null; then
    ok "guard already running (pid $other), it terminates at $(date -d "@$DEADLINE" '+%H:%M')"
    exit 0
  fi
  rm -f "$PIDFILE"
fi
printf '%s\n' $$ > "$PIDFILE"

cleanup() { rm -f "$PIDFILE"; }
trap cleanup EXIT
trap 'printf "%s interrupted, Pod left running\n" "$(date -Is)" >> "$LOG"; exit 1' INT TERM

printf '%s guarding until %s\n' "$(date -Is)" "$(date -d "@$DEADLINE" -Is)" >> "$LOG"
while :; do
  LEFT=$(( DEADLINE - $(date +%s) ))
  [ "$LEFT" -le 0 ] && break
  sleep $(( LEFT < 60 ? LEFT : 60 ))
done

printf '%s deadline reached, terminating\n' "$(date -Is)" >> "$LOG"
"$REPO_DIR/scripts/down.sh" --terminate >> "$LOG" 2>&1 || true
printf '%s done\n' "$(date -Is)" >> "$LOG"
