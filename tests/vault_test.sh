#!/usr/bin/env bash
# Vault checks: the CI job gets exactly the secret it needs, briefly, and nothing more.
# usage: tests/vault_test.sh <root-token-file>   (after ci/vault_up.sh and ci/vault_configure.sh)
# shellcheck source=../ci/lib.sh
. "$(dirname "$0")/../ci/lib.sh"

root_token=$(cat "${1:?usage: tests/vault_test.sh <root-token-file>}")
env_file=$(mktemp)

expect_code() { # expect_code <expected-status> <what> <curl arguments...>
  local want=$1 what=$2 got
  shift 2
  got=$(http_code "$@")
  [ "$got" = "$want" ] || fail "$what: expected HTTP $want, got $got: $(head -c 300 "$HTTP_BODY_FILE")"
  ok "$what -> HTTP $got"
}

expect_login_refused() { # expect_login_refused <what> <role> <jwt>
  local got
  got=$(python3 -c 'import json, sys; print(json.dumps({"role": sys.argv[1], "jwt": sys.argv[2]}))' "$2" "$3" |
    http_code -X POST "$VAULT_ADDR/v1/auth/jwt/login" -d @-)
  case $got in
  400 | 403) ok "refused: $1 -> HTTP $got, Vault says: $(json_get errors.0 <"$HTTP_BODY_FILE")" ;;
  *) fail "$1 was not refused (HTTP $got)" ;;
  esac
}

log "1. The job logs in with its OIDC token and reads the app secret"
"$ROOT/ci/vault_login.sh" "$env_file" 'secret/data/devsecops/app#api_token=NOTES_API_TOKEN'
token=$(sed -n 's/^VAULT_TOKEN=//p' "$env_file")
api_token=$(sed -n 's/^NOTES_API_TOKEN=//p' "$env_file")
[[ $api_token =~ ^[0-9a-f]{64}$ ]] || fail "the app secret does not look like a 64-character hex token"
ok "the app secret is a 64-character random token (not printed)"
[ "$(stat -c %a "$env_file")" = 600 ] || fail "the env file is readable by other users"
ok "the env file is readable only by this user (mode 600)"
lookup=$(curl -fsS -H "X-Vault-Token: $token" "$VAULT_ADDR/v1/auth/token/lookup-self")
ttl=$(json_get data.ttl <<<"$lookup")
((ttl > 0 && ttl <= 600)) || fail "token TTL is ${ttl}s, expected at most 600s"
ok "the token expires by itself in ${ttl}s; policies: $(json_get data.policies <<<"$lookup")"

log "2. The job's token cannot read or change anything else"
auth=(-H "X-Vault-Token: $token")
expect_code 403 "read the production secret" "${auth[@]}" "$VAULT_ADDR/v1/secret/data/devsecops/deploy"
expect_code 403 "overwrite the app secret" "${auth[@]}" -X POST -d '{"data": {"api_token": "x"}}' \
  "$VAULT_ADDR/v1/secret/data/devsecops/app"
expect_code 403 "list all secrets" "${auth[@]}" -X LIST "$VAULT_ADDR/v1/secret/metadata/"
expect_code 403 "give itself a new policy" "${auth[@]}" -X PUT -d '{"policy": "path \"*\" {capabilities = [\"sudo\"]}"}' \
  "$VAULT_ADDR/v1/sys/policies/acl/everything"

log "3. Logins that must be refused"
good_jwt=$("$ROOT/ci/oidc_token.sh" "$JWT_AUDIENCE")
other_audience=$("$ROOT/ci/oidc_token.sh" some-other-service)
mask "$good_jwt"
mask "$other_audience"
expect_login_refused "a token issued for another service (wrong audience)" ci "$other_audience"
expect_login_refused "role deploy from a job outside the production environment" deploy "$good_jwt"
expect_login_refused "a made-up token" ci "eyJhbGciOiJSUzI1NiJ9.eyJyZXBvc2l0b3J5IjoieCJ9.bm90LXNpZ25lZA"

log "4. The setup (root) token no longer works"
expect_code 403 "use the old root token" -H "X-Vault-Token: $root_token" "$VAULT_ADDR/v1/auth/token/lookup-self"

log "5. A leaked job token can be cut off at once"
curl -fsS "${auth[@]}" -X POST "$VAULT_ADDR/v1/auth/token/revoke-self"
expect_code 403 "read the app secret with the revoked token" "${auth[@]}" \
  "$VAULT_ADDR/v1/secret/data/devsecops/app"

rm -f "$env_file"
echo "VAULT TEST PASSED"
