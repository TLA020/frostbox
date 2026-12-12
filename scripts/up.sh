#!/usr/bin/env bash
# Create or resume the Pod, install llama.cpp, fetch the model, start serving.
# Idempotent: running it twice reuses the same Pod.
#
# Defaults are chosen so a forgotten Pod costs as little as possible: no
# persistent volume, a hard deadline, and the guard armed at the end.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ASSUME_YES=${ASSUME_YES:-0}
for a in "$@"; do
  case "$a" in
    --yes|-y) ASSUME_YES=1 ;;
    *) die "unknown argument: $a (only --yes is accepted)" ;;
  esac
done

require_key
for t in runpodctl jq ssh scp; do need "$t"; done
. "$REPO_DIR/scripts/gpu.sh"

# GPU choice lives in gpu.sh: a preference list, read from the catalog, polled
# until one of them has stock. GPU_ID still overrides it with a single card.
GPU_COUNT=${GPU_COUNT:-1}
CLOUD_TYPE=${CLOUD_TYPE:-SECURE}
# Two requirements, both hard: glibc >= 2.38 for the prebuilt llama.cpp binaries
# (so Ubuntu 24.04, which has 2.39), and a CMD that keeps running and starts
# sshd. nvidia/cuda:*-runtime-* satisfies the first and fails the second: its
# Cmd is null, so the container prints a banner, exits, and SSH never opens.
# runpod/base runs /start.sh, which installs PUBLIC_KEY and starts sshd.
IMAGE=${IMAGE:-runpod/base:3.1.0-cuda1281-ubuntu2404}
# 6.6 GB image + 33 GB of model + 0.9 GB of binaries is just over 40 GB.
CONTAINER_DISK_GB=${CONTAINER_DISK_GB:-60}
VOLUME_GB=${VOLUME_GB:-0}
CTX=${CTX:-32768}
MTP_DEPTH=${MTP_DEPTH:-2}
PROFILE=${PROFILE:-full}
LLAMA_TAG=${LLAMA_TAG:-b13145}
MAX_HOURS=${MAX_HOURS:-2}
GUARD=${GUARD:-1}
DRAFT=${DRAFT:-0}

case "$VOLUME_GB" in ''|*[!0-9]*) VOLUME_GB=0 ;; esac

if [ "$VOLUME_GB" -gt 0 ]; then
  storage="container ${CONTAINER_DISK_GB} GB + volume ${VOLUME_GB} GB (volume survives 'make stop')"
else
  storage="container ${CONTAINER_DISK_GB} GB, nothing kept after 'make down'"
fi

API_KEY=$(read_state api_key "")
if [ -z "$API_KEY" ]; then
  API_KEY=$(openssl rand -hex 24 2>/dev/null || python3 -c 'import secrets; print(secrets.token_hex(24))')
  save_state api_key "$API_KEY"
fi

step "looking for an existing Pod named $POD_NAME"
POD=$(resolve_pod)
if [ -n "$POD" ]; then
  STATUS=$(pod_status "$POD")
  if [ "$STATUS" = "MISSING" ]; then
    warn "state points at $POD, which no longer exists; forgetting it"
    clear_state
    POD=""
  else
    ok "found $POD ($STATUS)"
    case "$STATUS" in
      running|initializing) ;;
      stopped)
        # Without this, 'make up' after 'make stop' waited for a Pod that was
        # never going to start by itself.
        step "starting $POD"
        runpodctl pod start "$POD" >/dev/null || die "could not start $POD"
        ;;
      error)
        die "$POD is in the error state; run 'make down' and then 'make up'"
        ;;
      *)
        warn "unexpected state $STATUS; trying to start it"
        runpodctl pod start "$POD" >/dev/null || die "could not start $POD"
        ;;
    esac
  fi
fi

if [ -z "$POD" ]; then
  step "reading the GPU catalog"
  gpu_plan "$(gpu_catalog)"
  ok "$(printf '%s' "$GPU_PLAN_IDS" | grep -c .) usable candidate(s) on $CLOUD_TYPE"

  step "what this will cost"
  if [ -n "${GPU_ID:-}" ]; then
    printf '  gpu        only this card, because GPU_ID is set:\n'
  else
    printf '  gpu        one of these, the cheapest one with stock wins:\n'
  fi
  printf '%s' "$GPU_PLAN_TABLE"
  if [ -n "$GPU_PLAN_SKIPPED" ]; then
    printf '  skipped\n'
    printf '%s' "$GPU_PLAN_SKIPPED"
  fi
  cat <<EOF
  ceiling    \$$(gpu_money "$GPU_PLAN_MAX") per hour x$GPU_COUNT on $CLOUD_TYPE: the most this can cost
  storage    $storage
  deadline   ${MAX_HOURS}h, enforced by the guard unless GUARD=0
  context    $CTX tokens, profile $PROFILE
  stock      wait up to ${GPU_WAIT_MINUTES}m for one of them, checking every ${GPU_POLL_SECONDS}s
EOF
  if [ "$ASSUME_YES" != "1" ]; then
    [ -t 0 ] || die "no terminal to confirm on. Get a human's approval, then run: make up ARGS=--yes"
    printf 'Start a Pod on these terms? [y/N] '
    read -r answer
    case "$answer" in
      y|Y|yes|YES) ;;
      *) die "cancelled, nothing created" ;;
    esac
  fi

  vol_args=()
  [ "$VOLUME_GB" -gt 0 ] && vol_args=(--volume-in-gb "$VOLUME_GB")
  # One budget covers waiting for stock and retrying a create that lost the race.
  WAIT_UNTIL=$(( $(date +%s) + GPU_WAIT_MINUTES * 60 ))

  while :; do
    step "looking for stock"
    PICK=$(gpu_wait_for_stock "$WAIT_UNTIL") ||
      die "nothing from your list came into stock within ${GPU_WAIT_MINUTES}m. Nothing was created. Run 'make gpus' to see what is available, widen GPU_PREFERENCE, or raise GPU_WAIT_MINUTES."
    IFS=$'\t' read -r GPU_ID RATE GPU_MEM GPU_STOCK <<<"$PICK"
    # The human approved a list and a ceiling, not one card, and prices can move
    # while we wait. Nothing is created above the price that was on screen.
    [ "$(awk -v a="$RATE" -v b="$GPU_PLAN_MAX" 'BEGIN{print (a<=b)?1:0}')" = "1" ] ||
      die "$GPU_ID is now \$$(gpu_money "$RATE")/h, over the \$$(gpu_money "$GPU_PLAN_MAX")/h you approved. Nothing created; run 'make up' again to see current prices."
    ok "$GPU_ID, $GPU_MEM GB, \$$(gpu_money "$RATE")/h, stock $GPU_STOCK"

    step "creating a $GPU_ID on $CLOUD_TYPE"
    # A failed --wait leaves a billable Pod behind, so the id is recovered from
    # both the error object and a fresh list before anything else can go wrong.
    set +e
    runpodctl pod create \
      --name "$POD_NAME" \
      --image "$IMAGE" \
      --gpu-id "$GPU_ID" \
      --gpu-count "$GPU_COUNT" \
      --cloud-type "$CLOUD_TYPE" \
      --container-disk-in-gb "$CONTAINER_DISK_GB" \
      ${vol_args[@]+"${vol_args[@]}"} \
      --ports "22/tcp" \
      --ssh \
      --wait-for running \
      --wait-timeout 20m >/dev/null 2>"$STATE_DIR/create.err"
    RC=$?
    set -e
    POD=$(pod_id)
    [ "$RC" -eq 0 ] && break

    [ -n "$POD" ] || POD=$(jq -r '.id // empty' "$STATE_DIR/create.err" 2>/dev/null || true)
    [ -n "$POD" ] && { save_state pod_id "$POD"; die "create failed but $POD exists; run 'make down' before retrying"; }
    # Stock can disappear between the catalog read and the create. That is the
    # one error worth retrying: go back to polling with the time that is left.
    if grep -qi 'no longer any instances available' "$STATE_DIR/create.err" 2>/dev/null; then
      LEFT=$(( WAIT_UNTIL - $(date +%s) ))
      [ "$LEFT" -gt 0 ] ||
        die "$GPU_ID lost its stock at the create and the ${GPU_WAIT_MINUTES}m wait is used up. Nothing was created."
      warn "$GPU_ID lost its stock between the catalog and the create; waiting $(gpu_left "$(( LEFT < GPU_POLL_SECONDS ? LEFT : GPU_POLL_SECONDS ))") and looking again"
      # Without this pause the catalog still says "in stock" and we would hammer
      # create in a tight loop.
      sleep "$(( LEFT < GPU_POLL_SECONDS ? LEFT : GPU_POLL_SECONDS ))"
      continue
    fi
    sed 's/^/  /' "$STATE_DIR/create.err" >&2 || true
    die "create failed and left nothing behind"
  done
  [ -n "$POD" ] || die "the Pod was created but does not appear in 'runpodctl pod list --all'"
  ok "created $POD"
fi
save_state pod_id "$POD"

# Arm the deadline and the guard the moment a Pod exists. Everything after this
# point can fail; if it does, the Pod still gets terminated on schedule instead
# of billing until someone notices.
NOW=$(date +%s)
save_state started_at "$NOW"
save_state deadline "$(( NOW + MAX_HOURS * 3600 ))"
save_state volume_gb "$VOLUME_GB"
save_state container_disk_gb "$CONTAINER_DISK_GB"
if [ "$GUARD" = "1" ]; then
  setsid nohup "$REPO_DIR/scripts/guard.sh" >/dev/null 2>&1 </dev/null &
  ok "guard armed: terminated at $(date -d "@$(( NOW + MAX_HOURS * 3600 ))" '+%H:%M') even if the rest fails"
fi

step "waiting for the container"
STATUS=""
for _ in $(seq 1 120); do
  STATUS=$(pod_status "$POD")
  [ "$STATUS" = "running" ] && break
  [ "$STATUS" = "error" ] && die "Pod $POD entered the error state; see 'runpodctl pod logs $POD'"
  sleep 5
done
[ "$STATUS" = "running" ] || die "Pod $POD did not reach running (last status: $STATUS)"
ok "running"

step "waiting for SSH to open"
# 'running' only means the container reports telemetry; SSH can lag behind.
POD_IP=""; POD_PORT=""
for _ in $(seq 1 60); do
  OUT=$(pod_ssh_raw "$POD" 2>/dev/null || true)
  if [ -n "$OUT" ]; then read -r POD_IP POD_PORT <<<"$OUT"; break; fi
  sleep 5
done
[ -n "$POD_IP" ] && [ -n "$POD_PORT" ] ||
  die "no SSH address for $POD after 5 minutes. Check 'runpodctl ssh info $POD'."
save_state host "$POD_IP"; save_state port "$POD_PORT"
ok "$POD_IP:$POD_PORT"

SSH_OPTS=(-o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$STATE_DIR/known_hosts"
          -o ConnectTimeout=15 -o ServerAliveInterval=20 -i "$SSH_KEY" -p "$POD_PORT")
RSH() { ssh "${SSH_OPTS[@]}" "root@$POD_IP" "$@" </dev/null; }
SCP() { scp -q -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$STATE_DIR/known_hosts" \
              -i "$SSH_KEY" -P "$POD_PORT" "$@"; }

step "copying the installer to the Pod"
RSH 'mkdir -p /workspace/frostbox/scripts'
SCP "$REPO_DIR"/scripts/bootstrap.sh "$REPO_DIR"/scripts/serve.sh \
    "$REPO_DIR"/scripts/bench.py "root@$POD_IP:/workspace/frostbox/scripts/"
RSH 'chmod +x /workspace/frostbox/scripts/*.sh'

step "writing the Pod configuration"
cat > "$STATE_DIR/remote.env" <<EOF
CTX=$CTX
MTP_DEPTH=$MTP_DEPTH
DRAFT=$DRAFT
PROFILE=$PROFILE
LLAMA_TAG=$LLAMA_TAG
API_KEY=$API_KEY
HF_TOKEN=${HF_TOKEN:-}
EOF
chmod 600 "$STATE_DIR/remote.env"
SCP "$STATE_DIR/remote.env" "root@$POD_IP:/workspace/frostbox/env"
RSH 'chmod 600 /workspace/frostbox/env'
ok "installed at /workspace/frostbox"

step "installing and starting the server (this is the long part)"
RSH 'cd /workspace/frostbox && if curl -sf -o /dev/null http://127.0.0.1:8080/health; then echo already-serving; else setsid bash scripts/bootstrap.sh > bootstrap.log 2>&1 < /dev/null & echo started; fi'

step "waiting for the server"
for i in $(seq 1 300); do
  if RSH 'curl -sf -o /dev/null http://127.0.0.1:8080/health' 2>/dev/null; then break; fi
  if [ "$i" -eq 300 ]; then
    RSH 'tail -n 40 /workspace/frostbox/bootstrap.log; tail -n 40 /workspace/frostbox/serve.log' || true
    die "the server did not become healthy; see 'make logs'"
  fi
  sleep 5
done
ok "healthy"

# On the resume path no card was chosen here, so ask the API what it has.
[ -n "${GPU_ID:-}" ] ||
  GPU_ID=$(pod_get_json "$POD" | jq -r '.gpuId // "unknown"' 2>/dev/null || printf 'unknown')

cat <<EOF

Pod      $POD
GPU      $GPU_ID ($CLOUD_TYPE)
Context  $CTX tokens
Profile  $PROFILE
Storage  $storage
Deadline $(date -d "@$(( NOW + MAX_HOURS * 3600 ))" '+%H:%M') (${MAX_HOURS}h)

Next:
  make ui            # chat UI on http://127.0.0.1:${LOCAL_PORT:-18081}
  make bench         # tokens per second
  make down          # terminate, stop paying
EOF
