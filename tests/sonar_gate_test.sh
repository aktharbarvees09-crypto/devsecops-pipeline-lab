#!/usr/bin/env bash
# The quality gate must block insecure code. Scan a scratch copy of the app with
# tests/planted/planted_sast.py added, and expect the gate to fail on security.
# usage: tests/sonar_gate_test.sh <token-dir>   (run after ci/sonar_up.sh and pytest)
# shellcheck source=../ci/lib.sh
. "$(dirname "$0")/../ci/lib.sh"

dir=${1:?usage: tests/sonar_gate_test.sh <token-dir>}
key=devsecops-pipeline-lab-planted
work=$(mktemp -d)
cp -R "$ROOT/app" "$ROOT/tests" "$ROOT/sonar-project.properties" "$ROOT/coverage.xml" "$work/"
cp "$ROOT/tests/planted/planted_sast.py" "$work/app/"

log "Scanning a copy of the app with planted vulnerabilities (the gate must FAIL)"
if SONAR_TOKEN=$(cat "$dir/analysis") "$ROOT/ci/sonar_scan.sh" "$work" \
  -Dsonar.projectKey=$key -Dsonar.projectName=$key; then
  fail "the quality gate PASSED code with planted vulnerabilities"
fi
ok "the scanner stopped the pipeline: quality gate failed"

python3 "$ROOT/ci/sonar.py" expect-blocked "$key" "$dir"
echo "SONARQUBE GATE TEST PASSED"
