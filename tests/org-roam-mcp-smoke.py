#!/usr/bin/env python3
"""Real org-roam MCP over stdio, using only a disposable corpus/database.

Supply RATA_ORG_ROAM_MCP_PYTHON (an existing environment with the server and
SDK 1 installed). Optional RATA_ORG_ROAM_MCP_SOURCE overrides the import root
for a cached/public source checkout. This script installs nothing and passes
no inherited credentials, note paths or home directory to the server.
"""

import json
import os
from pathlib import Path
import queue
import sqlite3
import subprocess
import tempfile
import threading
import time


def smoke(python, source=None, *, console=False):
    """Initialize, list tools and search one fixture note through real MCP."""
    with tempfile.TemporaryDirectory(prefix="rata-roam-smoke-") as temporary:
        root = Path(temporary)
        notes = root / "notes"
        notes.mkdir()
        note = notes / "fixture.org"
        note.write_text(":PROPERTIES:\n:ID: fixture-book\n:END:\n#+title: Fixture Book\n")
        database = root / "fixture.db"
        with sqlite3.connect(database) as connection:
            connection.executescript(
                "CREATE TABLE nodes (id TEXT, file TEXT, level INTEGER, pos INTEGER, "
                "todo TEXT, priority TEXT, scheduled TEXT, deadline TEXT, title TEXT, "
                "properties TEXT, olp TEXT);"
                "CREATE TABLE tags (node_id TEXT, tag TEXT);"
                "CREATE TABLE aliases (node_id TEXT, alias TEXT);"
            )
            connection.execute(
                "INSERT INTO nodes VALUES (?, ?, 0, 1, NULL, NULL, NULL, NULL, ?, NULL, NULL)",
                ('"fixture-book"', f'"{note}"', '"Fixture Book"'),
            )
        environment = {
            "PATH": "/usr/bin:/bin",
            "HOME": str(root),
            "ORG_ROAM_DIR": str(notes),
            "ORG_ROAM_DB_PATH": str(database),
            # Fail closed if a caller accidentally supplies the Emacs-backed
            # namesake package instead of the intended SQLite implementation.
            "EMACS_SERVER_FILE": str(root / "no-emacs-server"),
            "EMACS_SOCKET_NAME": str(root / "no-emacs-socket"),
            "PYTHONNOUSERSITE": "1",
            "PYTHONDONTWRITEBYTECODE": "1",
        }
        if source:
            environment["PYTHONPATH"] = str(Path(source).resolve())
        # Preserve the virtualenv path: resolving its symlink would select the
        # base interpreter and discard the installed environment.
        command = [str(Path(python).absolute()), "-m", "org_roam_mcp.server"]
        if console:
            command[1:] = ["-c", "from org_roam_mcp.server import main; raise SystemExit(main())"]
        with (root / "stderr.log").open("w+") as stderr:
            child = subprocess.Popen(
                command, cwd=root, env=environment, stdin=subprocess.PIPE,
                stdout=subprocess.PIPE, stderr=stderr, text=True, bufsize=1,
            )
            replies = queue.Queue()

            def read_output():
                for line in child.stdout:
                    replies.put(line)
                replies.put(None)

            reader = threading.Thread(target=read_output, daemon=True)
            reader.start()

            def send(method, params, identifier=None):
                message = {"jsonrpc": "2.0", "method": method, "params": params}
                if identifier is not None:
                    message["id"] = identifier
                child.stdin.write(json.dumps(message) + "\n")
                child.stdin.flush()

            def request(identifier, method, params):
                send(method, params, identifier)
                deadline = time.monotonic() + 20
                while True:
                    try:
                        line = replies.get(timeout=max(0.01, deadline - time.monotonic()))
                    except queue.Empty as error:
                        raise TimeoutError(f"MCP {method} did not reply in 20 seconds") from error
                    if line is None:
                        raise RuntimeError("Server closed stdout before replying")
                    reply = json.loads(line)
                    if reply.get("id") == identifier:
                        if "error" in reply:
                            raise RuntimeError(reply["error"])
                        return reply["result"]
                    if time.monotonic() >= deadline:
                        raise TimeoutError("Server did not reply in 20 seconds")

            try:
                result = request(1, "initialize", {
                    "protocolVersion": "2024-11-05", "capabilities": {},
                    "clientInfo": {"name": "rata-fixture", "version": "1"},
                })
                assert result["serverInfo"]["name"] == "org-roam-mcp", result
                send("notifications/initialized", {})
                tools = request(2, "tools/list", {})["tools"]
                names = {tool["name"] for tool in tools}
                assert {"search_nodes", "get_node", "get_backlinks"} <= names, names
                result = request(3, "tools/call", {
                    "name": "search_nodes", "arguments": {"query": "Fixture Book", "limit": 1},
                })
                assert not result.get("isError"), result
                data = json.loads(result["content"][0]["text"])
                assert data["count"] == 1, data
                assert data["results"][0]["title"] == "Fixture Book", data
                print("PASS real MCP initialize, tools/list, fixture-only search_nodes")
            except Exception as error:
                stderr.flush()
                stderr.seek(0)
                raise RuntimeError(f"{error}\n{stderr.read(8000)}") from error
            finally:
                if child.poll() is None:
                    child.terminate()
                try:
                    child.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    child.kill()
                    child.wait(timeout=2)
                child.stdin.close()
                reader.join(timeout=2)
                child.stdout.close()


if __name__ == "__main__":
    import argparse

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--python", default=os.getenv("RATA_ORG_ROAM_MCP_PYTHON"))
    parser.add_argument("--source", default=os.getenv("RATA_ORG_ROAM_MCP_SOURCE"))
    parser.add_argument("--console", action="store_true", help="reproduce the broken console entry point")
    arguments = parser.parse_args()
    if not arguments.python:
        parser.error("Supply an existing Python environment; this test never installs packages")
    smoke(arguments.python, arguments.source, console=arguments.console)
