#!/usr/bin/env bash
# The GPU catalog: which cards exist, what they cost, which have stock right now,
# and waiting for one of yours to come back.
#
# Sourced by up.sh and doctor.sh. Also runnable on its own:
#
#   scripts/gpu.sh            # your candidates, then everything with >= 24 GB
#
# Availability is always read from the catalog ('runpodctl gpu list'), never
# discovered by letting 'pod create' fail. The catalog is a live stock list:
# 'gpu list' alone shows only what is in stock this second, and
# '--include-unavailable' adds the rest with their prices, which is what we need
# to put a price on a card before we wait for it.
set -euo pipefail
[ -n "${REPO_DIR:-}" ] || . "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# Cheapest first. The two 24 GB cards fit the default CTX=32768 and nothing
# bigger; if you raise CTX, take them out of the list.
GPU_PREFERENCE=${GPU_PREFERENCE:-"NVIDIA RTX A5000, NVIDIA GeForce RTX 3090, NVIDIA A40, NVIDIA RTX A6000, NVIDIA L40S"}
GPU_WAIT_MINUTES=${GPU_WAIT_MINUTES:-20}
GPU_POLL_SECONDS=${GPU_POLL_SECONDS:-30}
CLOUD_TYPE=${CLOUD_TYPE:-SECURE}

case "$GPU_WAIT_MINUTES" in ''|*[!0-9]*) die "GPU_WAIT_MINUTES must be a whole number of minutes" ;; esac
case "$GPU_POLL_SECONDS" in ''|*[!0-9]*) die "GPU_POLL_SECONDS must be a whole number of seconds" ;; esac
[ "$GPU_POLL_SECONDS" -ge 5 ] || die "GPU_POLL_SECONDS below 5 just hammers the API"

# Set by gpu_plan, read by the confirmation screen in up.sh.
GPU_PLAN_TABLE=""   # one formatted line per candidate
GPU_PLAN_IDS=""     # usable candidates, one gpuId per line, in list order
GPU_PLAN_MAX=""     # highest price in the list: the ceiling the human approves
GPU_PLAN_SKIPPED="" # candidates that cannot be used, with the reason

gpu_left() {
  local s=${1:-0}
  if [ "$s" -ge 3600 ]; then printf '%dh%02dm' $(( s / 3600 )) $(( (s % 3600) / 60 ))
  elif [ "$s" -ge 60 ]; then printf '%dm' $(( s / 60 ))
  else printf '%ds' "$s"; fi
}

gpu_price_field() {
  if [ "$CLOUD_TYPE" = "COMMUNITY" ]; then printf 'communityPricePerHr\n'; else printf 'securePricePerHr\n'; fi
}

# Two decimals, because a price on screen that reads "$0.5" invites a second look.
gpu_money() { awk -v p="${1:-0}" 'BEGIN{printf "%.2f", p}'; }

# The whole catalog, in stock or not. One API call.
gpu_catalog() {
  local out
  out=$(runpodctl gpu list --include-unavailable --output json 2>/dev/null || true)
  if [ -z "$out" ]; then
    # Older runpodctl has no --include-unavailable; the in-stock list still works.
    out=$(runpodctl gpu list --output json) || die "cannot read the GPU catalog (runpodctl gpu list failed)"
  fi
  printf '%s' "$out" | jq -e 'type == "array" and length > 0' >/dev/null 2>&1 ||
    die "unexpected output from 'runpodctl gpu list'; expected a non-empty JSON array"
  printf '%s' "$out"
}

# GPU_ID is a single-card override; otherwise the preference list, in order.
gpu_candidates() {
  if [ -n "${GPU_ID:-}" ]; then printf '%s\n' "$GPU_ID"; return; fi
  printf '%s' "$GPU_PREFERENCE" | tr ',' '\n' |
    sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/^"//' -e 's/"$//' |
    grep -v '^[[:space:]]*$' || true
}

# price, memory, available, stockStatus, displayName for one gpuId. Tab separated.
# Empty when the catalog has no such card, which is usually a typo in the name.
#
# No field may ever be empty: `read` with a tab IFS collapses runs of tabs, so
# one empty field (a card with no price on this cloud) would shift every column
# after it and print a $48/h A40. "none" stands in for a missing value.
gpu_row() {
  printf '%s' "$1" | jq -r --arg id "$2" --arg f "$(gpu_price_field)" '
    map(select(.gpuId == $id)) | .[0] // empty
    | [ (.[$f] // "none" | tostring), (.memoryInGb // 0 | tostring),
        (.available // false | tostring), (.stockStatus // "none"),
        (.displayName // $id) ] | @tsv'
}

# Build the candidate table and the price ceiling. Nothing is created here.
gpu_plan() {
  local catalog=$1 id row price mem avail stock name line
  GPU_PLAN_TABLE=""; GPU_PLAN_IDS=""; GPU_PLAN_MAX=""; GPU_PLAN_SKIPPED=""
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    row=$(gpu_row "$catalog" "$id")
    if [ -z "$row" ]; then
      GPU_PLAN_SKIPPED="${GPU_PLAN_SKIPPED}    $id: no such card in the catalog, check the exact name"$'\n'
      continue
    fi
    IFS=$'\t' read -r price mem avail stock name <<<"$row"
    if [ -z "$price" ] || [ "$price" = "none" ] || [ "$price" = "null" ]; then
      GPU_PLAN_SKIPPED="${GPU_PLAN_SKIPPED}    $id: no $CLOUD_TYPE price, that cloud does not offer it"$'\n'
      continue
    fi
    if [ "$avail" = "true" ]; then line=$(printf '    $%s/h  %-34s %3s GB  in stock (%s)' "$(gpu_money "$price")" "$id" "$mem" "$stock")
    else line=$(printf '    $%s/h  %-34s %3s GB  out of stock' "$(gpu_money "$price")" "$id" "$mem"); fi
    GPU_PLAN_TABLE="${GPU_PLAN_TABLE}${line}"$'\n'
    GPU_PLAN_IDS="${GPU_PLAN_IDS}${id}"$'\n'
    if [ -z "$GPU_PLAN_MAX" ] ||
       [ "$(awk -v a="$price" -v b="$GPU_PLAN_MAX" 'BEGIN{print (a>b)?1:0}')" = "1" ]; then
      GPU_PLAN_MAX=$price
    fi
    # One concrete footgun: a big context on a small card fails after the Pod
    # exists, which costs money to discover.
    if [ "${CTX:-32768}" -gt 32768 ] && [ "$mem" -lt 40 ]; then
      warn "$id has only $mem GB; CTX=${CTX} needs a 48 GB card"
    fi
  done <<<"$(gpu_candidates)"
  if [ -z "$GPU_PLAN_IDS" ]; then
    printf '%s' "$GPU_PLAN_SKIPPED" >&2
    die "no usable GPU in your list. Fix GPU_PREFERENCE (or GPU_ID); 'make gpus' prints the exact names."
  fi
}

# The cheapest candidate that has stock, as "gpuId<TAB>price<TAB>memory<TAB>stock".
# Ties go to the earlier entry in the list. Empty when none of them has stock.
gpu_pick() {
  local catalog=$1 id row price mem avail stock name
  local best="" best_price=""
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    row=$(gpu_row "$catalog" "$id")
    [ -n "$row" ] || continue
    IFS=$'\t' read -r price mem avail stock name <<<"$row"
    [ "$avail" = "true" ] || continue
    [ -n "$price" ] && [ "$price" != "none" ] && [ "$price" != "null" ] || continue
    if [ -z "$best_price" ] ||
       [ "$(awk -v a="$price" -v b="$best_price" 'BEGIN{print (a<b)?1:0}')" = "1" ]; then
      best_price=$price
      best=$(printf '%s\t%s\t%s\t%s' "$id" "$price" "$mem" "$stock")
    fi
  done <<<"$GPU_PLAN_IDS"
  printf '%s' "$best"
}

# What the catalog says about each candidate, for the poll log.
gpu_states() {
  local catalog=$1 id row price mem avail stock name out=""
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    row=$(gpu_row "$catalog" "$id")
    [ -n "$row" ] || continue
    IFS=$'\t' read -r price mem avail stock name <<<"$row"
    if [ "$avail" = "true" ]; then out="$out, $name in stock"; else out="$out, $name out"; fi
  done <<<"$GPU_PLAN_IDS"
  printf '%s\n' "${out#, }"
}

# Poll until one of the candidates has stock, or until the epoch in $1 passes.
# Prints the pick on stdout; everything else goes to stderr so callers can
# capture it. Returns 1 when the wait expires, so the caller can exit non-zero.
gpu_wait_for_stock() {
  local until_epoch=$1 pass=0 catalog pick left n
  while :; do
    pass=$((pass + 1))
    catalog=$(gpu_catalog)
    pick=$(gpu_pick "$catalog")
    if [ -n "$pick" ]; then printf '%s\n' "$pick"; return 0; fi
    left=$(( until_epoch - $(date +%s) ))
    n=$(printf '%s' "$catalog" | jq '[.[] | select(.available == true)] | length')
    if [ "$left" -le 0 ]; then
      printf '  none of your GPUs has stock after %s: %s\n' \
        "$(gpu_left $(( GPU_WAIT_MINUTES * 60 )))" "$(gpu_states "$catalog")" >&2
      return 1
    fi
    printf '  wait %s  pass %s, %s of %s GPU types in stock; %s; %s left\n' \
      "$(date '+%H:%M:%S')" "$pass" "$n" \
      "$(printf '%s' "$catalog" | jq 'length')" "$(gpu_states "$catalog")" \
      "$(gpu_left "$left")" >&2
    sleep "$(( left < GPU_POLL_SECONDS ? left : GPU_POLL_SECONDS ))"
  done
}

# Standalone: show the plan and the rest of the catalog. Read-only, costs nothing.
if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  require_key
  need runpodctl; need jq
  CATALOG=$(gpu_catalog)
  gpu_plan "$CATALOG"
  step "your candidates ($CLOUD_TYPE, cheapest first wins)"
  printf '%s' "$GPU_PLAN_TABLE"
  [ -n "$GPU_PLAN_SKIPPED" ] && { printf '  skipped:\n'; printf '%s' "$GPU_PLAN_SKIPPED"; }
  printf '  at most $%s per hour\n' "$(gpu_money "$GPU_PLAN_MAX")"
  step "everything in the catalog with at least 24 GB"
  printf '%s' "$CATALOG" | jq -r --arg f "$(gpu_price_field)" '
    map(select(.memoryInGb >= 24 and (.[$f] // null) != null))
    | sort_by(.[$f])[]
    | [ (.[$f]|tostring), (.memoryInGb|tostring),
        (if .available then "in stock (" + (.stockStatus // "?") + ")" else "out of stock" end),
        .gpuId ] | @tsv' |
    awk -F'\t' '{printf "    $%.2f/h  %3s GB  %-16s %s\n", $1, $2, $3, $4}'
  printf '\nStock changes by the minute. "out of stock" now says nothing about two minutes from now.\n'
fi
