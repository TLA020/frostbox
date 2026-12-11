#!/usr/bin/env bash
# Private access to the Pod: SSH tunnel for the UI and the API, a shell, or one command.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

need ssh
HOST=$(read_state host "")
PORT=$(read_state port "")
[ -n "$HOST" ] && [ -n "$PORT" ] ||
  die "no Pod address in state. Run 'make up' first, or set POD_IP and POD_PORT in .env."

SSH_OPTS=(-o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$STATE_DIR/known_hosts"
          -o ServerAliveInterval=20 -o ServerAliveCountMax=3 -o ExitOnForwardFailure=yes
          -i "$SSH_KEY" -p "$PORT")

MODE=${1:-tunnel}
[ "$#" -gt 0 ] && shift

case "$MODE" in
  tunnel)
    LOCAL_PORT=${LOCAL_PORT:-18081}
    printf 'Tunnelling 127.0.0.1:%s -> Pod 127.0.0.1:8080\n' "$LOCAL_PORT"
    printf 'Chat UI  http://127.0.0.1:%s\n' "$LOCAL_PORT"
    printf 'API      http://127.0.0.1:%s/v1\n' "$LOCAL_PORT"
    printf 'Stop with Ctrl-C. Nothing is exposed publicly.\n\n'
    exec ssh "${SSH_OPTS[@]}" -N -L "127.0.0.1:${LOCAL_PORT}:127.0.0.1:8080" "root@$HOST"
    ;;
  shell)
    exec ssh "${SSH_OPTS[@]}" "root@$HOST"
    ;;
  run)
    [ "$#" -gt 0 ] || die "usage: ssh.sh run <command>"
    exec ssh "${SSH_OPTS[@]}" "root@$HOST" "$@" </dev/null
    ;;
  *)
    die "usage: ssh.sh [tunnel|shell|run <command>]"
    ;;
esac
