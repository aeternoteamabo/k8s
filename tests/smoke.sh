#!/usr/bin/env bash
set -euo pipefail

base_url="${1:?Pass the base URL of paste-api}"
response=$(mktemp)
trap 'rm -f -- "$response"' EXIT

status=$(curl --fail --silent --show-error \
  --retry 5 --retry-all-errors --retry-delay 1 --max-time 3 \
  --output "$response" --write-out '%{http_code}' \
  "$base_url/healthz")

printf 'GET /healthz: HTTP %s\n' "$status"
test "$status" = 200
jq -e '.status == "ok"' "$response"

status=$(curl --silent --show-error --max-time 3 \
  --header 'Content-Type: application/json' --data '{' \
  --output "$response" --write-out '%{http_code}' \
  "$base_url/pastes")

printf 'POST /pastes with invalid JSON: HTTP %s\n' "$status"
test "$status" = 400
jq -e '.error == "invalid JSON"' "$response"
