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
printf '  gpu        %s\n' "${GPU_ID:-NVIDIA RTX A5000}"
printf '  cloud      %s\n' "${CLOUD_TYPE:-SECURE}"
printf '  context    %s\n' "${CTX:-32768}"
printf '  local port %s\n' "${LOCAL_PORT:-18081}"

[ "$fail" -eq 0 ] || die "fix the items marked warn above"
printf '\nEverything is in place. Next: make up\n'
