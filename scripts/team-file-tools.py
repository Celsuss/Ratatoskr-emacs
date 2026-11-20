#!/usr/bin/env -S python3 -I -S
"""Owned, bounded file tools for team roles. No commands or network tools."""
import argparse
import fnmatch
import json
import os
from pathlib import Path
import tempfile

LIMIT = 256 * 1024
BLOCKED = {".git", ".beads", ".agent-shell", ".codex", ".claude", "__pycache__",
           ".authinfo", ".authinfo.gpg", "auth.json", "credentials.json", "local.el", "custom.el"}


class Files:
    def __init__(self, root, role, evidence=None):
        self.root = Path(root).resolve(strict=True)
        self.role = role
        self.evidence = Path(evidence).resolve(strict=True) if evidence else None

    def path(self, name, write=False):
        if not isinstance(name, str) or not name:
            raise ValueError("Choose a project-relative file path")
        root = self.root
        if name.startswith("@evidence/"):
            if write or self.evidence is None:
                raise ValueError("Evidence is read-only")
            root, name = self.evidence, name[len("@evidence/"):]
        part = Path(name)
        if part.is_absolute() or any(p in BLOCKED or p.startswith(".env") or p == ".." for p in part.parts):
            raise ValueError("Path is outside the allowed files")
        candidate = root / part
        current = root
        for component in part.parts:
            current /= component
            if current.is_symlink():
                raise ValueError("Symlinks are not allowed")
        candidate.resolve().relative_to(root)
        return candidate

    def names(self, pattern="*"):
        if not isinstance(pattern, str):
            raise ValueError("pattern must be a string")
        names = []
        for parent, dirs, files in os.walk(self.root, followlinks=False):
            dirs[:] = sorted(d for d in dirs if d not in BLOCKED and not d.startswith(".env")
                             and not (Path(parent) / d).is_symlink())
            for name in sorted(files):
                relative = (Path(parent) / name).relative_to(self.root).as_posix()
                try:
                    self.path(relative)
                except ValueError:
                    continue
                names.append(relative)
                if len(names) > 2000:
                    raise ValueError("Project has too many files for team file tools")
        return [name for name in names if fnmatch.fnmatchcase(name, pattern)]

    def read(self, path):
        with self.path(path).open("rb") as stream:
            data = stream.read(LIMIT + 1)
        if len(data) > LIMIT:
            raise ValueError("File exceeds the 256 KiB read limit")
        return data.decode("utf-8")

    def call(self, name, args):
        if name == "list_files":
            return {"files": self.names(**args)}
        if name == "read_file":
            return {"text": self.read(**args)}
        if name == "search":
            text = args.get("text")
            if not isinstance(text, str) or not text or len(text) > 200:
                raise ValueError("Choose a literal search string of 1–200 characters")
            matches = []
            for path in self.names(args.get("pattern", "*")):
                try:
                    lines = self.read(path).splitlines()
                except (UnicodeError, ValueError, OSError):
                    continue
                for number, line in enumerate(lines, 1):
                    if text in line:
                        matches.append({"path": path, "line": number, "text": line[:500]})
                    if len(matches) >= 100:
                        return {"matches": matches, "truncated": True}
            return {"matches": matches, "truncated": False}
        if name == "write_file" and self.role == "developer":
            if set(args) != {"path", "text"} or not isinstance(args["text"], str):
                raise ValueError("write_file requires path and text strings")
            data = args["text"].encode("utf-8")
            if len(data) > LIMIT:
                raise ValueError("File exceeds the 256 KiB write limit")
            path = self.path(args["path"], write=True)
            mode = path.stat().st_mode & 0o777 if path.exists() else 0o644
            path.parent.mkdir(parents=True, exist_ok=True)
            descriptor, temporary = tempfile.mkstemp(prefix=".team-write-", dir=path.parent)
            try:
                with os.fdopen(descriptor, "wb") as stream:
                    stream.write(data)
                os.chmod(temporary, mode)
                os.replace(temporary, path)
            finally:
                if os.path.exists(temporary):
                    os.unlink(temporary)
            return {"written": args["path"]}
        raise ValueError("Tool is unavailable for this role")

    def tools(self):
        specs = [("list_files", "List project files", {"pattern": {"type": "string"}}, []),
                 ("read_file", "Read UTF-8 project file, or @evidence/relative-path",
                  {"path": {"type": "string"}}, ["path"]),
                 ("search", "Find literal text in project files",
                  {"text": {"type": "string"}, "pattern": {"type": "string"}}, ["text"])]
        if self.role == "developer":
            specs.append(("write_file", "Write a UTF-8 project source file",
                          {"path": {"type": "string"}, "text": {"type": "string"}}, ["path", "text"]))
        return [{"name": name, "description": description,
                 "annotations": {"readOnlyHint": name != "write_file"},
                 "inputSchema": {"type": "object", "properties": props,
                                 "required": required, "additionalProperties": False}}
                for name, description, props, required in specs]


def serve(files, source, output):
    while True:
        line = source.readline(1024 * 1024 + 1)
        if not line:
            return
        if len(line) > 1024 * 1024:
            return
        request = None
        try:
            request = json.loads(line)
            method, params = request.get("method"), request.get("params", {})
            if "id" not in request:
                continue
            if method == "initialize":
                result = {"protocolVersion": "2024-11-05", "capabilities": {"tools": {}},
                          "serverInfo": {"name": "ratatoskr-team-files", "version": "1"}}
            elif method == "ping":
                result = {}
            elif method == "tools/list":
                result = {"tools": files.tools()}
            elif method == "tools/call":
                try:
                    text = json.dumps(files.call(params["name"], params.get("arguments", {})))
                    result = {"content": [{"type": "text", "text": text}], "isError": False}
                except (ValueError, TypeError, KeyError, OSError, UnicodeError) as error:
                    result = {"content": [{"type": "text", "text": str(error)}], "isError": True}
            else:
                raise ValueError("Unsupported MCP method")
            response = {"jsonrpc": "2.0", "id": request["id"], "result": result}
        except (ValueError, TypeError, AttributeError) as error:
            response = {"jsonrpc": "2.0", "id": request.get("id") if isinstance(request, dict) else None,
                        "error": {"code": -32600, "message": str(error)}}
        output.write(json.dumps(response) + "\n")
        output.flush()


if __name__ == "__main__":
    import sys
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", required=True)
    parser.add_argument("--role", choices=["developer", "reviewer"], required=True)
    parser.add_argument("--evidence")
    options = parser.parse_args()
    serve(Files(options.root, options.role, options.evidence), sys.stdin, sys.stdout)
