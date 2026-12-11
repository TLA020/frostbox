#!/usr/bin/env bash
# Shared helpers. Sourced by every script in this directory.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE_DIR="$REPO_DIR/state"

# Load .env without overriding anything the caller already set, so that
# `MAX_HOURS=2 make up` works the way AGENTS.md says it does. This runs before
# the defaults below, or a default would beat the value in .env.
if [ -f "$REPO_DIR/.env" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key=${line%%=*}
    eval "[ -n \"\${$key:-}\" ]" && continue
    # shellcheck disable=SC2086
    eval "export $key=${line#*=}"
  done < "$REPO_DIR/.env"
fi

POD_NAME="${POD_NAME:-frostbox}"
SSH_KEY="${SSH_KEY:-$HOME/.ssh/id_ed25519}"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
ok() { printf '  ok   %s\n' "$*"; }
warn() { printf '  warn %s\n' "$*" >&2; }
step() { printf '\n== %s\n' "$*"; }

need() {
  local t bad=0
  for t in "$@"; do
    command -v "$t" >/dev/null 2>&1 || { warn "$t is not installed"; bad=1; }
  done
  [ "$bad" -eq 0 ] || die "install the tools listed above"
}

mkdir -p "$STATE_DIR"

require_key() {
  [ -n "${RUNPOD_API_KEY:-}" ] || die "RUNPOD_API_KEY is empty; copy .env.example to .env and fill it in"
  export RUNPOD_API_KEY
}

# Fails loudly if the CLI is unreachable or returns something that is not a list.
pod_list_json() {
  local out
  out=$(runpodctl pod list --all --output json) ||
    die "cannot reach the Runpod API (runpodctl pod list failed)"
  printf '%s' "$out" | jq -e 'type == "array"' >/dev/null 2>&1 ||
    die "unexpected output from 'runpodctl pod list'; expected a JSON array"
  printf '%s' "$out"
}

# Everything the API knows about our Pod, or nothing.
# The list call must fail loudly: a swallowed error here used to make a missing
# Pod look like no Pod, which both duplicated Pods and skipped teardown.
pod_json() {
  local j name=$POD_NAME
  j=$(pod_list_json) || exit 1
  printf '%s' "$j" | jq -c --arg n "$name" 'map(select(.name == $n)) | .[0] // empty'
}

pod_id() { pod_json | jq -r '.id // empty'; }

# Everything the API knows about one Pod, by id.
#
# Use this, not pod_json, for anything that reads runtimeStatus or uptimeSeconds:
# 'pod list --all' keeps reporting runtimeStatus "initializing" and
# uptimeSeconds null long after the container is up and serving, while
# 'pod get <id>' reflects reality. Same lag as 'ssh info'.
pod_get_json() {
  local id=${1:-}
  [ -n "$id" ] || return 1
  runpodctl pod get "$id" --output json 2>/dev/null || return 1
}

# runtimeStatus for an id, or MISSING / ERROR.
pod_status() {
  local id=${1:-}
  if [ -z "$id" ]; then printf 'MISSING\n'; return; fi
  runpodctl pod get "$id" --output json 2>/dev/null | jq -r '.runtimeStatus // "unknown"' ||
    printf 'MISSING\n'
}

# Prints "host port", or returns 1 when the Pod has no SSH endpoint yet.
#
# Source of truth is `pod get`: as soon as the container reports, it carries
# .ssh.ip and .ssh.port. `runpodctl ssh info` lags behind and can answer
# "no container reported yet" while the Pod is already up and reachable.
pod_ssh_raw() {
  local id=$1 out host port
  out=$(runpodctl pod get "$id" 2>/dev/null) || return 1
  host=$(printf '%s' "$out" | jq -r '.ssh.ip // empty' 2>/dev/null || true)
  port=$(printf '%s' "$out" | jq -r '.ssh.port // empty' 2>/dev/null || true)

  if [ -z "$host" ] || [ -z "$port" ]; then
    out=$(runpodctl ssh info "$id" 2>/dev/null || true)
    host=$(printf '%s' "$out" | jq -r '.ip // .host // .sshHost // empty' 2>/dev/null || true)
    port=$(printf '%s' "$out" | jq -r '.port // .sshPort // empty' 2>/dev/null || true)
  fi
  if [ -z "$host" ] || [ -z "$port" ]; then
    host=$(printf '%s' "$out" | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' | head -n 1 || true)
    port=$(printf '%s' "$out" | grep -oE '\b[0-9]{4,5}\b' | head -n 1 || true)
  fi
  [ -n "$host" ] && [ -n "$port" ] || return 1
  printf '%s %s\n' "$host" "$port"
}

pod_ssh() {
  pod_ssh_raw "$1" ||
    die "no SSH address for $1 yet. Run 'runpodctl ssh info $1' and set POD_IP / POD_PORT in .env."
}

save_state() { printf '%s\n' "$2" > "$STATE_DIR/$1"; }

read_state() {
  local f="$STATE_DIR/$1"
  if [ -f "$f" ]; then cat "$f"; else printf '%s\n' "${2:-}"; fi
}

clear_state() {
  rm -f "$STATE_DIR"/pod_id "$STATE_DIR"/host "$STATE_DIR"/port \
        "$STATE_DIR"/started_at "$STATE_DIR"/deadline "$STATE_DIR"/remote.env
}

# The Pod id: local state first, then the API by name. Stops a stopped Pod from
# being mistaken for a missing one.
resolve_pod() {
  local id
  id=$(read_state pod_id "")
  if [ -n "$id" ]; then printf '%s\n' "$id"; return; fi
  pod_id
}

elapsed_seconds() {
  local started
  started=$(read_state started_at "")
  [ -n "$started" ] || { printf '0\n'; return; }
  printf '%s\n' $(( $(date +%s) - started ))
}

human_duration() {
  local s=${1:-0}
  printf '%dh%02dm\n' $(( s / 3600 )) $(( (s % 3600) / 60 ))
}
