#!/usr/bin/env bash
# Shared helpers for the pipeline scripts. Used by GitHub Actions and GitLab CI alike.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../versions.env
. "$ROOT/versions.env"

log() { printf '\n==> %s\n' "$*"; }
ok() { printf 'ok: %s\n' "$*"; }
fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

# Hide a secret value in GitHub Actions logs (GitLab masks its own variables).
mask() {
  if [ "${GITHUB_ACTIONS:-}" = "true" ] && [ -n "$1" ]; then echo "::add-mask::$1"; fi
}

# json_get <dotted.path>: print one value from the JSON on stdin.
# Uses python3, because some CI images (the SonarScanner one) have no jq.
json_get() {
  python3 -c '
import json, sys
value = json.load(sys.stdin)
for key in sys.argv[1].split("."):
    value = value[int(key)] if isinstance(value, list) else value[key]
print(json.dumps(value) if isinstance(value, (dict, list)) else value)
' "$1"
}

# wait_for <seconds> <description> <command...>: retry the command every 3 seconds.
wait_for() {
  local timeout=$1 what=$2 start=$SECONDS
  shift 2
  until "$@" >/dev/null 2>&1; do
    if ((SECONDS - start > timeout)); then fail "timed out after ${timeout}s: $what"; fi
    sleep 3
  done
  ok "$what ($((SECONDS - start))s)"
}

# http_code <curl arguments...>: print only the HTTP status; the body goes to $HTTP_BODY_FILE.
HTTP_BODY_FILE=$(mktemp)
http_code() { curl -s -o "$HTTP_BODY_FILE" -w '%{http_code}' "$@"; }
