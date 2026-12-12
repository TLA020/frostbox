#!/usr/bin/env bash
# Install llama.cpp and the model on the Pod, then start serve.sh.
# Runs ON the Pod, not on your machine. Idempotent: skips whatever is already there.
set -euo pipefail

ROOT=/workspace/frostbox
MODEL_DIR=$ROOT/models
LLAMA_DIR=$ROOT/llama.cpp
mkdir -p "$MODEL_DIR" "$LLAMA_DIR"
exec > >(tee -a "$ROOT/bootstrap.log") 2>&1

# shellcheck source=/dev/null
[ -f "$ROOT/env" ] && . "$ROOT/env"
CTX=${CTX:-32768}
MTP_DEPTH=${MTP_DEPTH:-2}
PROFILE=${PROFILE:-full}
LLAMA_TAG=${LLAMA_TAG:-b13145}

say() { printf '[bootstrap] %s\n' "$*"; }

say "toolchain"
for t in curl tar jq; do command -v "$t" >/dev/null || { apt-get update -qq && apt-get install -y -qq curl tar jq >/dev/null; break; }; done
command -v nvidia-smi >/dev/null && nvidia-smi --query-gpu=name,memory.total --format=csv,noheader | sed 's/^/[bootstrap] gpu /'

# --- llama.cpp (prebuilt CUDA binaries, verified against the GitHub release digest) ---
if [ ! -x "$LLAMA_DIR/bin/llama-server" ]; then
  say "llama.cpp $LLAMA_TAG"
  asset="llama-$LLAMA_TAG-bin-ubuntu-cuda-12.8-x64.tar.gz"
  url="https://github.com/ggml-org/llama.cpp/releases/download/$LLAMA_TAG/$asset"
  want=$(curl -fsSL "https://api.github.com/repos/ggml-org/llama.cpp/releases/tags/$LLAMA_TAG" |
         jq -r --arg a "$asset" '.assets[] | select(.name == $a) | .digest' | head -n1)
  curl -fL --retry 5 -o "$ROOT/$asset" "$url"
  got="sha256:$(sha256sum "$ROOT/$asset" | cut -d' ' -f1)"
  [ -n "$want" ] && [ "$want" != "null" ] && [ "$want" = "$got" ] ||
    { say "checksum mismatch: want $want got $got"; exit 1; }
  tar xzf "$ROOT/$asset" -C "$LLAMA_DIR" --strip-components=1
  rm -f "$ROOT/$asset"
fi
"$LLAMA_DIR/bin/llama-server" --version | tail -n1 | sed 's/^/[bootstrap] /'

# --- model: two GGUF shards plus the optional MTP head and the vision projector ---
DL="https://huggingface.co/Blackfrost-AI/Dark-Frost-35B-GGUF/resolve/main"
files=(
  "UD-IQ4_XS/Dark-Frost-35B-UD-IQ4_XS-00001-of-00002.gguf:fca4bdf9fb3cc5c8a52c1672ff2067f24a8974e5bf299ee8e5d7589355ea6c34"
  "UD-IQ4_XS/Dark-Frost-35B-UD-IQ4_XS-00002-of-00002.gguf:d9ec6054a68d5a9b54b9607ac06d26a49c95a59f173cdcc43545b3b11f1e106f"
  "MTP/mtp-Dark-Frost-35B-Q8_0.gguf:3550508fbbacd20d545a2d4f0b36125253aa27564b7f9ac799962400469ac65a"
  "mmproj-BF16.gguf:52b119b2618787a72ace354e7856ee72fa03f202f3994f9acaffe75128b74c5a"
)
for entry in "${files[@]}"; do
  path=${entry%:*}; want=${entry##*:}
  out="$MODEL_DIR/$(basename "$path")"
  if [ -f "$out" ] && [ "$(sha256sum "$out" | cut -d' ' -f1)" = "$want" ]; then
    say "have $(basename "$out")"
    continue
  fi
  say "downloading $(basename "$path")"
  auth=(); [ -n "${HF_TOKEN:-}" ] && auth=(-H "Authorization: Bearer $HF_TOKEN")
  curl -fL --retry 5 --retry-delay 5 -C - "${auth[@]}" -o "$out" "$DL/$path"
  got=$(sha256sum "$out" | cut -d' ' -f1)
  if [ "$got" != "$want" ]; then
    say "checksum mismatch on $(basename "$out"): want $want got $got"
    say "if this was a 401, the repo is gated for your account; set HF_TOKEN in .env"
    exit 1
  fi
done

# --- start ---
say "starting the server (context $CTX, profile $PROFILE)"
cd "$ROOT"
if pgrep -f 'llama-server' >/dev/null; then
  say "llama-server already running"
else
  nohup env CTX="$CTX" MTP_DEPTH="$MTP_DEPTH" PROFILE="$PROFILE" API_KEY="${API_KEY:-}" \
    bash scripts/serve.sh >> serve.log 2>&1 &
  disown
fi

for _ in $(seq 1 120); do
  curl -sf -o /dev/null http://127.0.0.1:8080/health && { say "healthy"; exit 0; }
  sleep 5
done
say "server did not come up; last lines:"
tail -n 30 serve.log || true
exit 1
