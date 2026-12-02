"""Real Codex policy metadata smoke; isolated home, no auth or inference calls."""
import argparse
import json
import os
from pathlib import Path
import queue
import subprocess
import tempfile
import threading
import time


def check(binary, role):
    launcher = Path(__file__).resolve().parents[1] / "scripts/team-codex-policy.py"
    with tempfile.TemporaryDirectory(prefix="team-codex-smoke-") as directory:
        scratch = Path(directory)
        home, project, evidence = (scratch / name for name in ("home", "project", "evidence"))
        for path in (home, project, evidence):
            path.mkdir()
        (home / "config.toml").write_text('model_provider="fixture"\nmodel="fixture-model"\n[model_providers.fixture]\nname="Fixture"\nbase_url="http://127.0.0.1:9/v1"\nwire_api="responses"\nrequires_openai_auth=false\n[mcp_servers.user_fixture]\ncommand="/usr/bin/false"\n[features]\nhooks=true\nshell_tool=true\napps=true\nmulti_agent=true\n')
        subprocess.run(["git", "init", "-q", str(project)], check=True,
                       env={"PATH": os.environ["PATH"], "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"})
        (project / ".codex").mkdir()
        (project / ".codex/config.toml").write_text('[mcp_servers."project.fixture"]\ncommand="/usr/bin/false"\n')
        env = {"PATH": os.environ["PATH"], "HOME": str(home), "CODEX_HOME": str(home),
               "RATA_TEAM_CODEX_BINARY": binary, "RATA_TEAM_CODEX_ROOT": str(project),
               "RATA_TEAM_CODEX_EVIDENCE": str(evidence), "RATA_TEAM_CODEX_ROLE": role}
        process = subprocess.Popen([str(launcher), "app-server"], cwd=project, env=env,
                                   stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, text=True)
        replies = queue.Queue()

        def read():
            for line in process.stdout:
                replies.put(json.loads(line))
            replies.put(None)

        threading.Thread(target=read, daemon=True).start()

        def request(number, method, params):
            process.stdin.write(json.dumps({"id": number, "method": method, "params": params}) + "\n")
            process.stdin.flush()
            while True:
                reply = replies.get(timeout=30)
                if reply is None:
                    raise AssertionError("Policy launcher exited: " + process.stderr.read()[-1000:])
                if reply.get("id") == number:
                    assert "error" not in reply, reply.get("error")
                    return reply["result"]

        try:
            request(1, "initialize", {"clientInfo": {"name": "team-policy-smoke", "version": "1"},
                                       "capabilities": {"experimentalApi": True}})
            process.stdin.write('{"method":"initialized"}\n')
            process.stdin.flush()
            config = request(2, "config/read", {"includeLayers": False, "cwd": str(project)})["config"]
            servers = config["mcp_servers"]
            for name in ("user_fixture", "project.fixture"):
                assert servers[name]["enabled"] is False, name
            owned = [server for name, server in servers.items() if name.startswith("ratatoskr_team_files_")]
            assert len(owned) == 1 and owned[0]["enabled"] is True
            assert role in owned[0]["args"]
            for feature in ("shell_tool", "hooks", "plugins", "apps", "multi_agent", "goals"):
                assert config["features"][feature] is False, feature
            assert config["sandbox_mode"] == ("read-only" if role == "reviewer" else "workspace-write")
            assert config["approval_policy"] == "never"
            assert config["web_search"] == "disabled"
            # Create metadata only: never send turn/start or contact a model.
            # The fixture provider cannot reach any external API even on failure.
            thread = request(3, "thread/start", {"cwd": str(project), "ephemeral": True})["thread"]["id"]
            deadline = time.monotonic() + 20
            while True:
                status = request(4, "mcpServerStatus/list", {"threadId": thread})
                live = [entry for entry in status["data"] if entry["name"].startswith("ratatoskr_team_files_")]
                if live and live[0]["tools"]:
                    break
                assert time.monotonic() < deadline, "Owned MCP tools did not initialize"
                time.sleep(0.1)
            expected = {"list_files", "read_file", "search"}
            if role == "developer":
                expected.add("write_file")
            assert set(live[0]["tools"]) == expected, set(live[0]["tools"])
            print(role + ": native policy, inherited MCP exclusion and owned file tools PASS")
        finally:
            process.terminate()
            try:
                process.wait(timeout=2)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--codex", default=os.environ.get("RATA_TEAM_CODEX_TEST_BINARY"))
    args = parser.parse_args()
    if not args.codex:
        parser.error("Supply an existing Codex binary with --codex or RATA_TEAM_CODEX_TEST_BINARY")
    for selected in ("developer", "reviewer"):
        check(args.codex, selected)
