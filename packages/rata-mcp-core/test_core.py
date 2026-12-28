"""Protocol boundary tests; no SDK, network or user configuration."""
import io
import unittest
from rata_mcp_core import MAX_FRAME, MAX_REPLY, Server, ToolError, decode, encode, text_result, tool


class Backend:
    name = "fixture"

    def tools(self):
        return [tool("echo", "fixture", {"text": {"type": "string"}}, ["text"])]

    def call(self, name, arguments):
        if arguments["text"] == "fail":
            raise ToolError("Refused")
        if arguments["text"] == "large":
            return text_result("x" * MAX_REPLY)
        return text_result(arguments)


class ProtocolTests(unittest.TestCase):
    def setUp(self):
        self.server = Server(Backend())

    def request(self, method, params=None):
        return self.server.dispatch({"jsonrpc": "2.0", "id": 1, "method": method, "params": params or {}})

    def ready(self, version="2025-03-26"):
        reply = self.request("initialize", {"protocolVersion": version, "capabilities": {}, "clientInfo": {"name": "fixture", "version": "1"}})
        self.server.dispatch({"jsonrpc": "2.0", "method": "notifications/initialized"})
        return reply

    def test_lifecycle(self):
        self.assertEqual(self.request("tools/list")["error"]["code"], -32600)
        self.assertEqual(self.ready()["result"]["protocolVersion"], "2025-03-26")
        self.assertEqual(len(self.request("tools/list")["result"]["tools"]), 1)
        self.assertIn("error", self.request("initialize"))
        self.assertEqual(self.request("ping")["result"], {})
        self.assertEqual(self.request("unknown")["error"]["code"], -32601)
        self.assertEqual(Server(Backend()).phase, "new")

    def test_negotiation(self):
        self.assertEqual(self.ready("future")["result"]["protocolVersion"], "2025-11-25")

    def test_validation_and_errors(self):
        self.ready()
        for params in ({"name": "no"}, {"name": "echo"}, {"name": "echo", "arguments": []},
                       {"name": "echo", "arguments": {"text": 3}},
                       {"name": "echo", "arguments": {"text": "yes", "extra": True}}):
            self.assertEqual(self.request("tools/call", params)["error"]["code"], -32602)
        self.assertTrue(self.request("tools/call", {"name": "echo", "arguments": {"text": "fail"}})["result"]["isError"])
        self.assertEqual(self.request("tools/call", {"name": "echo", "arguments": {"text": "large"}})["error"]["code"], -32603)
        self.assertEqual(self.server.dispatch([])["error"]["code"], -32600)
        self.assertEqual(self.server.dispatch({"jsonrpc": "2.0", "id": True, "method": "ping"})["error"]["code"], -32600)
        self.assertIsNone(self.server.dispatch({"jsonrpc": "2.0", "method": "unknown"}))

    def test_real_framing(self):
        output = io.BytesIO()
        self.server.serve(io.BytesIO(b'{bad}\n\xff\n{"x":1,"x":2}\n' + encode({"jsonrpc": "2.0", "id": 9, "method": "ping"}) + b"\n"), output)
        replies = [decode(line) for line in output.getvalue().splitlines()]
        self.assertEqual([r["error"]["code"] for r in replies[:3]], [-32700] * 3)
        self.assertEqual(replies[3]["id"], 9)
        for frame in (b"x" * (MAX_FRAME + 1) + b"\n", b'{}'):
            output = io.BytesIO()
            self.server.serve(io.BytesIO(frame), output)
            self.assertEqual(decode(output.getvalue())["error"]["code"], -32600)

    def test_revision_specific_batches(self):
        self.ready("2025-03-26")
        ping = {"jsonrpc": "2.0", "id": 7, "method": "ping"}
        self.assertEqual(self.server.dispatch([ping, {"jsonrpc": "2.0", "method": "notifications/cancelled"}]),
                         [{"jsonrpc": "2.0", "id": 7, "result": {}}])
        self.assertIsNone(self.server.dispatch([{"jsonrpc": "2.0", "method": "unknown"}]))
        self.assertIn("error", self.server.dispatch([ping] * 17))
        self.assertIn("error", self.server.dispatch([[ping]])[0])
        self.server = Server(Backend())
        self.ready("2025-06-18")
        self.assertIn("error", self.server.dispatch([ping]))

    def test_invalid_json_scalars_recover_on_wire(self):
        invalid = [r'{"jsonrpc":"2.0","id":"\ud800","method":"ping"}',
                   r'{"jsonrpc":"2.0","id":1,"method":"ping","params":{"n":1e400}}']
        output = io.BytesIO()
        frames = "\n".join(invalid).encode("ascii") + b"\n"
        frames += encode({"jsonrpc": "2.0", "id": "🦊", "method": "ping"}) + b"\n"
        self.server.serve(io.BytesIO(frames), output)
        replies = [decode(line) for line in output.getvalue().splitlines()]
        self.assertEqual([reply["error"]["code"] for reply in replies[:2]], [-32700, -32700])
        self.assertEqual(replies[2]["id"], "🦊")


if __name__ == "__main__":
    unittest.main()
