import json
import re

import pytest

from app.main import OPENAPI_FILE, SECURITY_HEADERS, create_app

TOKEN = "test-token-0123456789abcdef"


@pytest.fixture
def app(tmp_path):
    return create_app({"DATABASE": str(tmp_path / "notes.db"), "API_TOKEN": TOKEN})


@pytest.fixture
def client(app):
    return app.test_client()


def auth(token=TOKEN):
    return {"Authorization": f"Bearer {token}"}


def test_health_has_security_headers(client):
    response = client.get("/health")
    assert response.status_code == 200
    assert response.get_json() == {"status": "ok"}
    for name, value in SECURITY_HEADERS.items():
        assert response.headers[name] == value


def test_never_sets_cookies(client):
    """The CSRF review in app/main.py relies on this: no cookies, only bearer tokens."""
    responses = [
        client.get("/health"),
        client.get("/api/notes"),
        client.post("/api/notes", json={"title": "x"}, headers=auth()),
        client.post("/api/notes", json={"title": "x"}),
        client.get("/nope"),
    ]
    assert all("Set-Cookie" not in r.headers for r in responses)


@pytest.mark.parametrize("token", ["", "short"])
def test_refuses_to_start_without_a_proper_token(tmp_path, monkeypatch, token):
    monkeypatch.setenv("NOTES_API_TOKEN", token)
    with pytest.raises(RuntimeError, match="NOTES_API_TOKEN"):
        create_app({"DATABASE": str(tmp_path / "notes.db")})


def test_reads_token_from_environment(tmp_path, monkeypatch):
    monkeypatch.setenv("NOTES_API_TOKEN", TOKEN)
    app = create_app({"DATABASE": str(tmp_path / "notes.db")})
    assert app.config["API_TOKEN"] == TOKEN


def test_seeds_one_welcome_note_only_once(app, tmp_path):
    create_app({"DATABASE": str(tmp_path / "notes.db"), "API_TOKEN": TOKEN})
    notes = app.test_client().get("/api/notes").get_json()
    assert [note["title"] for note in notes] == ["welcome"]


@pytest.mark.parametrize("limit", ["0", "101", "abc", "-1", "²", "1" * 5000])
def test_list_rejects_bad_limit(client, limit):
    response = client.get("/api/notes", query_string={"limit": limit})
    assert response.status_code == 400
    assert "limit" in response.get_json()["error"]


def test_list_respects_limit(client):
    for i in range(3):
        client.post("/api/notes", json={"title": f"note {i}"}, headers=auth())
    assert len(client.get("/api/notes?limit=2").get_json()) == 2


def test_get_note_and_not_found(client):
    assert client.get("/api/notes/1").get_json()["title"] == "welcome"
    response = client.get("/api/notes/999")
    assert response.status_code == 404
    assert response.get_json() == {"error": "note not found"}


def test_search_finds_title(client):
    assert [n["title"] for n in client.get("/api/notes/search?q=welc").get_json()] == ["welcome"]


@pytest.mark.parametrize("q", ["welcome' OR '1'='1", "%", "_", "' UNION SELECT 1,2,3 --"])
def test_search_treats_input_as_text_not_sql(client, q):
    response = client.get("/api/notes/search", query_string={"q": q})
    assert response.status_code == 200
    assert response.get_json() == []


@pytest.mark.parametrize("q", ["", "x" * 101])
def test_search_rejects_bad_query(client, q):
    assert client.get("/api/notes/search", query_string={"q": q}).status_code == 400


@pytest.mark.parametrize(
    "headers",
    [
        {},
        auth("wrong-token-0123456789abcdef"),
        {"Authorization": TOKEN},
        {"Authorization": "Basic x"},
    ],
)
def test_create_needs_the_token(client, headers):
    response = client.post("/api/notes", json={"title": "x"}, headers=headers)
    assert response.status_code == 401
    assert response.headers["WWW-Authenticate"].startswith("Bearer")


def test_create_and_read_back(client):
    note_in = {"title": "  shopping ", "body": "milk"}
    response = client.post("/api/notes", json=note_in, headers=auth())
    assert response.status_code == 201
    note = response.get_json()
    assert note["title"] == "shopping"
    assert response.headers["Location"] == f"/api/notes/{note['id']}"
    assert client.get(response.headers["Location"]).get_json() == note


@pytest.mark.parametrize(
    "payload",
    [
        None,
        [],
        {"body": "no title"},
        {"title": ""},
        {"title": "   "},
        {"title": 5},
        {"title": "x" * 101},
        {"title": "ok", "body": 5},
        {"title": "ok", "body": "x" * 2001},
    ],
)
def test_create_validates_input(client, payload):
    kwargs = {"data": "not json"} if payload is None else {"json": payload}
    response = client.post("/api/notes", headers=auth(), **kwargs)
    assert response.status_code == 400
    assert "error" in response.get_json()


def test_large_body_is_refused(client):
    response = client.post("/api/notes", json={"title": "x", "body": "y" * 20000}, headers=auth())
    assert response.status_code == 413
    assert response.headers["Content-Security-Policy"]


def test_unknown_route_and_wrong_method_return_json(client):
    missing = client.get("/nope")
    assert missing.status_code == 404
    assert missing.get_json() == {"error": "not found"}
    wrong = client.delete("/api/notes")
    assert wrong.status_code == 405
    assert "POST" in wrong.headers["Allow"]


def test_unexpected_errors_hide_details(app):
    @app.get("/boom")
    def boom():
        raise ValueError("secret detail")

    response = app.test_client().get("/boom")
    assert response.status_code == 500
    assert response.get_json() == {"error": "internal server error"}
    assert b"secret detail" not in response.data


def test_openapi_documents_every_route(app, client):
    spec = client.get("/openapi.json").get_json()
    assert spec == json.loads(OPENAPI_FILE.read_text())
    documented = {(path, method.upper()) for path, ops in spec["paths"].items() for method in ops}
    served = set()
    for rule in app.url_map.iter_rules():
        if rule.rule.startswith("/static") or rule.rule == "/openapi.json":
            continue
        path = re.sub(r"<(?:\w+:)?(\w+)>", r"{\1}", rule.rule)
        served |= {(path, m) for m in rule.methods - {"HEAD", "OPTIONS"}}
    assert served == documented
