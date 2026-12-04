#!/usr/bin/env python3
"""Fixed Emacs MCP bridge. SPDX-License-Identifier: MIT."""

import argparse
import base64
import json
from pathlib import Path
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "rata-mcp-core"))
from rata_mcp_core import MAX_REPLY, Server, ToolError, decode, encode


class Emacs:
    name = "rata-emacs-mcp"

    def __init__(self, socket, scope, client):
        if not Path(socket).is_absolute() or not re.fullmatch(r"[A-Za-z0-9-]{1,128}", scope):
            raise ValueError("Explicit absolute socket and opaque scope required")
        self.socket, self.scope, self.client = socket, scope, client

    def request(self, request):
        payload = base64.b64encode(encode(request)).decode("ascii")
        # Only base64 and restricted scope enter Lisp syntax. No shell, eval
        # option, startup form, or code originating in a tool argument.
        expression = f'(rata-emacs-mcp-request "{self.scope}" "{payload}")'
        try:
            reply = subprocess.run([self.client, "--socket-name", self.socket,
                                    "--alternate-editor=false", "--eval", expression],
                                   stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, timeout=40, check=True)
            if len(reply.stdout) > MAX_REPLY * 2:
                raise ValueError("Oversized bridge reply")
            # Emacs prints an ASCII base64 string as a quoted Lisp string;
            # that restricted string is also valid JSON, with no reader use.
            return decode(base64.b64decode(json.loads(reply.stdout), validate=True).decode("utf-8"))
        except (subprocess.SubprocessError, OSError, ValueError, UnicodeError) as error:
            raise ToolError("Emacs endpoint unavailable or invalid; restart the session after checking its socket") from error

    def tools(self):
        reply = self.request({"method": "tools/list"})
        if reply.get("isError"):
            raise ToolError(reply["content"][0]["text"])
        return reply["tools"]

    def call(self, name, arguments):
        return self.request({"method": "tools/call", "name": name, "arguments": arguments})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--socket", required=True)
    parser.add_argument("--server-id", required=True)
    parser.add_argument("--emacsclient", required=True)
    args = parser.parse_args()
    Server(Emacs(args.socket, args.server_id, args.emacsclient)).serve()


if __name__ == "__main__":
    main()
