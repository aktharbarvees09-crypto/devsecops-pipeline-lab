#!/usr/bin/env bash
# DAST must catch real bugs. Run the planted, vulnerable variant of the app
# (tests/planted/planted_app.py) and expect ZAP to fail the scan with SQL injection and
# reflected XSS on /api/legacy/search.
# usage: tests/zap_planted_test.sh   (after the clean image is built and NOTES_API_TOKEN is set)
# shellcheck source=../ci/lib.sh
. "$(dirname "$0")/../ci/lib.sh"

log "Building the planted variant on top of $APP_IMAGE"
docker build -q -f "$ROOT/tests/planted/Dockerfile" --build-arg BASE="$APP_IMAGE" \
  -t devsecops-lab:planted "$ROOT" >/dev/null
"$ROOT/ci/app_up.sh" devsecops-lab:planted

if "$ROOT/ci/zap_scan.sh" zap-planted; then
  fail "ZAP passed an app with planted SQL injection and XSS"
fi
ok "ZAP failed the scan, as it should"

report="${ZAP_REPORT_DIR:-$ROOT/zap-reports}/zap-planted.json"
expect_alert() { # expect_alert <what> <rule ids...>
  local what=$1 found
  shift
  found=$(jq -r --arg ids "$*" '.site[].alerts[]
      | select((.pluginid | IN($ids | split(" ")[])) and any(.instances[]; .uri | contains("/api/legacy/search")))
      | "\(.pluginid) \(.name) (\(.riskdesc))"' "$report")
  [ -n "$found" ] || fail "ZAP did not report $what on /api/legacy/search"
  ok "ZAP found $what: $found"
}
expect_alert "SQL injection" 40018 40024
expect_alert "reflected cross-site scripting" 40012
echo "ZAP PLANTED TEST PASSED"
