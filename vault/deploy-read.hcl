# Policy for production deploy jobs only (role "deploy": the job must run in the
# protected "production" environment).
path "secret/data/devsecops/deploy" {
  capabilities = ["read"]
}
