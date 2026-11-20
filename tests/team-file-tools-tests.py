"""Owned team file tools and Codex launch policy, using temporary fixtures."""
import importlib.util
import io
import json
import os
from pathlib import Path
import tempfile
import tomllib
import unittest
from unittest.mock import patch
import sys

sys.dont_write_bytecode = True

ROOT = Path(__file__).resolve().parents[1]


def load(name, filename):
    spec = importlib.util.spec_from_file_location(name, ROOT / "scripts" / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


files_module = load("team_files", "team-file-tools.py")
policy = load("team_policy", "team-codex-policy.py")


class TeamFilesTests(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory(prefix="team-files-test-")
        self.addCleanup(self.scratch.cleanup)
        self.root = Path(self.scratch.name) / "project"
        self.root.mkdir()
        self.evidence = Path(self.scratch.name) / "evidence"
        self.evidence.mkdir()
        (self.root / "source.py").write_text("one\ntwo\n")
        (self.evidence / "verification.log").write_text("fixture checks passed")
        self.files = files_module.Files(self.root, "developer", self.evidence)

    def test_project_files_and_literal_search(self):
        self.assertEqual(self.files.call("list_files", {}), {"files": ["source.py"]})
        self.assertEqual(self.files.call("read_file", {"path": "source.py"}), {"text": "one\ntwo\n"})
        found = self.files.call("search", {"text": "two"})
        self.assertEqual(found["matches"][0]["line"], 2)
        self.assertFalse(found["truncated"])

    def test_developer_write_preserves_mode(self):
        (self.root / "source.py").chmod(0o755)
        self.files.call("write_file", {"path": "source.py", "text": "changed\n"})
        self.assertEqual((self.root / "source.py").read_text(), "changed\n")
        self.assertEqual((self.root / "source.py").stat().st_mode & 0o777, 0o755)
        self.files.call("write_file", {"path": "tests/new.py", "text": "fixture\n"})
        self.assertEqual((self.root / "tests/new.py").read_text(), "fixture\n")

    def test_reviewer_has_no_write_or_command_tools(self):
        reviewer = files_module.Files(self.root, "reviewer", self.evidence)
        self.assertEqual([t["name"] for t in reviewer.tools()], ["list_files", "read_file", "search"])
        for tool in ("write_file", "execute", "eval", "shell"):
            with self.assertRaises(ValueError):
                reviewer.call(tool, {"path": "source.py", "text": "unwanted"})
        self.assertEqual((self.root / "source.py").read_text(), "one\ntwo\n")

    def test_metadata_escape_and_symlinks_refused(self):
        (self.root / "link").symlink_to(self.evidence, target_is_directory=True)
        for path in ("../evidence/verification.log", str(self.evidence / "verification.log"),
                     ".git/config", ".env", ".codex/config.toml", "link/verification.log"):
            with self.subTest(path=path):
                with self.assertRaises(ValueError):
                    self.files.call("read_file", {"path": path})
                with self.assertRaises(ValueError):
                    self.files.call("write_file", {"path": path, "text": "unwanted"})
        self.assertNotIn("link/verification.log", self.files.names())

    def test_evidence_readonly_and_bounds(self):
        self.assertEqual(self.files.read("@evidence/verification.log"), "fixture checks passed")
        with self.assertRaises(ValueError):
            self.files.call("write_file", {"path": "@evidence/verification.log", "text": "unwanted"})
        large = "x" * (files_module.LIMIT + 1)
        (self.root / "large").write_text(large)
        with self.assertRaises(ValueError):
            self.files.read("large")
        with self.assertRaises(ValueError):
            self.files.call("write_file", {"path": "large", "text": large})

    def test_real_stdio_protocol(self):
        messages = [{"id": 1, "method": "initialize", "params": {}},
                    {"method": "notifications/initialized"},
                    {"id": 2, "method": "tools/list"},
                    {"id": 3, "method": "tools/call", "params": {"name": "read_file", "arguments": {"path": "source.py"}}},
                    {"id": 4, "method": "tools/call", "params": {"name": "shell"}}]
        output = io.StringIO()
        files_module.serve(self.files, io.StringIO("\n".join(map(json.dumps, messages)) + "\n"), output)
        replies = list(map(json.loads, output.getvalue().splitlines()))
        self.assertEqual([r["id"] for r in replies], [1, 2, 3, 4])
        self.assertEqual(replies[0]["result"]["serverInfo"]["name"], "ratatoskr-team-files")
        self.assertFalse(replies[2]["result"]["isError"])
        self.assertTrue(replies[3]["result"]["isError"])

    def test_codex_policy_disables_inheritance_and_keeps_roles(self):
        for role in ("developer", "reviewer"):
            env = {"RATA_TEAM_CODEX_BINARY": "/fixture/codex", "RATA_TEAM_CODEX_ROOT": str(self.root),
                   "RATA_TEAM_CODEX_EVIDENCE": str(self.evidence), "RATA_TEAM_CODEX_ROLE": role}
            with patch.dict(os.environ, env), patch.object(policy.sys, "argv", ["launcher", "app-server"]), \
                 patch.object(policy, "inherited_servers", return_value=["inherited.server"]), \
                 patch.object(policy.os, "chdir"), patch.object(policy.os, "execv") as execute:
                policy.launch()
                binary, args = execute.call_args.args
                self.assertEqual(binary, "/fixture/codex")
                values = dict(item.split("=", 1) for item in args if "=" in item)
                servers = tomllib.loads("mcp_servers=" + values["mcp_servers"])["mcp_servers"]
                self.assertFalse(servers["inherited.server"]["enabled"])
                self.assertEqual(values["features.shell_tool"], "false")
                self.assertEqual(values["features.hooks"], "false")
                self.assertEqual(values["features.apps"], "false")
                self.assertEqual(values["features.multi_agent"], "false")
                self.assertEqual(json.loads(values["sandbox_mode"]), "read-only" if role == "reviewer" else "workspace-write")
                self.assertEqual(json.loads(values["approval_policy"]), "never")
                own = next(v for k, v in servers.items() if k.startswith("ratatoskr_team_files_"))
                self.assertIn(role, own["args"])


if __name__ == "__main__":
    unittest.main()
