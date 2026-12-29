#!/usr/bin/env bash
# DAST: OWASP ZAP API scan of the running app. ZAP reads the app's OpenAPI file, then attacks
# every endpoint and parameter (SQL injection, XSS, command injection, path traversal, ...).
# Requests carry the API token from Vault, so the protected POST endpoint is attacked too.
# Rule handling is in zap/rules.tsv.
# usage: ci/zap_scan.sh <report-name>   -> zap-reports/<report-name>.{html,json,md}
# Exit 0 only when no FAIL rule fired and there are no medium or high risk alerts.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

name=${1:?usage: ci/zap_scan.sh <report-name>}
out=${ZAP_REPORT_DIR:-$ROOT/zap-reports}
mkdir -p "$out"
chmod 777 "$out" # ZAP runs as its own user inside the container
cp "$ROOT/zap/rules.tsv" "$out/rules.tsv"
export ZAP_AUTH_HEADER_VALUE="Bearer ${NOTES_API_TOKEN:?NOTES_API_TOKEN must come from Vault}"

log "ZAP API scan of http://app:8080 ($ZAP_IMAGE)"
set +e
docker run --rm --network "$NETWORK" -v "$out:/zap/wrk:rw" -e ZAP_AUTH_HEADER_VALUE "$ZAP_IMAGE" \
  zap-api-scan.py -t http://app:8080/openapi.json -f openapi -O http://app:8080 \
  -c rules.tsv -J "$name.json" -r "$name.html" -w "$name.md" \
  -z "-config scanner.maxScanDurationInMins=15"
rc=$?
set -e
echo "$rc" >"$out/$name.exit"
[ -s "$out/$name.json" ] || fail "ZAP wrote no report (exit code $rc)"

alerts=$(jq -r '[.site[].alerts[]] | sort_by(-(.riskcode | tonumber)) | .[]
  | "| \(.riskdesc) | \(.pluginid) | \(.name) | \(.instances | length) |"' "$out/$name.json")
high_medium=$(jq '[.site[].alerts[] | select((.riskcode | tonumber) >= 2)] | length' "$out/$name.json")
table=$(printf '### ZAP: %s (exit code %s)\n\n| Risk (confidence) | Rule | Alert | Instances |\n|---|---|---|---|\n%s\n' \
  "$name" "$rc" "${alerts:-| none | | | |}")
echo "$table"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then printf '%s\n\n' "$table" >>"$GITHUB_STEP_SUMMARY"; fi

# zap-api-scan.py exit codes: 0 clean, 1 a FAIL rule fired, 2 warnings only, 3 scan error
case $rc in
0 | 2) ;;
1) fail "ZAP: a FAIL rule fired (see zap/rules.tsv)" ;;
*) fail "ZAP scan error (exit code $rc)" ;;
esac
((high_medium == 0)) || fail "ZAP found $high_medium medium or high risk alert types"
ok "ZAP: no FAIL rules and no medium or high risk alerts"
