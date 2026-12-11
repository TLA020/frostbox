#!/usr/bin/env bash
# Throughput test. Runs ON the Pod, so the numbers are not distorted by the tunnel.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

need ssh scp
HOST=$(read_state host ""); PORT=$(read_state port "")
[ -n "$HOST" ] && [ -n "$PORT" ] || die "no Pod address in state. Run 'make up' first."

SAMPLE=${SAMPLE:-400}

scp -q -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$STATE_DIR/known_hosts" \
    -i "$SSH_KEY" -P "$PORT" "$REPO_DIR/scripts/bench.py" "root@$HOST:/workspace/frostbox/bench.py"

# The key stays on the Pod: bench.py reads it from the environment there, so it
# never appears in a command line or in the Pod's process list.
ssh -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$STATE_DIR/known_hosts" \
    -i "$SSH_KEY" -p "$PORT" "root@$HOST" \
    "set -a; . /workspace/frostbox/env; set +a; python3 /workspace/frostbox/bench.py --samples $SAMPLE" \
    </dev/null
