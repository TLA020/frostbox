#!/usr/bin/env bash
# What is running, what it costs, how long is left.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

require_key
need runpodctl

POD=$(resolve_pod)
if [ -z "$POD" ]; then
  printf 'No Pod named %s. Nothing is billing.\n' "$POD_NAME"
  exit 0
fi

# 'pod get' is the only call with a truthful runtimeStatus and uptime; fall back
# to the list only if it fails, so a dead API still prints something.
META=$(pod_get_json "$POD" || true)
[ -n "$META" ] || META=$(pod_json)
STATUS=$(printf '%s' "$META" | jq -r '.runtimeStatus // "unknown"')
RATE=$(printf '%s' "$META" | jq -r '.costPerHr // empty')
# 'pod list' reports the GPU as .gpuId; .gpuTypeId exists but is always null, so
# putting it first made this print .imageName under a "gpu" label.
GPU=$(printf '%s' "$META" | jq -r '.gpuId // .gpuTypeId // .machine.gpuTypeId // "unknown"')
UPTIME=$(printf '%s' "$META" | jq -r '.uptimeSeconds // empty')

printf 'pod      %s\nstatus   %s\ngpu      %s\n' "$POD" "$STATUS" "$GPU"

case "$STATUS" in
  running)
    if [ -n "$UPTIME" ]; then
      printf 'uptime   %s\n' "$(human_duration "$UPTIME")"
    else
      printf 'uptime   %s (since this session)\n' "$(human_duration "$(elapsed_seconds)")"
    fi
    if [ -n "$RATE" ] && [ "$RATE" != "null" ]; then
      SECS=${UPTIME:-$(elapsed_seconds)}
      printf 'spend    about $%s so far at $%s/h\n' \
        "$(awk -v e="$SECS" -v r="$RATE" 'BEGIN{printf "%.2f", e/3600*r}')" "$RATE"
    fi
    DEADLINE=$(read_state deadline "")
    if [ -n "$DEADLINE" ]; then
      LEFT=$(( DEADLINE - $(date +%s) ))
      if [ "$LEFT" -le 0 ]; then
        printf 'deadline passed %s ago. Run: make down\n' "$(human_duration $(( -LEFT )))"
      else
        printf 'left     %s until the deadline\n' "$(human_duration "$LEFT")"
      fi
    else
      printf 'deadline none recorded in this checkout. Set one with MAX_HOURS on the next up.\n'
    fi
    HOST=$(read_state host ""); PORT=$(read_state port "")
    if [ -n "$HOST" ] && [ -n "$PORT" ]; then
      if ssh -o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
             -o UserKnownHostsFile="$STATE_DIR/known_hosts" -i "$SSH_KEY" -p "$PORT" \
             "root@$HOST" 'curl -sf -o /dev/null http://127.0.0.1:8080/health' </dev/null 2>/dev/null; then
        printf 'server   healthy\n'
      else
        printf 'server   not answering (make logs)\n'
      fi
    fi
    ;;
  stopped)
    DISK=$(read_state container_disk_gb "50")
    VOL=$(read_state volume_gb "0")
    printf 'The meter is off, but storage is still billed:\n'
    printf '  container %s GB  about $%s/month\n' "$DISK" "$(awk -v g="$DISK" 'BEGIN{printf "%.0f", g*0.10}')"
    if [ "${VOL:-0}" -gt 0 ]; then
      printf '  volume    %s GB  about $%s/month\n' "$VOL" "$(awk -v g="$VOL" 'BEGIN{printf "%.0f", g*0.20}')"
    else
      printf '  no volume. Re-downloading costs a few minutes, not dollars.\n'
    fi
    ;;
  initializing)
    printf 'Still starting. Nothing to check yet; poll again in a minute.\n'
    ;;
  *)
    printf 'Unexpected state. Check the console before assuming nothing is billed.\n'
    ;;
esac
