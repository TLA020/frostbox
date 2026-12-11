#!/usr/bin/env bash
# llama-server launch. Runs ON the Pod, called by bootstrap.sh.
set -euo pipefail

ROOT=/workspace/frostbox
MODELS=$ROOT/models
# The release tarball is llama-<tag>/ with the binaries at its root, so
# --strip-components=1 drops them straight into llama.cpp/. There is no bin/.
LLAMA=$ROOT/llama.cpp/llama-server
# Everything, including the API key, comes from the env file on the Pod, so no
# secret ever appears in a process list.
[ -f "$ROOT/env" ] && . "$ROOT/env"
CTX=${CTX:-32768}
MTP_DEPTH=${MTP_DEPTH:-2}
DRAFT=${DRAFT:-0}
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

# Speculative decoding. Shard 1 already carries the blk.40 MTP weights, so the
# built-in head is enough and costs no extra VRAM. The standalone head (DRAFT=1)
# is 1.86 GiB more and does not fit on a 24 GB card next to the model, the vision
# projector and a 32K context: the authors' verified 20.86 GiB is without it.
if [ "$MTP_DEPTH" -gt 0 ]; then
  if [ "$DRAFT" = "1" ] && [ -f "$MODELS/mtp-Dark-Frost-35B-Q8_0.gguf" ]; then
    args+=(-md "$MODELS/mtp-Dark-Frost-35B-Q8_0.gguf")
  fi
  args+=(--spec-type draft-mtp --spec-draft-n-max "$MTP_DEPTH")
fi

if [ "$PROFILE" = "hybrid" ]; then
  # Small GPU: attention, shared experts and the PLE bridge stay on the GPU and
  # the routed experts live in system RAM. The model authors measured 3.4 GiB
  # of VRAM this way, so it runs on a 4-8 GB card.
  args+=(-ngl 99 -ot '\.ffn_.*_exps\.=CPU')
else
  # 24 GB or more: everything that is loaded goes on the GPU. Shard 2 is the PLE
  # n-gram table and is memory-mapped from disk, so -ngl does not move it.
  args+=(-ngl 99)
fi

[ -n "$API_KEY" ] && {
  # --api-key-file keeps the key out of argv, where 'ps' would show it.
  printf '%s\n' "$API_KEY" > "$ROOT/api_key"
  chmod 600 "$ROOT/api_key"
  args+=(--api-key-file "$ROOT/api_key")
}

exec "$LLAMA" "${args[@]}"
