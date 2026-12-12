#!/usr/bin/env bash
# Replace the Runpod API key in .env and in the CLI config, without echoing it.
# Never prints the key and never leaves it in your shell history.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

printf 'Nieuwe Runpod API key (wordt niet getoond): '
read -rs KEY
printf '\n'
[ -n "$KEY" ] || die "lege key, niets gewijzigd"

case "$KEY" in
  rpa_*) ;;
  *) warn "deze key begint niet met rpa_; dat is ongewoon maar niet onmogelijk" ;;
esac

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

# 3. Prove it works before saying so.
if runpodctl pod list --all --output json >/dev/null 2>&1; then
  ok "key opgeslagen in .env en ~/.runpod/config.toml, en de API accepteert hem"
else
  warn "opgeslagen, maar de API weigert hem. Controleer of de key aan staat op de credentials-pagina."
  exit 1
fi
