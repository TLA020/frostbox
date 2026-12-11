#!/usr/bin/env bash
# Shared helpers. Sourced by every script in this directory.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE_DIR="$REPO_DIR/state"
POD_NAME="${POD_NAME:-frostbox}"
SSH_KEY="${SSH_KEY:-$HOME/.ssh/id_ed25519}"

# shellcheck source=/dev/null
[ -f "$REPO_DIR/.env" ] && . "$REPO_DIR/.env"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
ok() { printf '  ok   %s\n' "$*"; }
warn() { printf '  warn %s\n' "$*" >&2; }
step() { printf '\n== %s\n' "$*"; }

need() { command -v "$1" >/dev/null 2>&1 || die "$1 is not installed"; }

mkdir -p "$STATE_DIR"

require_key() {
  [ -n "${RUNPOD_API_KEY:-}" ] || die "RUNPOD_API_KEY is empty; copy .env.example to .env and fill it in"
  export RUNPOD_API_KEY
}

# Prints the Pod id for $POD_NAME, or nothing.
pod_id() {
  runpodctl pod list 2>/dev/null |
    jq -r --arg n "$POD_NAME" '.[]? | select(.name == $n) | .id' 2>/dev/null |
    head -n 1
}

# Prints the runtime status for a Pod id, or "MISSING".
pod_status() {
  local id=$1
  [ -n "$id" ] || { printf 'MISSING\n'; return; }
  runpodctl pod get "$id" 2>/dev/null | jq -r '.runtimeStatus // "UNKNOWN"' 2>/dev/null || printf 'UNKNOWN\n'
}

# Resolves "host port" for a running Pod. Fails loudly rather than guessing.
pod_ssh() {
  local id=$1 out host port
  out=$(runpodctl ssh info "$id" 2>/dev/null || true)
  host=$(printf '%s' "$out" | jq -r '.ip // .host // .sshHost // empty' 2>/dev/null || true)
  port=$(printf '%s' "$out" | jq -r '.port // .sshPort // empty' 2>/dev/null || true)
  if [ -z "$host" ] || [ -z "$port" ]; then
    host=$(printf '%s' "$out" | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' | head -n 1 || true)
    port=$(printf '%s' "$out" | grep -oE '\b[0-9]{4,5}\b' | head -n 1 || true)
  fi
  [ -n "$host" ] && [ -n "$port" ] ||
    die "could not read the Pod address. Run 'runpodctl ssh info $id' and put IP and PORT in .env as POD_IP and POD_PORT."
  printf '%s %s\n' "$host" "$port"
}

save_state() { # key value
  local f="$STATE_DIR/$1"
  printf '%s\n' "$2" > "$f"
}

read_state() { # key [default]
  local f="$STATE_DIR/$1"
  if [ -f "$f" ]; then cat "$f"; else printf '%s\n' "${2:-}"; fi
}

clear_state() { rm -f "$STATE_DIR"/pod_id "$STATE_DIR"/host "$STATE_DIR"/port "$STATE_DIR"/started_at "$STATE_DIR"/deadline; }

# Seconds since the Pod was created locally, or 0.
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
