#!/usr/bin/env bash
# Smoke test of the running container before ZAP attacks it: the app uses the token from
# Vault, refuses requests without it, and sends its security headers.
# The checks run inside the container, so they work the same on GitHub and GitLab (dind).
# shellcheck source=../ci/lib.sh
. "$(dirname "$0")/../ci/lib.sh"

log "Smoke test of the running app"
docker exec -i app python - <<'EOF'
import json
import os
import urllib.error
import urllib.request

BASE = "http://127.0.0.1:8080"


def call(method, path, body=None, token=None):
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request(BASE + path, data=data, method=method, headers=headers)
    try:
        with urllib.request.urlopen(request, timeout=5) as response:
            return response.status, response.headers
    except urllib.error.HTTPError as error:
        return error.code, error.headers


token = os.environ["NOTES_API_TOKEN"]
checks = [
    ("GET /health", call("GET", "/health")[0], 200),
    ("POST without a token", call("POST", "/api/notes", {"title": "x"})[0], 401),
    ("POST with a wrong token", call("POST", "/api/notes", {"title": "x"}, "w" * 64)[0], 401),
    ("POST with the Vault token", call("POST", "/api/notes", {"title": "smoke"}, token)[0], 201),
]
failed = False
for name, got, want in checks:
    print(f"{'ok' if got == want else 'FAIL'}: {name} -> HTTP {got}")
    failed |= got != want
headers = call("GET", "/health")[1]
for name in ("Content-Security-Policy", "X-Content-Type-Options", "X-Frame-Options"):
    present = name in headers
    print(f"{'ok' if present else 'FAIL'}: header {name}: {headers.get(name)}")
    failed |= not present
raise SystemExit(1 if failed else 0)
EOF
echo "SMOKE TEST PASSED"
