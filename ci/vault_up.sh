#!/usr/bin/env bash
# Start a throwaway Vault for this CI job. It is a real server with Raft storage (not dev
# mode), initialised with one key share and unsealed. The root token is written to <file>;
# ci/vault_configure.sh uses it once and then revokes it.
# usage: ci/vault_up.sh <root-token-file>
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

out=${1:?usage: ci/vault_up.sh <root-token-file>}
VAULT_ADDR=${VAULT_ADDR:-http://127.0.0.1:8200}
config='{
  "storage": {"raft": {"path": "/vault/file", "node_id": "ci-1"}},
  "listener": [{"tcp": {"address": "0.0.0.0:8200", "tls_disable": true}}],
  "api_addr": "http://127.0.0.1:8200",
  "cluster_addr": "http://127.0.0.1:8201",
  "disable_mlock": true
}'

log "Starting $VAULT_IMAGE (server mode, Raft storage; TLS is off only because it never leaves this CI machine)"
docker run -d --name vault -p 8200:8200 -e VAULT_LOCAL_CONFIG="$config" "$VAULT_IMAGE" server >/dev/null
not_initialised() { [ "$(http_code "$VAULT_ADDR/v1/sys/health")" = 501 ]; }
wait_for 90 "Vault is running and waiting to be initialised" not_initialised

init=$(curl -fsS -X PUT "$VAULT_ADDR/v1/sys/init" -d '{"secret_shares": 1, "secret_threshold": 1}')
key=$(json_get keys_base64.0 <<<"$init")
root=$(json_get root_token <<<"$init")
mask "$key"
mask "$root"
sealed=$(printf '{"key": "%s"}' "$key" | curl -fsS -X PUT "$VAULT_ADDR/v1/sys/unseal" -d @- | json_get sealed)
[ "$sealed" = False ] || fail "Vault is still sealed"
active() { [ "$(http_code "$VAULT_ADDR/v1/sys/health")" = 200 ]; }
wait_for 90 "Vault is unsealed and active" active

umask 077
printf '%s' "$root" >"$out"
ok "root token saved to $out; the unseal key is thrown away (this Vault lives only for this job)"
