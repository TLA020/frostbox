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

POD=$(resolve_pod)
if [ -z "$POD" ]; then
  ok "no Pod named $POD_NAME exists; nothing is billing"
  clear_state
  exit 0
fi

if [ "$MODE" = terminate ]; then
  step "terminating $POD"
  # 'pod delete' is the current verb; 'pod remove' only exists in the legacy
  # word order. Failing here must be loud: a silent miss keeps billing.
  runpodctl pod delete "$POD" || die "could not delete $POD; it is still billing. Retry or use the console."
  for _ in $(seq 1 24); do
    [ -z "$(pod_id)" ] && break
    sleep 2
  done
  [ -z "$(pod_id)" ] || die "$POD still appears in 'pod list --all'; check the console"
  clear_state
  ok "gone, and so is the disk"
else
  step "stopping $POD"
  runpodctl pod stop "$POD" || die "could not stop $POD; it is still billing"
  DISK=$(read_state container_disk_gb "50")
  VOL=$(read_state volume_gb "0")
  if [ "${VOL:-0}" -gt 0 ]; then
    VOLC=$(awk -v g="$VOL" 'BEGIN{printf "%.0f", g*0.20}')
    DISKC=$(awk -v g="$DISK" 'BEGIN{printf "%.0f", g*0.10}')
    ok "stopped. Volume of ${VOL} GB kept."
    warn "still billed: about \$${VOLC}/month for the volume and \$${DISKC}/month for the ${DISK} GB container disk."
  else
    ok "stopped, but nothing here is worth keeping without a volume."
    warn "the container disk (${DISK} GB) is still billed, about \$$(awk -v g="$DISK" 'BEGIN{printf "%.0f", g*0.10}')/month."
    warn "re-downloading takes about 4 minutes, so 'make down' is usually cheaper."
  fi
fi
