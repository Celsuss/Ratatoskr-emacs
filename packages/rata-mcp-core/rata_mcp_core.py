"""Owned, synchronous MCP stdio subset. SPDX-License-Identifier: MIT."""

import json
import sys

MAX_FRAME = 65536
MAX_REPLY = 1048576
VERSIONS = ("2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25")


class ToolError(Exception):
    """An expected, safe-to-display failure of a tool."""


class ProtocolError(Exception):
    def __init__(self, code, message):
        self.code, self.message = code, message


def encode(value):
    return json.dumps(value, ensure_ascii=False, allow_nan=False, separators=(",", ":")).encode("utf-8")


def decode(raw):
    def reject_constant(_):
        raise ValueError("Non-JSON number")

    def object_pairs(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError("Duplicate object key")
            result[key] = value
        return result

    value = json.loads(raw, parse_constant=reject_constant, object_pairs_hook=object_pairs)
    # json.loads accepts unpaired escaped surrogates and exponent overflow.
    # Require the decoded value to be representable as finite UTF-8 JSON before
    # dispatch, including request IDs that are echoed even in error responses.
    encode(value)
    return value


def error_response(identifier, code, message):
    return {"jsonrpc": "2.0", "id": identifier, "error": {"code": code, "message": message}}


def text_result(value, error=False):
    text = value if isinstance(value, str) else encode(value).decode("utf-8")
    return {"content": [{"type": "text", "text": text}], "isError": error}


def validate(arguments, schema):
    """Validate the deliberately small schema vocabulary used by these packages."""
    if not isinstance(arguments, dict):
        raise ProtocolError(-32602, "arguments must be an object")
    properties = schema["properties"]
    if set(arguments) - set(properties) or set(schema.get("required", [])) - set(arguments):
        raise ProtocolError(-32602, "Unknown or missing argument")
    for name, value in arguments.items():
        spec = properties[name]
        kind = spec.get("type", "string")
        valid = ((kind == "string" and isinstance(value, str))
                 or (kind == "boolean" and type(value) is bool)
                 or (kind == "integer" and type(value) is int)
                 or (kind == "number" and type(value) in (int, float))
                 or (kind == "array" and isinstance(value, list)
                     and len(value) <= 100 and all(isinstance(v, str) and len(v) <= 200 for v in value)))
        if not valid:
            raise ProtocolError(-32602, f"Invalid type for {name}")
        if isinstance(value, str) and len(value) > spec.get("maxLength", 20000):
            raise ProtocolError(-32602, f"Argument too long: {name}")
        if "enum" in spec and value not in spec["enum"]:
            raise ProtocolError(-32602, f"Invalid value for {name}")
        if type(value) in (int, float):
            if value < spec.get("minimum", value) or value > spec.get("maximum", value):
                raise ProtocolError(-32602, f"Argument out of range: {name}")


def tool(name, description, properties, required=()):
    return {"name": name, "description": description,
            "annotations": {"readOnlyHint": True, "destructiveHint": False},
            "inputSchema": {"type": "object", "properties": properties,
                            "required": list(required), "additionalProperties": False}}


class Server:
    """One connection; BACKEND supplies name, tools() and call(name, arguments)."""

    def __init__(self, backend):
        self.backend = backend
        self.phase = "new"
        self.version = None

    def dispatch(self, message):
        if isinstance(message, list):
            # The March 2025 revision requires receiving JSON-RPC batches;
            # June 2025 removed them. Bound work and each reply in old sessions.
            if self.version in VERSIONS[2:] or not 1 <= len(message) <= 16:
                return error_response(None, -32600, "Invalid or unsupported batch")
            responses = []
            for request in message:
                response = (error_response(None, -32600, "Nested batch refused")
                            if isinstance(request, list) else self.dispatch(request))
                if response is not None:
                    if len(encode(response)) > (MAX_REPLY - 8192) // 16:
                        response = error_response(response.get("id"), -32603, "Batch reply exceeds limit")
                    responses.append(response)
            return responses or None
        identifier = None
        notification = False
        try:
            if not isinstance(message, dict):
                raise ProtocolError(-32600, "Expected a request object")
            identifier = message.get("id")
            if "id" in message and not (isinstance(identifier, str) or type(identifier) is int):
                identifier = None
                raise ProtocolError(-32600, "Invalid request id")
            if message.get("jsonrpc") != "2.0" or not isinstance(message.get("method"), str):
                raise ProtocolError(-32600, "Invalid JSON-RPC request")
            notification = "id" not in message
            method = message["method"]
            params = message.get("params", {})
            if not isinstance(params, dict):
                raise ProtocolError(-32602, "params must be an object")
            if notification:
                if method == "notifications/initialized" and self.phase == "initializing":
                    self.phase = "ready"
                return None
            if method == "initialize":
                if self.phase != "new":
                    raise ProtocolError(-32600, "Already initialized")
                if (not isinstance(params.get("protocolVersion"), str)
                        or not isinstance(params.get("capabilities"), dict)
                        or not isinstance(params.get("clientInfo"), dict)):
                    raise ProtocolError(-32602, "Invalid initialize parameters")
                version = params["protocolVersion"]
                self.version = version if version in VERSIONS else VERSIONS[-1]
                self.phase = "initializing"
                result = {"protocolVersion": self.version,
                          "capabilities": {"tools": {"listChanged": False}},
                          "serverInfo": {"name": self.backend.name, "version": "1.0.0"}}
            elif method == "ping":
                result = {}
            else:
                if self.phase != "ready":
                    raise ProtocolError(-32600, "Complete initialization first")
                if method == "tools/list":
                    if params.get("cursor") is not None:
                        raise ProtocolError(-32602, "No pagination cursor supported")
                    result = {"tools": self.backend.tools()}
                elif method == "tools/call":
                    name = params.get("name")
                    spec = next((t for t in self.backend.tools() if t["name"] == name), None)
                    if spec is None:
                        raise ProtocolError(-32602, "Unknown tool")
                    arguments = params.get("arguments", {})
                    validate(arguments, spec["inputSchema"])
                    try:
                        result = self.backend.call(name, arguments)
                    except ToolError as error:
                        result = text_result(str(error), True)
                else:
                    raise ProtocolError(-32601, "Method not found")
            response = {"jsonrpc": "2.0", "id": identifier, "result": result}
            if len(encode(response)) > MAX_REPLY:
                raise ProtocolError(-32603, "Reply exceeds limit")
            return response
        except ProtocolError as error:
            return None if notification else error_response(identifier, error.code, error.message)
        except Exception:
            return None if notification else error_response(identifier, -32603, "Internal server error")

    def serve(self, incoming=None, outgoing=None):
        incoming = incoming or sys.stdin.buffer
        outgoing = outgoing or sys.stdout.buffer
        while True:
            frame = incoming.readline(MAX_FRAME + 1)
            if not frame:
                return
            terminal = len(frame) > MAX_FRAME or not frame.endswith(b"\n")
            if terminal:
                response = error_response(None, -32600, "Frame exceeds limit or lacks newline")
            else:
                try:
                    message = decode(frame.decode("utf-8"))
                except (ValueError, UnicodeError, RecursionError):
                    response = error_response(None, -32700, "Invalid JSON or UTF-8")
                else:
                    response = self.dispatch(message)
            if response is not None:
                outgoing.write(encode(response) + b"\n")
                outgoing.flush()
            if terminal:
                return
