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

# Runpod's catalog only lists GPUs that are available *right now*, and it churns
# by the minute: 'gpu list' can drop A40 and gain 3090 two minutes later. A GPU
# that is not listed fails to create with "There are no longer any instances
# available with the requested specifications", which is literal, not a bug in
# the request. RTX A5000, the old default here, is no longer offered at all.
GPU_ID=${GPU_ID:-"NVIDIA A40"}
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

# Estimate for the confirmation screen. After the Pod exists, `make status`
# shows the real costPerHr from the API.
RATE=${RATE_PER_HOUR:-}
if [ -z "$RATE" ]; then
  # Secure and Community differ by roughly half, so the cloud matters.
  case "$GPU_ID:$CLOUD_TYPE" in
    *A5000*:SECURE)     RATE=0.27 ;;
    *A5000*:COMMUNITY)  RATE=0.16 ;;
    *3090*:SECURE)      RATE=0.50 ;;
    *3090*:COMMUNITY)   RATE=0.22 ;;
    *A6000*:SECURE)     RATE=0.69 ;;
    *A6000*:COMMUNITY)  RATE=0.33 ;;
    *A40*:SECURE)       RATE=0.59 ;;
    *A40*:COMMUNITY)    RATE=0.35 ;;
    *4090*:SECURE)      RATE=0.89 ;;
    *4090*:COMMUNITY)   RATE=0.34 ;;
    *L40S*:SECURE)      RATE=1.09 ;;
    *L40S*:COMMUNITY)   RATE=0.79 ;;
    *)                  RATE=0.50 ;;
  esac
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
  fi
fi

if [ -z "$POD" ]; then
  step "what this will cost"
  cat <<EOF
  gpu        $GPU_ID x$GPU_COUNT on $CLOUD_TYPE
  rate       about \$$RATE per hour
  storage    $storage
  deadline   ${MAX_HOURS}h, enforced by the guard unless GUARD=0
  context    $CTX tokens, profile $PROFILE
EOF
  if [ "$ASSUME_YES" != "1" ]; then
    [ -t 0 ] || die "no terminal to confirm on. Get a human's approval, then run: make up ARGS=--yes"
    printf 'Start this Pod? [y/N] '
    read -r answer
    case "$answer" in
      y|Y|yes|YES) ;;
      *) die "cancelled, nothing created" ;;
    esac
  fi

  step "creating a $GPU_ID on $CLOUD_TYPE"
  vol_args=()
  [ "$VOLUME_GB" -gt 0 ] && vol_args=(--volume-in-gb "$VOLUME_GB")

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
  if [ "$RC" -ne 0 ]; then
    [ -n "$POD" ] || POD=$(jq -r '.id // empty' "$STATE_DIR/create.err" 2>/dev/null || true)
    [ -n "$POD" ] && { save_state pod_id "$POD"; die "create failed but $POD exists; run 'make down' before retrying"; }
    sed 's/^/  /' "$STATE_DIR/create.err" >&2 || true
    die "create failed and left nothing behind"
  fi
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
