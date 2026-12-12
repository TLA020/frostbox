#!/usr/bin/env bash
# Replace the Runpod API key in .env and in the CLI config, without echoing it.
# Validates the candidate before writing anything, so a typo cannot destroy a
# working key.
#
#   make key                          type or paste at the prompt
#   make key FILE=/path/to/key.txt    read from a file (paste in an editor instead)
#   scripts/set-key.sh < key.txt      read from stdin
#
# Bracketed paste is stripped: a terminal wraps pasted text in ESC[200~ ... ESC[201~,
# and a bare `read` would keep those bytes and produce a 401.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

API=https://api.runpod.io/v2/pods
SRC=${1:-}

if [ -n "$SRC" ]; then
  [ -r "$SRC" ] || die "cannot read $SRC"
  KEY=$(cat "$SRC")
elif [ ! -t 0 ]; then
  KEY=$(cat)
else
  printf 'New Runpod API key (not echoed): '
  IFS= read -rs KEY || true
  printf '\n'
fi

RAW_LEN=${#KEY}
# Drop CSI sequences and every kind of whitespace. The trailing character class
# includes ~ because bracketed paste ends with ESC[201~ , not with a letter.
KEY=$(printf '%s' "$KEY" | sed -E 's/\x1b\[[0-9;?]*[a-zA-Z~]//g' | tr -d '[:space:]')
KEY_LEN=${#KEY}

[ -n "$KEY" ] || die "empty key, nothing changed"
if [ "$RAW_LEN" -ne "$KEY_LEN" ]; then
  warn "input cleaned: $RAW_LEN characters received, $KEY_LEN left. Escape codes and whitespace removed."
fi
case "$KEY" in
  rpa_*) ;;
  *) warn "this key does not start with rpa_; unusual, testing it anyway" ;;
esac

# Validate first. Writing first and testing after is how a bad paste wipes the
# key that was working.
step "testing the key ($KEY_LEN characters)"
code=$(curl -s -o "$STATE_DIR/keycheck.out" -w '%{http_code}' --max-time 30 \
         -H "Authorization: Bearer $KEY" "$API" || echo 000)
case "$code" in
  200)
    ok "the API accepts this key"
    ;;
  401)
    sed 's/^/  /' "$STATE_DIR/keycheck.out" 2>/dev/null || true
    die "Runpod does not know this key (401). Usually: not copied in full, switched off with the toggle, or expired. Nothing changed."
    ;;
  403)
    sed 's/^/  /' "$STATE_DIR/keycheck.out" 2>/dev/null || true
    die "the key is valid but lacks Pods Read (403). Enable it on the credentials page. Nothing changed."
    ;;
  000)
    die "could not reach the Runpod API. Nothing changed."
    ;;
  *)
    sed 's/^/  /' "$STATE_DIR/keycheck.out" 2>/dev/null || true
    die "unexpected answer from the API (HTTP $code). Nothing changed."
    ;;
esac
rm -f "$STATE_DIR/keycheck.out"

# 1. The CLI reads this file. Field name is 'apikey', lower case, no underscore.
#    Do not use 'runpodctl doctor' for this: its GraphQL check can empty the key.
mkdir -p "$HOME/.runpod"
umask 077
printf "apikey = '%s'\napiurl = 'https://api.runpod.io/graphql'\n" "$KEY" \
  > "$HOME/.runpod/config.toml"

# 2. The scripts read this file.
[ -f "$REPO_DIR/.env" ] || cp "$REPO_DIR/.env.example" "$REPO_DIR/.env"
python3 - "$KEY" "$REPO_DIR/.env" <<'PY'
import pathlib, sys

key, path = sys.argv[1], pathlib.Path(sys.argv[2])
lines = path.read_text().splitlines()
replaced = False
out = []
for line in lines:
    if line.startswith("RUNPOD_API_KEY="):
        out.append(f"RUNPOD_API_KEY={key}")
        replaced = True
    else:
        out.append(line)
if not replaced:
    out.append(f"RUNPOD_API_KEY={key}")
path.write_text("\n".join(out) + "\n")
PY
chmod 600 "$HOME/.runpod/config.toml" "$REPO_DIR/.env"
unset KEY

# 3. Prove the stored key is what the CLI picks up. lib.sh exported the previous
#    key from .env at startup, and runpodctl prefers that env var over the file.
unset RUNPOD_API_KEY
if runpodctl pod list --all --output json >/dev/null 2>&1; then
  ok "stored in .env and ~/.runpod/config.toml; the CLI uses it"
else
  warn "stored, but the CLI gets no answer. Run 'make doctor' for details."
  exit 1
fi
