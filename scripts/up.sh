#!/usr/bin/env bash
# Create or resume the Pod, install llama.cpp, fetch the model, start serving.
# Idempotent: running it twice reuses the same Pod.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

require_key
for t in runpodctl jq ssh scp; do need "$t"; done

GPU_ID=${GPU_ID:-"NVIDIA RTX A5000"}
GPU_COUNT=${GPU_COUNT:-1}
CLOUD_TYPE=${CLOUD_TYPE:-SECURE}
CONTAINER_DISK_GB=${CONTAINER_DISK_GB:-40}
VOLUME_GB=${VOLUME_GB:-60}
CTX=${CTX:-32768}
MTP_DEPTH=${MTP_DEPTH:-2}
PROFILE=${PROFILE:-full}
LLAMA_TAG=${LLAMA_TAG:-b13145}
MAX_HOURS=${MAX_HOURS:-4}
IMAGE=${IMAGE:-"runpod/pytorch:2.8.0-py3.11-cuda12.8.1-cudnn-devel-ubuntu22.04"}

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
    if [ "$STATUS" != "running" ] && [ "$STATUS" != "initializing" ]; then
      step "starting $POD"
      runpodctl pod start "$POD" >/dev/null || die "could not start $POD"
    fi
  fi
fi
if [ -z "$POD" ]; then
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
    --volume-in-gb "$VOLUME_GB" \
    --ports "22/tcp" \
    --ssh \
    --wait-for running \
    --wait-timeout 20m >/dev/null 2>"$STATE_DIR/create.err"
  RC=$?
  set -e
  POD=$(pod_id)
  if [ "$RC" -ne 0 ]; then
    # The error object carries the id when --wait timed out, so a half-made Pod
    # is never left without a handle.
    [ -n "$POD" ] || POD=$(jq -r '.id // empty' "$STATE_DIR/create.err" 2>/dev/null || true)
    [ -n "$POD" ] && { save_state pod_id "$POD"; die "create failed but $POD exists; run 'make down' before retrying"; }
    sed 's/^/  /' "$STATE_DIR/create.err" >&2 || true
    die "create failed and left nothing behind"
  fi
  [ -n "$POD" ] || die "the Pod was created but does not appear in 'runpodctl pod list --all'"
  ok "created $POD"
fi
save_state pod_id "$POD"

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

step "reading the Pod address"
read -r POD_IP POD_PORT <<<"$(pod_ssh "$POD")"
[ -n "$POD_IP" ] && [ -n "$POD_PORT" ] || die "incomplete address for $POD"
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
PROFILE=$PROFILE
LLAMA_TAG=$LLAMA_TAG
API_KEY=$API_KEY
HF_TOKEN=${HF_TOKEN:-}
EOF
SCP "$STATE_DIR/remote.env" "root@$POD_IP:/workspace/frostbox/env"
ok "installed at /workspace/frostbox"

step "installing and starting the server (this is the long part)"
RSH 'cd /workspace/frostbox && if curl -sf -o /dev/null http://127.0.0.1:8080/health; then echo already-serving; else setsid bash scripts/bootstrap.sh > bootstrap.log 2>&1 < /dev/null & echo started; fi'

step "waiting for the server"
for i in $(seq 1 240); do
  if RSH 'curl -sf -o /dev/null http://127.0.0.1:8080/health' 2>/dev/null; then break; fi
  if [ "$i" -eq 240 ]; then
    RSH 'tail -n 40 /workspace/frostbox/bootstrap.log; tail -n 40 /workspace/frostbox/serve.log' || true
    die "the server did not become healthy; see 'make logs'"
  fi
  sleep 5
done
ok "healthy"

NOW=$(date +%s)
save_state started_at "$NOW"
save_state deadline "$(( NOW + MAX_HOURS * 3600 ))"

cat <<EOF

Pod      $POD
GPU      $GPU_ID ($CLOUD_TYPE)
Context  $CTX tokens
Profile  $PROFILE
Deadline $(date -d "@$(( NOW + MAX_HOURS * 3600 ))" '+%H:%M') (${MAX_HOURS}h)

Next:
  make ui            # chat UI on http://127.0.0.1:${LOCAL_PORT:-18081}
  make bench         # tokens per second
  make down          # terminate, stop paying
EOF
