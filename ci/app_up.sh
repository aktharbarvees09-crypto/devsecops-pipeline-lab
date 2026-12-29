#!/usr/bin/env bash
# Start the app container with the API token from Vault (NOTES_API_TOKEN, set by
# ci/vault_login.sh), locked down: read-only file system, no Linux capabilities,
# no privilege escalation. ZAP reaches it as http://app:8080 on the $NETWORK network.
# usage: ci/app_up.sh [image]
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

image=${1:-$APP_IMAGE}
: "${NOTES_API_TOKEN:?NOTES_API_TOKEN must come from Vault (ci/vault_login.sh)}"

docker network inspect "$NETWORK" >/dev/null 2>&1 || docker network create "$NETWORK" >/dev/null
docker rm -f app >/dev/null 2>&1 || true
log "Starting $image as container 'app'"
docker run -d --name app --network "$NETWORK" -e NOTES_API_TOKEN \
  --read-only --tmpfs /tmp --tmpfs /data:mode=1777 \
  --cap-drop ALL --security-opt no-new-privileges \
  "$image" >/dev/null

healthy() {
  docker exec app python -c \
    'import urllib.request; urllib.request.urlopen("http://127.0.0.1:8080/health", timeout=3)'
}
for _ in $(seq 1 30); do
  if healthy >/dev/null 2>&1; then
    ok "the app answers /health"
    exit 0
  fi
  if [ "$(docker inspect -f '{{.State.Running}}' app)" != true ]; then break; fi
  sleep 2
done
docker logs app
fail "the app did not start"
