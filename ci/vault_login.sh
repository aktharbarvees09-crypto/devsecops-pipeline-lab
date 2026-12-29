#!/usr/bin/env bash
# Log in to Vault with this job's OIDC identity (no password or token is stored in CI) and
# write the secrets asked for to an env file that only this user can read.
# usage: ci/vault_login.sh <env-file> <path#field=ENV_NAME>...
#   e.g. ci/vault_login.sh /tmp/app.env 'secret/data/devsecops/app#api_token=NOTES_API_TOKEN'
# Env: VAULT_ADDR, JWT_AUDIENCE, VAULT_ROLE (default: ci)
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

out=${1:?usage: ci/vault_login.sh <env-file> <path#field=ENV_NAME>...}
shift
: "${VAULT_ADDR:?VAULT_ADDR is not set}"
role=${VAULT_ROLE:-ci}

jwt=$("$ROOT/ci/oidc_token.sh" "${JWT_AUDIENCE:?JWT_AUDIENCE is not set}")
mask "$jwt"
code=$(python3 -c 'import json, sys; print(json.dumps({"role": sys.argv[1], "jwt": sys.stdin.read().strip()}))' \
  "$role" <<<"$jwt" | http_code -X POST "$VAULT_ADDR/v1/auth/jwt/login" -d @-)
[ "$code" = 200 ] || fail "Vault refused the login as role $role (HTTP $code): $(cat "$HTTP_BODY_FILE")"
token=$(json_get auth.client_token <"$HTTP_BODY_FILE")
mask "$token"
ok "logged in to Vault as role $role: policies $(json_get auth.policies <"$HTTP_BODY_FILE"), token valid for $(json_get auth.lease_duration <"$HTTP_BODY_FILE")s"

umask 077
header=$(mktemp)
printf 'X-Vault-Token: %s\n' "$token" >"$header"
printf 'VAULT_TOKEN=%s\n' "$token" >"$out"
for spec in "$@"; do
  path=${spec%%#*}
  rest=${spec#*#}
  field=${rest%%=*}
  name=${rest#*=}
  value=$(curl -fsS -H @"$header" "$VAULT_ADDR/v1/$path" | json_get "data.data.$field")
  mask "$value"
  printf '%s=%s\n' "$name" "$value" >>"$out"
  ok "read $path ($field) into $name"
done
rm -f "$header"
