#!/usr/bin/env bash
# llama-server launch. Runs ON the Pod, called by bootstrap.sh.
set -euo pipefail

ROOT=/workspace/frostbox
MODELS=$ROOT/models
LLAMA=$ROOT/llama.cpp/bin/llama-server
CTX=${CTX:-32768}
MTP_DEPTH=${MTP_DEPTH:-2}
PROFILE=${PROFILE:-full}
API_KEY=${API_KEY:-}

[ -x "$LLAMA" ] || { echo "llama-server missing at $LLAMA" >&2; exit 1; }
[ -f "$MODELS/Dark-Frost-35B-UD-IQ4_XS-00001-of-00002.gguf" ] || { echo "model missing" >&2; exit 1; }

args=(
  -m "$MODELS/Dark-Frost-35B-UD-IQ4_XS-00001-of-00002.gguf"
  --mmproj "$MODELS/mmproj-BF16.gguf"
  --alias Dark-Frost-35B
  -c "$CTX"
  -fa on
  -ctk q8_0 -ctv q8_0
  --jinja
  --parallel 1
  --temp 1.0 --top-p 0.95 --top-k 20
  --host 127.0.0.1 --port 8080
)

# Shard 2 holds the PLE n-gram table. llama.cpp finds it next to shard 1 and
# memory-maps it from disk, so it never has to sit in VRAM.
if [ -f "$MODELS/mtp-Dark-Frost-35B-Q8_0.gguf" ]; then
  args+=(-md "$MODELS/mtp-Dark-Frost-35B-Q8_0.gguf")
fi
if [ "$MTP_DEPTH" -gt 0 ]; then
  args+=(--spec-type draft-mtp --spec-draft-n-max "$MTP_DEPTH")
fi

if [ "$PROFILE" = "hybrid" ]; then
  # Small GPU: keep attention, shared experts and the PLE bridge on the GPU and
  # leave the routed experts in system RAM. Measured by the model authors at
  # 3.4 GiB VRAM, so this works on a 4-8 GB card.
  args+=(-ngl 99 -ot '\.ffn_.*_exps\.=CPU')
else
  # 24 GB or more: everything on the GPU. The authors measured 20.9 GiB at 32K
  # context including the vision projector.
  args+=(-ngl 99)
fi

[ -n "$API_KEY" ] && args+=(--api-key "$API_KEY")

exec "$LLAMA" "${args[@]}"
