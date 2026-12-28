"""Real stdio/emacsclient/socket boundary in a disposable Emacs instance."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest


class BridgeTests(unittest.TestCase):
    def test_session_socket_is_unique_per_emacs(self):
        """Two running instances create and address their own local sockets."""
        emacs = os.environ.get("RATA_MCP_TEST_EMACS") or shutil.which("emacs")
        client = os.environ.get("RATA_MCP_TEST_CLIENT") or shutil.which("emacsclient")
        package = Path(__file__).resolve().parent
        config = package.parents[1]
        processes = []
        with tempfile.TemporaryDirectory(prefix="rata-mcp-instances-") as temporary:
            root = Path(temporary)
            try:
                sockets = []
                for index in range(2):
                    ready = root / f"ready{index}"
                    fixture = root / f"fixture{index}.el"
                    setup = ('(setq server-use-tcp t server-name "existing-tcp" server-auth-dir server-socket-dir)\n(server-start)'
                             if index else "")
                    fixture.write_text(''';;; -*- lexical-binding: t; -*-
(require 'rata-agent-api)
(require 'server)
(require 'rata-emacs-mcp)
(setq server-socket-dir %s)
%s
(rata-emacs-mcp-register-server
 :id "fixture-scope" :tools (list (list (lambda () (number-to-string (emacs-pid)))
                                      :id "identity" :description "Fixture instance")))
(with-temp-file %s
  (let* ((noninteractive nil) (original server-process) (tcp server-use-tcp)
         (socket (rata-agent-api--ensure-local-server)))
    (unless (and (eq original server-process) (eq tcp server-use-tcp)
                 (equal socket (rata-agent-api--ensure-local-server)))
      (error "Existing server changed or owned socket was not reused"))
    (insert socket)))
(while t (accept-process-output nil 0.05))
''' % (json.dumps(str(root)), setup, json.dumps(str(ready))))
                    process = subprocess.Popen(
                        [emacs, "-Q", "--batch", "-L", str(config / "lisp"),
                         "-L", str(package), "-l", str(fixture)], cwd=root,
                        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                    processes.append(process)
                    deadline = time.monotonic() + 15
                    while not ready.exists():
                        if process.poll() is not None:
                            self.fail(process.stderr.read().decode())
                        if time.monotonic() > deadline:
                            self.fail("Session-time socket not ready")
                        time.sleep(0.05)
                    sockets.append(ready.read_text())
                self.assertNotEqual(*sockets)
                self.assertFalse((root / "server").exists())
                for process, socket in zip(processes, sockets):
                    messages = [
                        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
                            "protocolVersion": "2025-03-26", "capabilities": {}, "clientInfo": {}}},
                        {"jsonrpc": "2.0", "method": "notifications/initialized"},
                        {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {
                            "name": "identity", "arguments": {}}}]
                    result = subprocess.run(
                        [sys.executable, "-I", str(package / "stdio.py"), "--socket=" + socket,
                         "--server-id=fixture-scope", "--emacsclient=" + client],
                        input="".join(json.dumps(m) + "\n" for m in messages),
                        text=True, capture_output=True, timeout=10, check=True)
                    reply = json.loads(result.stdout.splitlines()[-1])
                    self.assertEqual(reply["result"]["content"][0]["text"], str(process.pid))
                    self.assertIsNone(process.poll())
            finally:
                for process in processes:
                    process.terminate()
                    try:
                        process.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait(timeout=5)
                    process.stdout.close()
                    process.stderr.close()

    def test_generated_session_entry_dispatch_and_retirement(self):
        """Use the real provider's command/args, tools and scope lifecycle."""
        emacs = os.environ.get("RATA_MCP_TEST_EMACS") or shutil.which("emacs")
        config = Path(__file__).resolve().parents[2]
        with tempfile.TemporaryDirectory(prefix="rata-mcp-provider-") as temporary:
            root = Path(temporary)
            ready = root / "entry.json"
            fixture = root / "fixture.el"
            fixture.write_text(''';;; -*- lexical-binding: t; -*-
(require 'rata-agent-api)
(require 'server)
(load %s nil t)
(setq server-socket-dir %s)
(rata-test-api--with-context
  (cl-labels ((entry ()
                (let ((noninteractive nil))
                  (with-current-buffer lead
                    (cl-letf (((symbol-function 'rata-agent-api--project-root) (lambda () root)))
                      (car (rata-agent-api--mcp-provider)))))))
    (let ((initial (entry)))
      (unless initial (error "Provider failed to generate an Emacs entry"))
      (fset 'rata-fixture-replace (lambda () (entry)))
      (fset 'rata-fixture-close (lambda () (kill-buffer lead)))
      (with-temp-file %s
        (insert (json-encode (list :entry initial :source (buffer-name source)
                                  :foreign (buffer-name foreign)))))
      (while t (accept-process-output nil 0.05)))))
''' % (json.dumps(str(config / "tests/agent-api-tests.el")),
       json.dumps(str(root)), json.dumps(str(ready))))
            process = subprocess.Popen(
                [emacs, "-Q", "--batch", "-L", str(config / "lisp"), "-l", str(fixture)],
                cwd=root, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            try:
                deadline = time.monotonic() + 15
                while not ready.exists():
                    if process.poll() is not None:
                        self.fail(process.stderr.read().decode())
                    if time.monotonic() > deadline:
                        self.fail("Provider entry not ready")
                    time.sleep(0.05)
                data = json.loads(ready.read_text())
                entry = data["entry"]
                self.assertEqual(entry["name"], "emacs")
                self.assertIn("-I", entry["args"])
                options = dict(argument[2:].split("=", 1) for argument in entry["args"]
                               if argument.startswith("--"))

                def run():
                    messages = [
                        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
                            "protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {}}},
                        {"jsonrpc": "2.0", "method": "notifications/initialized"},
                        {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
                        {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {
                            "name": "buffer_tail", "arguments": {"name": data["source"], "lines": 2}}},
                        {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {
                            "name": "buffer_tail", "arguments": {"name": data["foreign"]}}}]
                    result = subprocess.run(
                        [entry["command"], *entry["args"]], cwd="/tmp",
                        input="".join(json.dumps(message) + "\n" for message in messages),
                        text=True, capture_output=True, timeout=15, check=True)
                    return [json.loads(line) for line in result.stdout.splitlines()]

                for _ in range(2):
                    replies = run()
                    tools = replies[1]["result"]["tools"]
                    self.assertEqual(len(tools), 10)
                    spawn = next(tool for tool in tools if tool["name"] == "agent_spawn")
                    self.assertFalse(spawn["annotations"]["readOnlyHint"])
                    self.assertEqual(spawn["inputSchema"]["properties"]["prompt"]["maxLength"], 50000)
                    self.assertFalse(replies[2]["result"]["isError"])
                    self.assertEqual(json.loads(replies[2]["result"]["content"][0]["text"])["text"], "two\nthree\n")
                    self.assertTrue(replies[3]["result"]["isError"])
                client_command = [options["emacsclient"], "-s", options["socket"], "-a", "false", "-e"]
                replaced = subprocess.run(
                    [*client_command, "(json-encode (rata-fixture-replace))"],
                    capture_output=True, text=True, check=True, timeout=5)
                replacement = json.loads(json.loads(replaced.stdout))
                self.assertNotEqual(entry["args"], replacement["args"])
                self.assertIn("error", run()[1])
                entry = replacement
                self.assertIn("result", run()[1])
                subprocess.run([*client_command, "(rata-fixture-close)"],
                               capture_output=True, check=True, timeout=5)
                self.assertIn("error", run()[1])
            finally:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=5)
                process.stdout.close()
                process.stderr.close()

    def test_socket_reconnect_revoke_and_shutdown(self):
        emacs = os.environ.get("RATA_MCP_TEST_EMACS") or shutil.which("emacs")
        client = os.environ.get("RATA_MCP_TEST_CLIENT") or shutil.which("emacsclient")
        self.assertIsNotNone(emacs, "Emacs required; no install attempted")
        self.assertIsNotNone(client, "emacsclient required; no install attempted")
        package = Path(__file__).resolve().parent
        with tempfile.TemporaryDirectory(prefix="rata-mcp-socket-") as temporary:
            root = Path(temporary)
            # Only owned source files: no Elpaca, site-packages, .pyc or cache.
            copied = root / "clean packages with spaces"
            for component in ("rata-emacs-mcp", "rata-mcp-core"):
                shutil.copytree(package.parent / component, copied / component,
                                ignore=shutil.ignore_patterns("__pycache__", "*.pyc", "*.elc"))
            package = copied / "rata-emacs-mcp"
            socket = root / "fixture"
            fixture = root / "fixture.el"
            # Paths are JSON quoted, which is also valid Elisp for these
            # temporary paths. No test reads from user-emacs-directory.
            fixture.write_text(''';;; -*- lexical-binding: t; -*-
(require 'server)
(require 'rata-emacs-mcp)
(setq server-socket-dir %s server-name "fixture")
(rata-emacs-mcp-register-server
 :id "fixture-scope" :tools (list (list (lambda (text) (concat "owned:" text))
                                      :id "echo" :description "Fixture")))
(server-start)
(with-temp-file %s (insert "ready"))
(while t (accept-process-output nil 0.05))
''' % (json.dumps(str(root)), json.dumps(str(root / "ready"))))
            process = subprocess.Popen([emacs, "-Q", "--batch", "-L", str(package), "-l", str(fixture)],
                                       cwd=root, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            try:
                deadline = time.monotonic() + 15
                while not (root / "ready").exists():
                    if process.poll() is not None:
                        self.fail(process.stderr.read().decode())
                    if time.monotonic() > deadline:
                        self.fail("Temporary Emacs failed to start socket")
                    time.sleep(0.05)

                def run(scope="fixture-scope"):
                    messages = [{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-03-26", "capabilities": {}, "clientInfo": {}}},
                                {"jsonrpc": "2.0", "method": "notifications/initialized"},
                                {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
                                {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "echo", "arguments": {"text": "räv\n\"(kill-emacs)"}}}]
                    result = subprocess.run([sys.executable, "-I", str(package / "stdio.py"), "--socket=" + str(socket),
                                             "--server-id=" + scope, "--emacsclient=" + client], cwd="/tmp",
                                            input="".join(json.dumps(m) + "\n" for m in messages), text=True,
                                            capture_output=True, timeout=10, check=True)
                    return [json.loads(line) for line in result.stdout.splitlines()]

                for _ in range(2):  # Fresh stdio handshakes, same logical scope.
                    replies = run()
                    self.assertEqual(replies[-1]["result"]["content"][0]["text"], 'owned:räv\n"(kill-emacs)')
                    self.assertIsNone(process.poll())
                self.assertIn("error", run("foreign-scope")[-1])
                subprocess.run([client, "-s", str(socket), "-a", "false", "-e", '(rata-emacs-mcp-unregister-server "fixture-scope")'],
                               check=True, capture_output=True, timeout=5)
                self.assertIn("error", run()[-1])
            finally:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=5)
                process.stdout.close()
                process.stderr.close()
            self.assertIsNotNone(process.returncode)


if __name__ == "__main__":
    unittest.main()
