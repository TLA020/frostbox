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
  [ -r "$SRC" ] || die "kan $SRC niet lezen"
  KEY=$(cat "$SRC")
elif [ ! -t 0 ]; then
  KEY=$(cat)
else
  printf 'Nieuwe Runpod API key (wordt niet getoond): '
  IFS= read -rs KEY || true
  printf '\n'
fi

RAW_LEN=${#KEY}
# Drop CSI sequences and every kind of whitespace. The trailing character class
# includes ~ because bracketed paste ends with ESC[201~ , not with a letter.
KEY=$(printf '%s' "$KEY" | sed -E 's/\x1b\[[0-9;?]*[a-zA-Z~]//g' | tr -d '[:space:]')
KEY_LEN=${#KEY}

[ -n "$KEY" ] || die "lege key, niets gewijzigd"
if [ "$RAW_LEN" -ne "$KEY_LEN" ]; then
  warn "invoer opgeschoond: $RAW_LEN tekens ontvangen, $KEY_LEN over. De escape-tekens en witruimte zijn verwijderd."
fi
case "$KEY" in
  rpa_*) ;;
  *) warn "deze key begint niet met rpa_; ongewoon, maar ik test hem gewoon" ;;
esac

# Validate first. Writing first and testing after is how a bad paste wipes the
# key that was working.
step "de key testen ($KEY_LEN tekens)"
code=$(curl -s -o "$STATE_DIR/keycheck.out" -w '%{http_code}' --max-time 30 \
         -H "Authorization: Bearer $KEY" "$API" || echo 000)
case "$code" in
  200)
    ok "de API accepteert deze key"
    ;;
  401)
    sed 's/^/  /' "$STATE_DIR/keycheck.out" 2>/dev/null || true
    die "key onbekend bij Runpod (401). Meestal: niet volledig gekopieerd, uitgezet met de toggle, of verlopen. Niets gewijzigd."
    ;;
  403)
    sed 's/^/  /' "$STATE_DIR/keycheck.out" 2>/dev/null || true
    die "key is geldig maar mist de permissie Pods Read (403). Zet die aan op de credentials-pagina. Niets gewijzigd."
    ;;
  000)
    die "kon de Runpod API niet bereiken. Niets gewijzigd."
    ;;
  *)
    sed 's/^/  /' "$STATE_DIR/keycheck.out" 2>/dev/null || true
    die "onverwacht antwoord van de API (HTTP $code). Niets gewijzigd."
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
  ok "opgeslagen in .env en ~/.runpod/config.toml; de CLI gebruikt hem"
else
  warn "opgeslagen, maar de CLI krijgt geen antwoord. Draai 'make doctor' voor de details."
  exit 1
fi
