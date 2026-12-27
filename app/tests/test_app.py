"""Runs against a real PostgreSQL (DB_HOST, DB_USER, DB_PASSWORD, DB_NAME)."""
import os
import sys

import psycopg
import pytest

sys.path.insert(0, os.path.dirname(os.path.dirname(__file__)))
import app as web  # noqa: E402


@pytest.fixture()
def client():
    with web.connect() as db:
        db.execute("TRUNCATE tasks RESTART IDENTITY")
    return web.app.test_client()


def test_add_toggle_delete(client):
    assert client.post("/tasks", data={"title": "Pass SAA-C03"}).status_code == 303
    assert b"Pass SAA-C03" in client.get("/").data
    client.post("/tasks/1/toggle")
    assert b"Reopen" in client.get("/").data
    client.post("/tasks/1/delete")
    assert b"No tasks yet" in client.get("/").data


@pytest.mark.parametrize("title", ["", "   ", "x" * 121, "a\x00b"])
def test_rejects_bad_titles(client, title):
    assert client.post("/tasks", data={"title": title}).status_code == 400


def test_input_is_escaped_and_parameterised(client):
    attack = "<script>alert(1)</script>'); DROP TABLE tasks;--"
    client.post("/tasks", data={"title": attack})
    page = client.get("/").data
    assert b"<script>" not in page and b"&lt;script&gt;" in page


def test_health_survives_database_outage_but_ready_does_not(client, monkeypatch):
    def down(_):
        raise psycopg.OperationalError("connection refused")

    monkeypatch.setattr(web, "_open", down)
    assert client.get("/health").status_code == 200
    assert client.get("/ready").status_code == 503
    assert client.get("/").status_code == 503


def test_rotated_password_is_refetched(client, monkeypatch):
    real_open, real_load = web._open, web.load_credentials
    good, refreshes = real_load(), []

    def fake_load(refresh=False):
        refreshes.append(refresh)
        return good if refresh else ("old", "old")

    def fake_open(credentials):
        if credentials == ("old", "old"):
            raise psycopg.OperationalError("password authentication failed for user")
        return real_open(credentials)

    monkeypatch.setattr(web, "load_credentials", fake_load)
    monkeypatch.setattr(web, "_open", fake_open)
    assert client.get("/ready").status_code == 200
    assert refreshes == [False, True]
