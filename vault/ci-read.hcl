# Policy given to CI jobs that log in with their OIDC identity.
# Read-only, and only the two secrets the pipeline needs.
path "secret/data/devsecops/app" {
  capabilities = ["read"]
}

path "secret/data/devsecops/sonar" {
  capabilities = ["read"]
}
