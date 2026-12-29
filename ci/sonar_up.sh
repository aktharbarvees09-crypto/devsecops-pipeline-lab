#!/usr/bin/env bash
# Start a throwaway SonarQube Community Build for this CI job and prepare it:
#   - a new admin password (the default admin/admin is changed straight away)
#   - the quality gate "lab-gate": coverage at least 80% and no security issues
#   - two tokens in <token-dir>: "analysis" for the scanner, "api" for reading results
# usage: ci/sonar_up.sh <token-dir>
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

dir=${1:?usage: ci/sonar_up.sh <token-dir>}
SONAR_HOST_URL=${SONAR_HOST_URL:-http://localhost:9000}

log "Starting $SONARQUBE_IMAGE"
docker run -d --name sonarqube -p 9000:9000 -e SONAR_ES_BOOTSTRAP_CHECKS_DISABLE=true \
  "$SONARQUBE_IMAGE" >/dev/null
sonar_is_up() { [[ $(curl -fsS "$SONAR_HOST_URL/api/system/status") == *'"status":"UP"'* ]]; }
wait_for 600 "SonarQube is UP" sonar_is_up

password="Lab-$(openssl rand -hex 16)-Aa1!"
mask "$password"
curl -fsS -u admin:admin -X POST "$SONAR_HOST_URL/api/users/change_password" \
  --data-urlencode login=admin --data-urlencode previousPassword=admin \
  --data-urlencode "password=$password"
ok "admin password changed from the default"

api() {
  local path=$1
  shift
  curl -fsS -u "admin:$password" -X POST "$SONAR_HOST_URL/api/$path" "$@"
}

log "Quality gate lab-gate"
api qualitygates/create --data-urlencode name=lab-gate >/dev/null
api qualitygates/create_condition -d gateName=lab-gate -d metric=coverage -d op=LT -d error=80 >/dev/null
# SonarQube's default Multi-Quality Rule mode counts security issues as
# software_quality_security_issues; the older Standard Experience mode calls them vulnerabilities.
security_metric=software_quality_security_issues
if ! api qualitygates/create_condition -d gateName=lab-gate -d metric=$security_metric \
  -d op=GT -d error=0 >/dev/null 2>&1; then
  security_metric=vulnerabilities
  api qualitygates/create_condition -d gateName=lab-gate -d metric=$security_metric \
    -d op=GT -d error=0 >/dev/null
fi
api qualitygates/set_as_default --data-urlencode name=lab-gate >/dev/null
ok "lab-gate is the default: coverage >= 80% and $security_metric = 0"

mkdir -p "$dir"
chmod 700 "$dir"
api user_tokens/generate -d name=ci-analysis -d type=GLOBAL_ANALYSIS_TOKEN | json_get token >"$dir/analysis"
api user_tokens/generate -d name=ci-api -d type=USER_TOKEN | json_get token >"$dir/api"
mask "$(cat "$dir/analysis")"
mask "$(cat "$dir/api")"
echo "$security_metric" >"$dir/security_metric"
ok "analysis and API tokens written to $dir"
