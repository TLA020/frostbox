#!/usr/bin/env bash
# Stop the meter. Default is --stop (keeps the disk for the next session).
# --terminate deletes the Pod and its volume: the model has to be downloaded again.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

require_key
need runpodctl

MODE=stop
for a in "$@"; do
  case "$a" in
    --stop) MODE=stop ;;
    --terminate|--destroy) MODE=terminate ;;
    *) die "unknown argument: $a (use --stop or --terminate)" ;;
  esac
done

POD=$(read_state pod_id "")
[ -n "$POD" ] || POD=$(pod_id)
if [ -z "$POD" ]; then
  ok "no Pod named $POD_NAME is running"
  clear_state
  exit 0
fi

if [ "$MODE" = terminate ]; then
  step "terminating $POD"
  runpodctl pod remove "$POD" >/dev/null 2>&1 || warn "the API refused the remove; try 'runpodctl pod remove $POD' by hand"
  clear_state
  ok "gone, and so is the disk"
else
  step "stopping $POD"
  runpodctl pod stop "$POD" >/dev/null 2>&1 || warn "the API refused the stop; the Pod may still be running"
  ok "stopped. Disk kept; 'make up' resumes."
fi
