#!/usr/bin/env bash
# Install llama.cpp and the model on the Pod, then start serve.sh.
# Runs ON the Pod. Idempotent: skips whatever is already there and validated.
# All output goes to /workspace/frostbox/bootstrap.log, which `make logs` reads.
set -euo pipefail

ROOT=/workspace/frostbox
MODEL_DIR=$ROOT/models
LLAMA_DIR=$ROOT/llama.cpp
mkdir -p "$MODEL_DIR" "$LLAMA_DIR" || {
  echo "cannot create $ROOT; is /workspace writable?" >&2
  exit 1
}
exec >>"$ROOT/bootstrap.log" 2>&1

# shellcheck source=/dev/null
[ -f "$ROOT/env" ] && . "$ROOT/env"
CTX=${CTX:-32768}
MTP_DEPTH=${MTP_DEPTH:-2}
PROFILE=${PROFILE:-full}
LLAMA_TAG=${LLAMA_TAG:-b13145}

say() { printf '[bootstrap] %s\n' "$*"; }
say "start $(date -Is) profile=$PROFILE ctx=$CTX mtp=$MTP_DEPTH tag=$LLAMA_TAG"

# --- tooling -------------------------------------------------------------
missing=""
for t in curl tar jq sha256sum pgrep awk; do
  command -v "$t" >/dev/null 2>&1 || missing="$missing $t"
done
if [ -n "$missing" ]; then
  say "installing:$missing"
  apt-get update -qq
  # shellcheck disable=SC2086
  apt-get install -y -qq curl tar jq coreutils procps gawk >/dev/null
  for t in curl tar jq sha256sum pgrep awk; do
    command -v "$t" >/dev/null 2>&1 || { say "still missing: $t"; exit 1; }
  done
fi

# --- the release binaries need glibc 2.38; fail fast on the wrong image ---
if command -v ldd >/dev/null 2>&1; then
  have=$(ldd --version 2>/dev/null | head -n1 | grep -oE '[0-9]+\.[0-9]+$' || true)
  if [ -n "$have" ]; then
    say "glibc $have"
    if [ "$(printf '%s\n2.38\n' "$have" | sort -V | head -n1)" != "2.38" ]; then
      say "glibc $have is too old for the prebuilt binaries (need 2.38)."
      say "Use IMAGE=nvidia/cuda:12.8.1-runtime-ubuntu24.04 (the default) and recreate the Pod."
      exit 1
    fi
  fi
fi

command -v nvidia-smi >/dev/null && nvidia-smi --query-gpu=name,memory.total --format=csv,noheader | sed 's/^/[bootstrap] gpu /'

# --- llama.cpp: prebuilt CUDA binaries, checked against the release digest ---
# The tarball is llama-<tag>/ with the binaries at its root, so --strip-components=1
# drops them straight into $LLAMA_DIR. There is no bin/.
if [ ! -x "$LLAMA_DIR/llama-server" ]; then
  say "fetching llama.cpp $LLAMA_TAG"
  asset="llama-$LLAMA_TAG-bin-ubuntu-cuda-12.8-x64.tar.gz"
  url="https://github.com/ggml-org/llama.cpp/releases/download/$LLAMA_TAG/$asset"
  auth=()
  [ -n "${GITHUB_TOKEN:-}" ] && auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
  want=$(curl -fsSL "${auth[@]}" \
          "https://api.github.com/repos/ggml-org/llama.cpp/releases/tags/$LLAMA_TAG" 2>/dev/null |
         jq -r --arg a "$asset" '.assets[] | select(.name == $a) | .digest' 2>/dev/null | head -n1 || true)
  curl -fL --retry 5 -o "$ROOT/$asset" "$url"
  got="sha256:$(sha256sum "$ROOT/$asset" | cut -d' ' -f1)"
  if [ -z "$want" ] || [ "$want" = "null" ]; then
    say "WARNING: could not read the published digest (GitHub rate limit?); got $got unverified"
  elif [ "$want" != "$got" ]; then
    say "checksum mismatch: want $want got $got"
    exit 1
  else
    say "digest ok"
  fi
  tar xzf "$ROOT/$asset" -C "$LLAMA_DIR" --strip-components=1
  rm -f "$ROOT/$asset"
fi
"$LLAMA_DIR/llama-server" --version 2>&1 | tail -n1 | sed 's/^/[bootstrap] /'

# --- model: two GGUF shards, the optional MTP head, and the vision projector ---
DL="https://huggingface.co/Blackfrost-AI/Dark-Frost-35B-GGUF/resolve/main"
files=(
  "UD-IQ4_XS/Dark-Frost-35B-UD-IQ4_XS-00001-of-00002.gguf:fca4bdf9fb3cc5c8a52c1672ff2067f24a8974e5bf299ee8e5d7589355ea6c34"
  "UD-IQ4_XS/Dark-Frost-35B-UD-IQ4_XS-00002-of-00002.gguf:d9ec6054a68d5a9b54b9607ac06d26a49c95a59f173cdcc43545b3b11f1e106f"
  "mmproj-BF16.gguf:52b119b2618787a72ace354e7856ee72fa03f202f3994f9acaffe75128b74c5a"
)
# The standalone draft head is only fetched when it will actually be used; it is
# 1.86 GiB that does not fit on a 24 GB card alongside everything else.
[ "${DRAFT:-0}" = "1" ] && files+=(
  "MTP/mtp-Dark-Frost-35B-Q8_0.gguf:3550508fbbacd20d545a2d4f0b36125253aa27564b7f9ac799962400469ac65a"
)
hf_auth=()
[ -n "${HF_TOKEN:-}" ] && hf_auth=(-H "Authorization: Bearer $HF_TOKEN")

# One file at a time was the slowest part of a cold start: four connections pull
# the same 32 GiB noticeably faster than one. Each file resumes and is checked
# on its own, so a failure is isolated.
fetch_one() {
  local path=$1 want=$2 out=$3 got
  if [ -f "$out" ]; then
    got=$(sha256sum "$out" | cut -d' ' -f1)
    if [ "$got" = "$want" ]; then
      say "have $(basename "$out")"
      return 0
    fi
    # A mismatched file can never be fixed by resuming inside it.
    say "discarding a bad $(basename "$out")"
    rm -f "$out"
  fi
  say "fetch $path"
  if ! curl -fL -sS --retry 5 --retry-delay 5 -C - "${hf_auth[@]}" -o "$out" "$DL/$path"; then
    say "curl failed on $path"
    say "if this was a 401, the repo is gated for your account; set HF_TOKEN in .env"
    return 1
  fi
  got=$(sha256sum "$out" | cut -d' ' -f1)
  if [ "$got" != "$want" ]; then
    say "checksum mismatch on $path: want $want got $got"
    return 1
  fi
  say "done $(basename "$out")"
}

say "fetching the model (${#files[@]} files, parallel)"
pids=(); failed=0
for entry in "${files[@]}"; do
  path=${entry%:*}; want=${entry##*:}
  fetch_one "$path" "$want" "$MODEL_DIR/$(basename "$path")" &
  pids+=($!)
done
for p in "${pids[@]}"; do wait "$p" || failed=1; done
[ "$failed" -eq 0 ] || { say "one or more downloads failed"; exit 1; }
say "model complete"
du -sh "$MODEL_DIR" | sed 's/^/[bootstrap] /'

# --- start ---------------------------------------------------------------
if pgrep -f 'llama-server' >/dev/null; then
  say "llama-server already running"
  exit 0
fi
say "starting the server"
cd "$ROOT"
# serve.sh reads CTX, PROFILE and API_KEY from ./env itself, so nothing secret
# is passed on this command line.
setsid bash scripts/serve.sh >> serve.log 2>&1 < /dev/null &

for _ in $(seq 1 120); do
  curl -sf -o /dev/null http://127.0.0.1:8080/health && { say "healthy"; exit 0; }
  sleep 5
done
say "server did not come up; last lines:"
tail -n 30 serve.log || true
exit 1
