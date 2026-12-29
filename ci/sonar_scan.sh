#!/usr/bin/env bash
# Run SonarScanner (its Docker image) on a project folder and wait for the quality gate.
# Exits non-zero when the gate fails, which stops the pipeline.
# usage: SONAR_TOKEN=... ci/sonar_scan.sh <project-dir> [-Dsonar.key=value ...]
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

dir=$(cd "${1:?usage: ci/sonar_scan.sh <project-dir> [-D...]}" && pwd)
shift
: "${SONAR_TOKEN:?SONAR_TOKEN is required}"
export SONAR_TOKEN SONAR_HOST_URL=${SONAR_HOST_URL:-http://localhost:9000}

log "SonarScanner on $dir"
# Same path inside and outside the container, so coverage.xml paths still match. The scanner
# runs as this user (to read the code), so its work and cache folders live in the project too.
docker run --rm --network host --user "$(id -u):$(id -g)" \
  -e SONAR_HOST_URL -e SONAR_TOKEN -e SRC_PATH="$dir" -e SONAR_USER_HOME="$dir/.sonar-cache" \
  -e SCANNER_WORKDIR_PATH="$dir/.scannerwork" -v "$dir:$dir" -w "$dir" \
  "$SONAR_SCANNER_IMAGE" -Dsonar.projectBaseDir="$dir" -Dsonar.working.directory="$dir/.scannerwork" "$@"
