#!/usr/bin/env bash
# One-time Vault setup for the pipeline. In a company a Vault admin runs this once;
# here CI runs it against its throwaway Vault. It creates:
#   - a KV v2 secrets engine at secret/ holding the app's API token (random, made here)
#   - the policies in vault/ci-read.hcl and vault/deploy-read.hcl
#   - JWT auth that trusts the CI provider's OIDC tokens, with two roles:
#       ci      any pipeline job of this repository        -> policy ci-read
#       deploy  only jobs in the "production" environment  -> policy deploy-read
#
# Env: VAULT_ADDR, VAULT_TOKEN (admin token), JWT_DISCOVERY_URL, JWT_AUDIENCE, JWT_USER_CLAIM,
#      JWT_BOUND_CLAIMS, JWT_DEPLOY_BOUND_CLAIMS (JSON objects; see the README for GitHub
#      and GitLab values). REVOKE_TOKEN_AFTER=true revokes VAULT_TOKEN when done.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

for var in VAULT_ADDR VAULT_TOKEN JWT_DISCOVERY_URL JWT_AUDIENCE JWT_USER_CLAIM \
  JWT_BOUND_CLAIMS JWT_DEPLOY_BOUND_CLAIMS; do
  [ -n "${!var:-}" ] || fail "$var is not set"
done

vault_api() {
  local method=$1 path=$2
  shift 2
  curl -fsS -X "$method" -H "X-Vault-Token: $VAULT_TOKEN" "$VAULT_ADDR/v1/$path" "$@"
}

log "Secrets engine and policies"
vault_api POST sys/mounts/secret -d '{"type": "kv", "options": {"version": "2"}}'
for name in ci-read deploy-read; do
  jq -Rs '{policy: .}' "$ROOT/vault/$name.hcl" | vault_api PUT "sys/policies/acl/$name" -d @-
done
ok "KV v2 engine at secret/, policies ci-read and deploy-read"

log "JWT auth: trust OIDC tokens from $JWT_DISCOVERY_URL"
vault_api POST sys/auth/jwt -d '{"type": "jwt", "description": "CI jobs log in with their OIDC identity"}'
jq -n --arg url "$JWT_DISCOVERY_URL" '{oidc_discovery_url: $url, bound_issuer: $url}' |
  vault_api POST auth/jwt/config -d @-

make_role() { # make_role <name> <policy> <bound-claims-json>
  jq -n --arg aud "$JWT_AUDIENCE" --arg claim "$JWT_USER_CLAIM" --arg policy "$2" --argjson bound "$3" \
    '{role_type: "jwt", user_claim: $claim, bound_audiences: [$aud], bound_claims: $bound,
      token_policies: [$policy], token_ttl: "10m", token_max_ttl: "15m"}' |
    vault_api POST "auth/jwt/role/$1" -d @-
  ok "role $1 -> policy $2, only for tokens with audience $JWT_AUDIENCE and claims $3"
}
make_role ci ci-read "$JWT_BOUND_CLAIMS"
make_role deploy deploy-read "$JWT_DEPLOY_BOUND_CLAIMS"

log "Secrets"
put_secret() { # put_secret <path> <json-body-on-stdin>
  local body
  body=$(cat)
  for _ in 1 2 3 4 5; do
    if printf '%s' "$body" | vault_api POST "secret/data/$1" -d @- >/dev/null 2>&1; then return 0; fi
    sleep 2 # a new KV v2 engine needs a moment before the first write
  done
  fail "could not write secret/$1"
}
api_token=$(openssl rand -hex 32)
mask "$api_token"
jq -n --arg t "$api_token" '{data: {api_token: $t}}' | put_secret devsecops/app
echo '{"data": {"note": "production only"}}' | put_secret devsecops/deploy
ok "secret/devsecops/app (a new random API token, never printed) and secret/devsecops/deploy"

if [ "${REVOKE_TOKEN_AFTER:-false}" = true ]; then
  vault_api POST auth/token/revoke-self >/dev/null
  ok "admin token revoked: from now on only OIDC logins get in"
fi
