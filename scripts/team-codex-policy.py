#!/usr/bin/env -S python3 -I -S
"""Launch a team Codex app-server with explicit, role-specific file policy.

The metadata-only preflight identifies inherited MCP names so every one can be
disabled. An empty mcp_servers table does NOT clear inherited server entries.
Never print or persist the effective configuration (it can contain secrets).
"""
import json
import os
from pathlib import Path
import queue
import subprocess
import sys
import threading


def base_flags(role):
    values = {"approval_policy": "never",
              "sandbox_mode": "read-only" if role == "reviewer" else "workspace-write",
              "web_search": "disabled", "sandbox_workspace_write.network_access": False}
    for feature in ("shell_tool", "shell_snapshot", "hooks", "plugins", "remote_plugin",
                    "apps", "multi_agent", "goals", "view_image", "skill_mcp_dependency_install"):
        values["features." + feature] = False
    return flags(values)


def flags(values):
    def toml(value):
        if isinstance(value, dict):
            return "{" + ",".join(json.dumps(key, ensure_ascii=False) + "=" + toml(item)
                                   for key, item in value.items()) + "}"
        return json.dumps(value, ensure_ascii=False)

    result = []
    for key, value in values.items():
        result.extend(["-c", key + "=" + toml(value)])
    return result


def inherited_servers(binary, initial, root):
    process = subprocess.Popen([binary, *initial, "app-server"], cwd=root,
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                               stderr=subprocess.DEVNULL, text=True)
    replies = queue.Queue()

    def read():
        try:
            for line in process.stdout:
                replies.put(json.loads(line))
        finally:
            replies.put(None)

    threading.Thread(target=read, daemon=True).start()

    def request(number, method, params):
        process.stdin.write(json.dumps({"id": number, "method": method, "params": params}) + "\n")
        process.stdin.flush()
        while True:
            reply = replies.get(timeout=20)
            if reply is None:
                raise RuntimeError("Codex configuration preflight exited")
            if reply.get("id") == number:
                if "error" in reply:
                    raise RuntimeError("Codex configuration preflight failed")
                return reply["result"]

    try:
        request(1, "initialize", {"clientInfo": {"name": "ratatoskr-team-policy", "version": "1"},
                                   "capabilities": {"experimentalApi": True}})
        process.stdin.write('{"method":"initialized"}\n')
        process.stdin.flush()
        config = request(2, "config/read", {"includeLayers": False, "cwd": root})["config"]
        return list(config.get("mcp_servers", {}))
    finally:
        process.terminate()
        try:
            process.wait(timeout=2)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


def launch():
    if sys.argv[1:] != ["app-server"]:
        raise RuntimeError("Team policy launcher only supports app-server")
    binary = os.environ["RATA_TEAM_CODEX_BINARY"]
    root = str(Path(os.environ["RATA_TEAM_CODEX_ROOT"]).resolve(strict=True))
    evidence = str(Path(os.environ["RATA_TEAM_CODEX_EVIDENCE"]).resolve(strict=True))
    role = os.environ["RATA_TEAM_CODEX_ROLE"]
    if role not in ("developer", "reviewer"):
        raise RuntimeError("Unknown team role")
    initial = base_flags(role) + flags({"projects": {root: {"trust_level": "trusted"}}})
    names = inherited_servers(binary, initial, root)
    servers = {name: {"enabled": False} for name in names}
    owned = {"enabled": True, "command": sys.executable,
             "args": ["-I", "-S", str(Path(__file__).with_name("team-file-tools.py")),
                            "--root", root, "--role", role, "--evidence", evidence],
             "required": True}
    # No inherited MCP definition may retain transport/env fields under our name.
    # Use a fresh per-process server name rather than merging a configured entry.
    import uuid
    servers["ratatoskr_team_files_" + uuid.uuid4().hex] = owned
    os.chdir(root)
    os.execv(binary, [binary, *initial, *flags({"mcp_servers": servers}), "app-server"])


if __name__ == "__main__":
    try:
        launch()
    except Exception:
        # Avoid echoing config, inherited command arguments or credential values.
        print("Team Codex policy setup failed; no agent turn was started.", file=sys.stderr)
        sys.exit(1)
