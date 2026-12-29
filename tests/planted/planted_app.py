"""Deliberately vulnerable copy of the app for the ZAP test. Never deployed.

It adds a "legacy" search page with two classic bugs:
  - the query is pasted into SQL text (SQL injection)
  - the query is echoed into HTML without escaping (reflected cross-site scripting)
tests/zap_planted_test.sh expects ZAP to find both.
"""

import json
import sqlite3

from flask import Response, request

from app.main import OPENAPI_FILE, create_app, db

app = create_app()


@app.get("/api/legacy/search")
def legacy_search():
    q = request.args.get("q", "")
    try:
        sql = "SELECT id, title FROM notes WHERE title = '" + q + "'"
        rows = db().execute(sql).fetchall()
    except sqlite3.Error as error:
        return Response(f"<html><body>Database error for {q}: {error}</body></html>", status=500)
    items = "".join(f"<li>{row['title']}</li>" for row in rows)
    html = f"<html><body><h1>Results for {q}</h1><ul>{items}</ul></body></html>"
    return Response(html, mimetype="text/html")


SPEC = json.loads(OPENAPI_FILE.read_text())
SPEC["paths"]["/api/legacy/search"] = {
    "get": {
        "summary": "Legacy search page",
        "parameters": [
            {
                "name": "q",
                "in": "query",
                "required": True,
                "schema": {"type": "string"},
                "example": "welcome",
            }
        ],
        "responses": {"200": {"description": "HTML results"}},
    }
}
app.view_functions["openapi"] = lambda: Response(json.dumps(SPEC), mimetype="application/json")
