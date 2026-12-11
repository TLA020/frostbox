#!/usr/bin/env bash
# What is running, what did it cost so far, how long is left.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

require_key
need runpodctl

POD=$(read_state pod_id "")
[ -n "$POD" ] || POD=$(pod_id)

if [ -z "$POD" ]; then
  printf 'No Pod named %s. Nothing to pay for.\n' "$POD_NAME"
  exit 0
fi

STATUS=$(pod_status "$POD")
GPU=$(runpodctl pod get "$POD" 2>/dev/null | jq -r '.machine.gpuTypeId // .gpuTypeId // "unknown"' 2>/dev/null || echo unknown)
printf 'pod      %s\nstatus   %s\ngpu      %s\n' "$POD" "$STATUS" "$GPU"

if [ "$STATUS" = "RUNNING" ] || [ "$STATUS" = "running" ]; then
  ELAPSED=$(elapsed_seconds)
  RATE=${RATE_PER_HOUR:-0.27}
  printf 'uptime   %s\n' "$(human_duration "$ELAPSED")"
  printf 'spend    about $%s so far at $%s/h\n' "$(awk -v e="$ELAPSED" -v r="$RATE" 'BEGIN{printf "%.2f", e/3600*r}')" "$RATE"
  DEADLINE=$(read_state deadline "")
  if [ -n "$DEADLINE" ]; then
    LEFT=$(( DEADLINE - $(date +%s) ))
    if [ "$LEFT" -le 0 ]; then
      printf 'deadline passed %s ago. Run: make down\n' "$(human_duration $(( -LEFT )))"
    else
      printf 'left     %s until the deadline\n' "$(human_duration "$LEFT")"
    fi
  else
    printf 'deadline none set. Run: make guard MAX_HOURS=2\n'
  fi
  HOST=$(read_state host ""); PORT=$(read_state port "")
  if [ -n "$HOST" ] && [ -n "$PORT" ]; then
    printf 'address  %s:%s\n' "$HOST" "$PORT"
    if ssh -o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=no \
           -o UserKnownHostsFile="$STATE_DIR/known_hosts" -i "$SSH_KEY" -p "$PORT" \
           "root@$HOST" 'curl -sf -o /dev/null http://127.0.0.1:8080/health' </dev/null 2>/dev/null; then
      printf 'server   healthy\n'
    else
      printf 'server   not answering (make logs)\n'
    fi
  fi
else
  printf 'The meter is off. Disk is still billed at roughly $0.20/GB/month.\n'
fi
