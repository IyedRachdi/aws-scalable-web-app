"""Task board: a small Flask app that makes the architecture visible.

Every page shows which EC2 instance and Availability Zone answered, so load
balancing, scaling and failover can be seen in the browser.
"""
import json
import logging
import os
import threading

import boto3
import psycopg
from flask import Flask, jsonify, redirect, render_template, request, url_for

app = Flask(__name__)
app.config["MAX_CONTENT_LENGTH"] = 8 * 1024
log = logging.getLogger("gunicorn.error")

INSTANCE_ID = os.getenv("INSTANCE_ID", "local")
AVAILABILITY_ZONE = os.getenv("AVAILABILITY_ZONE", "local")
MAX_TITLE = 120

_lock = threading.Lock()
_credentials = None
_schema_ready = False


def load_credentials(refresh=False):
    """Read the database login from Secrets Manager and keep it in memory."""
    global _credentials
    with _lock:
        if _credentials is None or refresh:
            if os.getenv("DB_SECRET_ARN"):
                client = boto3.client("secretsmanager", region_name=os.environ["AWS_REGION"])
                secret = client.get_secret_value(SecretId=os.environ["DB_SECRET_ARN"])
                data = json.loads(secret["SecretString"])
                _credentials = (data["username"], data["password"])
            else:  # local development
                _credentials = (os.getenv("DB_USER", "postgres"), os.getenv("DB_PASSWORD", ""))
        return _credentials


def _open(credentials):
    options = {
        "host": os.getenv("DB_HOST", "localhost"),
        "port": os.getenv("DB_PORT", "5432"),
        "dbname": os.getenv("DB_NAME", "appdb"),
        "user": credentials[0],
        "password": credentials[1],
        "sslmode": os.getenv("DB_SSLMODE", "prefer"),
        "connect_timeout": 5,
    }
    if os.getenv("DB_SSLROOTCERT"):
        options["sslrootcert"] = os.environ["DB_SSLROOTCERT"]
    return psycopg.connect(**options)


def connect():
    """Open a connection; if the password was rotated, fetch the new one and retry.

    A new connection per request also means the app finds the new primary by DNS
    straight after an RDS Multi-AZ failover.
    """
    global _schema_ready
    try:
        connection = _open(load_credentials())
    except psycopg.OperationalError as error:
        if "password authentication failed" not in str(error):
            raise
        connection = _open(load_credentials(refresh=True))

    if not _schema_ready:
        # The advisory lock stops several instances creating the table at once.
        connection.execute("SELECT pg_advisory_xact_lock(4242)")
        connection.execute(
            """CREATE TABLE IF NOT EXISTS tasks (
                   id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
                   title VARCHAR(120) NOT NULL,
                   done BOOLEAN NOT NULL DEFAULT FALSE,
                   created_by VARCHAR(40) NOT NULL,
                   created_at TIMESTAMPTZ NOT NULL DEFAULT now())"""
        )
        connection.commit()
        _schema_ready = True
    return connection


@app.context_processor
def server_details():
    return {"instance_id": INSTANCE_ID, "zone": AVAILABILITY_ZONE}


@app.get("/")
def index():
    with connect() as db:
        tasks = db.execute(
            "SELECT id, title, done, created_by FROM tasks ORDER BY done, id DESC LIMIT 50"
        ).fetchall()
    return render_template("index.html", tasks=tasks, max_title=MAX_TITLE)


@app.post("/tasks")
def add_task():
    title = request.form.get("title", "").strip()
    if not title or len(title) > MAX_TITLE or "\x00" in title:
        return render_template("error.html", message=f"A task needs 1 to {MAX_TITLE} characters."), 400
    with connect() as db:
        db.execute("INSERT INTO tasks (title, created_by) VALUES (%s, %s)", (title, INSTANCE_ID))
    return redirect(url_for("index"), 303)


@app.post("/tasks/<int(max=9223372036854775807):task_id>/toggle")
def toggle_task(task_id):
    with connect() as db:
        db.execute("UPDATE tasks SET done = NOT done WHERE id = %s", (task_id,))
    return redirect(url_for("index"), 303)


@app.post("/tasks/<int(max=9223372036854775807):task_id>/delete")
def delete_task(task_id):
    with connect() as db:
        db.execute("DELETE FROM tasks WHERE id = %s", (task_id,))
    return redirect(url_for("index"), 303)


@app.get("/health")
def health():
    """Shallow check for the ALB: is this web server alive?"""
    return jsonify(status="ok", instance=INSTANCE_ID, zone=AVAILABILITY_ZONE)


@app.get("/ready")
def ready():
    """Deep check for Route 53 and deployments: can we also reach the database?"""
    with connect() as db:
        db.execute("SELECT 1")
    return jsonify(status="ready", instance=INSTANCE_ID, zone=AVAILABILITY_ZONE)


@app.errorhandler(psycopg.Error)
def database_error(error):
    log.error("Database error: %s", error)
    message = "The database is not answering. Please try again in a minute."
    return render_template("error.html", message=message), 503
