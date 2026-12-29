"""Notes API: the small service that the pipeline tests, scans and attacks.

The API token comes from HashiCorp Vault when the app starts (NOTES_API_TOKEN).
It is never stored in the repository or in the CI settings.
"""

from __future__ import annotations

import hmac
import logging
import os
import sqlite3
from contextlib import closing
from pathlib import Path

from flask import Flask, Response, current_app, g, jsonify, request
from werkzeug.exceptions import HTTPException, MethodNotAllowed

OPENAPI_FILE = Path(__file__).with_name("openapi.json")
MAX_TITLE = 100
MAX_BODY = 2000
MAX_LIMIT = 100
MIN_TOKEN_LENGTH = 16

SECURITY_HEADERS = {
    "Content-Security-Policy": "default-src 'none'; frame-ancestors 'none'; form-action 'none'",
    "X-Content-Type-Options": "nosniff",
    "X-Frame-Options": "DENY",
    "Referrer-Policy": "no-referrer",
    "Permissions-Policy": "camera=(), geolocation=(), microphone=()",
    "Cache-Control": "no-store",
    "Cross-Origin-Resource-Policy": "same-origin",
    "Cross-Origin-Opener-Policy": "same-origin",
    "Cross-Origin-Embedder-Policy": "require-corp",
}

log = logging.getLogger(__name__)


class ApiError(Exception):
    """An error that is safe to show to the client."""

    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = status
        self.message = message


def create_app(config: dict | None = None) -> Flask:
    # SonarQube S4502 (no CSRF protection) reviewed: the API authenticates only with a bearer
    # token in the Authorization header and never sets cookies, and browsers do not add that
    # header to cross-site requests by themselves, so CSRF does not apply.
    # tests/test_app.py::test_never_sets_cookies keeps this true.
    app = Flask(__name__)  # NOSONAR
    app.config.update(
        DATABASE=os.environ.get("NOTES_DB", "notes.db"),
        API_TOKEN=os.environ.get("NOTES_API_TOKEN", ""),
        MAX_CONTENT_LENGTH=16 * 1024,
    )
    app.config.update(config or {})
    if len(app.config["API_TOKEN"]) < MIN_TOKEN_LENGTH:
        raise RuntimeError(
            f"NOTES_API_TOKEN must be at least {MIN_TOKEN_LENGTH} characters "
            "(the pipeline reads it from Vault)"
        )
    init_db(app.config["DATABASE"])
    register_routes(app)
    register_handlers(app)
    return app


def connect(path: str) -> sqlite3.Connection:
    conn = sqlite3.connect(path)
    conn.row_factory = sqlite3.Row
    return conn


def init_db(path: str) -> None:
    with closing(connect(path)) as conn, conn:
        conn.execute(
            "CREATE TABLE IF NOT EXISTS notes ("
            "id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, body TEXT NOT NULL)"
        )
        conn.execute(
            "INSERT INTO notes (title, body) SELECT ?, ? WHERE NOT EXISTS (SELECT 1 FROM notes)",
            ("welcome", "First note, created at start-up."),
        )


def db() -> sqlite3.Connection:
    if "db" not in g:
        g.db = connect(current_app.config["DATABASE"])
    return g.db


def parse_limit(raw: str) -> int:
    if not (raw.isascii() and raw.isdigit() and len(raw) <= 3) or not 1 <= int(raw) <= MAX_LIMIT:
        raise ApiError(400, f"limit must be a whole number from 1 to {MAX_LIMIT}")
    return int(raw)


def validate_note(data: object) -> tuple[str, str]:
    if not isinstance(data, dict):
        raise ApiError(400, "body must be a JSON object")
    title = data.get("title")
    body = data.get("body", "")
    if not isinstance(title, str) or not 1 <= len(title.strip()) <= MAX_TITLE:
        raise ApiError(400, f"title must be text of 1 to {MAX_TITLE} characters")
    if not isinstance(body, str) or len(body) > MAX_BODY:
        raise ApiError(400, f"body must be text of at most {MAX_BODY} characters")
    return title.strip(), body


def require_token() -> None:
    scheme, _, given = request.headers.get("Authorization", "").partition(" ")
    expected = current_app.config["API_TOKEN"]
    if scheme.lower() != "bearer" or not hmac.compare_digest(given.encode(), expected.encode()):
        raise ApiError(401, "missing or invalid bearer token")


def like_pattern(text: str) -> str:
    """Match `text` anywhere in a title, treating % and _ as ordinary characters."""
    escaped = text.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
    return f"%{escaped}%"


def register_routes(app: Flask) -> None:
    @app.get("/health")
    def health():
        return jsonify(status="ok")

    @app.get("/openapi.json")
    def openapi():
        return Response(OPENAPI_FILE.read_text(encoding="utf-8"), mimetype="application/json")

    @app.get("/api/notes")
    def list_notes():
        limit = parse_limit(request.args.get("limit", "20"))
        rows = (
            db()
            .execute("SELECT id, title, body FROM notes ORDER BY id LIMIT ?", (limit,))
            .fetchall()
        )
        return jsonify([dict(row) for row in rows])

    @app.get("/api/notes/<int:note_id>")
    def get_note(note_id: int):
        row = db().execute("SELECT id, title, body FROM notes WHERE id = ?", (note_id,)).fetchone()
        if row is None:
            raise ApiError(404, "note not found")
        return jsonify(dict(row))

    @app.get("/api/notes/search")
    def search_notes():
        q = request.args.get("q", "")
        if not 1 <= len(q) <= MAX_TITLE:
            raise ApiError(400, f"q must be 1 to {MAX_TITLE} characters")
        rows = (
            db()
            .execute(
                "SELECT id, title, body FROM notes WHERE title LIKE ? ESCAPE '\\' "
                "ORDER BY id LIMIT 50",
                (like_pattern(q),),
            )
            .fetchall()
        )
        return jsonify([dict(row) for row in rows])

    @app.post("/api/notes")
    def create_note():
        require_token()
        title, body = validate_note(request.get_json(silent=True))
        conn = db()
        cursor = conn.execute("INSERT INTO notes (title, body) VALUES (?, ?)", (title, body))
        conn.commit()
        response = jsonify(id=cursor.lastrowid, title=title, body=body)
        response.status_code = 201
        response.headers["Location"] = f"/api/notes/{cursor.lastrowid}"
        return response


def error_response(status: int, message: str) -> Response:
    response = jsonify(error=message)
    response.status_code = status
    if status == 401:
        response.headers["WWW-Authenticate"] = 'Bearer realm="notes"'
    return response


def register_handlers(app: Flask) -> None:
    @app.after_request
    def add_security_headers(response: Response) -> Response:
        response.headers.update(SECURITY_HEADERS)
        return response

    @app.teardown_appcontext
    def close_db(_error: BaseException | None) -> None:
        conn = g.pop("db", None)
        if conn is not None:
            conn.close()

    @app.errorhandler(ApiError)
    def api_error(error: ApiError):
        return error_response(error.status, error.message)

    @app.errorhandler(HTTPException)
    def http_error(error: HTTPException):
        response = error_response(error.code or 500, (error.name or "error").lower())
        if isinstance(error, MethodNotAllowed) and error.valid_methods:
            response.headers["Allow"] = ", ".join(sorted(error.valid_methods))
        return response

    @app.errorhandler(Exception)
    def unexpected_error(_error: Exception):
        log.exception("unhandled error")
        return error_response(500, "internal server error")
