# devsecops-pipeline-lab

[![CI](https://github.com/aktharbarvees09-crypto/devsecops-pipeline-lab/actions/workflows/ci.yml/badge.svg)](https://github.com/aktharbarvees09-crypto/devsecops-pipeline-lab/actions/workflows/ci.yml)

A DevSecOps pipeline around a small Notes API (Python, Flask):
- **SonarQube** checks the code (SAST) and its quality gate stops insecure code.
- **OWASP ZAP** attacks the running app (DAST).
- **HashiCorp Vault** supplies the app's secret. Each pipeline job logs in with its own OIDC identity, so **no secret is stored in CI**.

The same scripts run in **GitHub Actions** (`.github/workflows/ci.yml`, runs on every commit) and **GitLab CI** (`.gitlab-ci.yml`).

## The pipeline

```
 test ──────────► sast ───────────────► build ────────► dast
 ruff + Bandit    SonarQube scan        Docker image    app starts with its token from Vault
 pytest ≥ 80%     quality gate:                         ZAP reads openapi.json and attacks
 pip-audit        coverage ≥ 80%                        every endpoint and parameter
                  0 security issues
```

| Stage | What runs | Fails the pipeline when |
|---|---|---|
| Test | ruff (with Bandit security rules), pytest with coverage, pip-audit, shellcheck, yamllint | a test fails, coverage is under 80%, or a dependency has a known vulnerability |
| SAST | SonarQube Community Build 26.12, quality gate `lab-gate` | the gate fails: coverage under 80% or any security issue |
| Secrets | Vault 2.2: JWT auth trusting GitHub's (or GitLab's) OIDC tokens | Vault refuses the job's identity |
| DAST | ZAP 2.17 API scan, authenticated with the Vault token | a FAIL rule in `zap/rules.tsv` fires, or any medium or high risk alert |

## Proving the checks work

A security check that never fails proves nothing. So CI also runs each scanner against deliberately vulnerable code in `tests/planted/`, and expects it to be caught:

| Test | Planted bug | Expected |
|---|---|---|
| `tests/sonar_gate_test.sh` | `requests.get(..., verify=False)` and `tempfile.mktemp()` | quality gate **fails**; rules S4830 and S5445 reported |
| `tests/zap_planted_test.sh` | a search page that pastes the query into SQL and echoes it into HTML | ZAP **fails** the scan with SQL injection and reflected XSS |
| `tests/vault_test.sh` | wrong audience, wrong environment, a made-up token, the old root token | every one is **refused** |

The planted code is never part of the app: the normal scan excludes `tests/planted/`.

## Results (from CI)

| Check | Result |
|---|---|
| Unit tests | 39 passed, **99% coverage** (branches included); pip-audit: no known vulnerabilities |
| SonarQube, the app | quality gate **passed**: coverage 99.4%, 0 security issues, 0 reliability issues, 0 hotspots |
| SonarQube, planted code | quality gate **failed** (2 security issues): S4830 at `planted_sast.py:14`, S5445 at `planted_sast.py:19` |
| Vault | login gives policy `ci-read` and a 600 s token; reading the production secret, overwriting the app secret, listing secrets and creating a policy are all **403** |
| Vault, refused logins | wrong audience: *"audience claim does not match"*; role `deploy` outside production: *"claim "environment" is missing"*; made-up token: *"failed to verify id token signature"*; old root token: **403** |
| ZAP, the app | 120 rules passed; 0 FAIL, 0 medium or high alerts (one Low warning, "Unexpected Content-Type", 3 instances) |
| ZAP, planted app | **failed** with SQL Injection (40018) and Cross Site Scripting Reflected (40012) on `/api/legacy/search` |

**A real finding along the way.** The first scan of the app failed the gate on rule **S4502**, "Make sure disabling CSRF protection is safe here", at `Flask(__name__)`. I reviewed it:
- CSRF works by making a victim's browser send its cookies to the site.
- This API sets no cookies; it accepts only a bearer token in the `Authorization` header.
- Browsers never add that header to cross-site requests by themselves.

So CSRF does not apply here. The line is marked `# NOSONAR` with the reason, and the unit test `test_never_sets_cookies` keeps that reason true: if someone adds cookies later, the test fails.

## Vault: how a job gets its secret without storing one

```
CI job ──(1) OIDC token, signed by GitHub/GitLab──► Vault  auth/jwt/login role=ci
       ◄─(2) Vault token: policy ci-read, 10 min──
       ──(3) read secret/data/devsecops/app──────► API token → app container
```

1. GitHub or GitLab gives every job a signed token that says which repository, branch and environment it runs for. The job has to be allowed to ask for it: `id-token: write` on GitHub, `id_tokens` on GitLab.
2. Vault checks the signature against the provider's public keys, then checks the audience and the bound claims. It hands out a token that can only **read** two paths and expires after 10 minutes.
3. The job reads the API token and starts the app with it. The token is masked in logs and never written to the repository.

Two roles:
- **`ci`**: any job of this repository can use it, and it can read the app secret.
- **`deploy`**: only jobs in the protected `production` environment can use it. `tests/vault_test.sh` shows that an ordinary job is refused.

CI's own Vault is a real server with Raft storage, not dev mode. It is set up by `ci/vault_configure.sh`, and the root token is then revoked.

**Settings for `ci/vault_configure.sh`:**

| Variable | GitHub Actions | GitLab (gitlab.com) |
|---|---|---|
| `JWT_DISCOVERY_URL` | `https://token.actions.githubusercontent.com` | `https://gitlab.com` |
| `JWT_USER_CLAIM` | `repository` | `project_path` |
| `JWT_BOUND_CLAIMS` | `{"repository": "<owner>/<repo>"}` | `{"project_path": "<group>/<project>"}` |
| `JWT_DEPLOY_BOUND_CLAIMS` | `{"repository": "<owner>/<repo>", "environment": "production"}` | `{"project_path": "<group>/<project>", "ref_protected": "true", "environment": "production"}` |
| `JWT_AUDIENCE` | `devsecops-lab-vault` | `devsecops-lab-vault` (must match `id_tokens` in `.gitlab-ci.yml`) |

## GitLab CI

`.gitlab-ci.yml` has four stages: test, sast, build and dast. It calls the same scripts.
- It needs two plain project variables, `VAULT_ADDR` and `SONAR_HOST_URL`.
- The SonarQube token and the app token come from Vault. Jobs log in with `id_tokens` and need no paid GitLab features.

GitHub cannot run GitLab pipelines, so CI checks the file statically with `ci/check_gitlab_ci.py`:
- stages, `needs` and `extends` line up
- every script the jobs call exists
- images are pinned
- Vault jobs have an ID token with the right audience

## The app

`app/main.py` is a Notes API with these endpoints:
- `GET /api/notes`, `GET /api/notes/{id}`, `GET /api/notes/search?q=`
- `POST /api/notes`, which needs the bearer token

It is built to pass the scanners honestly:
- every SQL query uses parameters
- input is validated and request size is limited
- errors are JSON without internal details
- tokens are compared in constant time
- security headers (CSP, nosniff, frame denial, COOP/COEP/CORP) are on every response

The container runs as a non-root user with a read-only file system and no Linux capabilities. `app/openapi.json` describes the API; ZAP reads it, and a unit test checks that it lists every route.

## Run it yourself

You need Docker, Python 3.13 and jq:

```bash
pip install -r requirements-dev.txt
pytest --cov=app --cov-report=xml:coverage.xml        # unit tests
ci/sonar_up.sh /tmp/sonar && SONAR_TOKEN=$(cat /tmp/sonar/analysis) ci/sonar_scan.sh .
```

Vault's OIDC login needs a CI provider's token, so the Vault and ZAP jobs run in CI.

## Layout

```
app/                  Notes API (Flask) and its OpenAPI file
tests/test_app.py     unit tests (pytest)
tests/*_test.sh       SonarQube, Vault, smoke and ZAP tests
tests/planted/        deliberately vulnerable code, used only to prove the scanners catch it
ci/                   pipeline scripts shared by GitHub Actions and GitLab CI
vault/                Vault policies
zap/rules.tsv         which ZAP findings fail the pipeline
versions.env          every pinned image version
```

## Licence

MIT
