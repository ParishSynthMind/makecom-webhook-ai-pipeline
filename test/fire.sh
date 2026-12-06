#!/bin/sh
# Fire every test payload at the Lead intake router webhook and print the response.
# usage: MAKE_HOOK_URL=https://hook.<zone>.make.com/<your-hook-id> ./test/fire.sh
# The webhook URL is not in this repo on purpose: anyone holding it can trigger the scenario.
set -e
: "${MAKE_HOOK_URL:?set MAKE_HOOK_URL to your scenario's webhook address}"
for f in "$(dirname "$0")"/payloads/*.json; do
  printf '%s -> ' "$(basename "$f")"
  curl -s -w ' [HTTP %{http_code}]\n' -X POST -H 'Content-Type: application/json' --data @"$f" "$MAKE_HOOK_URL"
  sleep 2
done
