#!/usr/bin/env bash
# Print this CI job's OIDC identity token: a short-lived JWT signed by GitHub or GitLab that
# says which repository, branch and environment the job runs for.
# usage: ci/oidc_token.sh [audience]
#   GitHub: any audience can be asked for (the job needs "permissions: id-token: write").
#   GitLab: the audience is fixed by "id_tokens: VAULT_ID_TOKEN" in .gitlab-ci.yml.
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

audience=${1:-${JWT_AUDIENCE:?JWT_AUDIENCE is not set}}
if [ -n "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ]; then
  curl -fsS -H "Authorization: bearer $ACTIONS_ID_TOKEN_REQUEST_TOKEN" \
    "$ACTIONS_ID_TOKEN_REQUEST_URL&audience=$audience" | json_get value
elif [ -n "${VAULT_ID_TOKEN:-}" ]; then
  printf '%s\n' "$VAULT_ID_TOKEN"
else
  fail "no OIDC token: GitHub needs 'permissions: id-token: write', GitLab needs 'id_tokens: VAULT_ID_TOKEN'"
fi
