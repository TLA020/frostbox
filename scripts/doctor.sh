#!/usr/bin/env bash
# Checks everything the other scripts assume. Read-only: creates nothing and spends nothing.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fail=0
check() { # label command...
  local label=$1; shift
  if "$@" >/dev/null 2>&1; then ok "$label"; else warn "missing: $label"; fail=1; fi
}

step "tools"
check "runpodctl" command -v runpodctl
check "ssh" command -v ssh
check "scp" command -v scp
check "curl" command -v curl
check "jq" command -v jq
check "python3" command -v python3
check "make" command -v make

step "credentials"
if [ -n "${RUNPOD_API_KEY:-}" ]; then
  ok "RUNPOD_API_KEY is set (${#RUNPOD_API_KEY} characters)"
else
  warn "RUNPOD_API_KEY is empty; copy .env.example to .env"
  fail=1
fi

step "ssh key"
if [ -f "$SSH_KEY" ]; then
  ok "private key $SSH_KEY"
  # The file existing is not enough: Runpod has to know the public half, or no
  # Pod will accept it. This is the check the README used to promise.
  if runpodctl ssh list-keys 2>/dev/null | grep -qF "$(cut -d' ' -f2 "$SSH_KEY.pub" 2>/dev/null)"; then
    ok "registered with Runpod"
  else
    warn "not registered: runpodctl ssh add-key --key-file $SSH_KEY.pub"
    fail=1
  fi
else
  warn "no private key at $SSH_KEY; set SSH_KEY in .env"
  fail=1
fi

step "runpod account"
# Tests the permission the scripts actually use: list Pods. `runpodctl user`
# needs a different scope, so it is not a valid check for this repo.
if [ -z "${RUNPOD_API_KEY:-}" ]; then
  warn "no key to test"
  fail=1
elif runpodctl pod list --all --output json >/dev/null 2>&1; then
  ok "the API key can read Pods"
else
  warn "the key cannot list Pods; it needs Pods Read (and Write to start or stop one)"
  fail=1
fi

step "settings"
printf '  cloud      %s\n' "${CLOUD_TYPE:-SECURE}"
printf '  context    %s\n' "${CTX:-32768}"
printf '  local port %s\n' "${LOCAL_PORT:-18081}"

# Read-only, and the most useful thing to see before renting: which of the cards
# you are willing to pay for have stock this minute.
if [ -n "${RUNPOD_API_KEY:-}" ] && command -v runpodctl >/dev/null 2>&1; then
  . "$REPO_DIR/scripts/gpu.sh"
  step "gpu candidates"
  if [ -n "${GPU_ID:-}" ]; then
    printf '  GPU_ID is set, so only this card is considered:\n'
  else
    printf '  from GPU_PREFERENCE, cheapest with stock wins:\n'
  fi
  if CATALOG=$(gpu_catalog 2>/dev/null); then
    gpu_plan "$CATALOG"
    printf '%s' "$GPU_PLAN_TABLE"
    [ -n "$GPU_PLAN_SKIPPED" ] && printf '%s' "$GPU_PLAN_SKIPPED"
    printf '  at most $%s per hour; waits up to %sm, polling every %ss\n' \
      "$(gpu_money "$GPU_PLAN_MAX")" "$GPU_WAIT_MINUTES" "$GPU_POLL_SECONDS"
    if [ -n "$(gpu_pick "$CATALOG")" ]; then
      ok "at least one of them has stock now"
    else
      warn "none of them has stock right now; 'make up' would wait for one"
    fi
  else
    warn "could not read the GPU catalog"
    fail=1
  fi
fi

[ "$fail" -eq 0 ] || die "fix the items marked warn above"
printf '\nEverything is in place. Next: make up\n'
