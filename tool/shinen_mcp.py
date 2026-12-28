"""Loopback Streamable HTTP MCP server for the Shinen development bridge."""
import argparse
from collections import deque
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import secrets
import sqlite3
import sys
import threading
import time
from urllib.parse import urlsplit
from urllib.error import HTTPError, URLError
from urllib.request import Request, ProxyHandler, build_opener

VERSIONS = ("2025-11-25", "2025-06-18", "2025-03-26")
MAX_BODY = 2 * 1024 * 1024
STATUS_TOOL = {
    "name": "bridge_status",
    "description": "Check whether the bridge has a live paired app and whether data writes are available.",
    "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
    "annotations": {"readOnlyHint": True, "destructiveHint": False, "openWorldHint": False},
}
HISTORY_TOOL = {
    "name": "bridge_history",
    "description": "Read one page of recent app tool invocations and their metadata.",
    "inputSchema": {"type": "object", "properties": {"page": {"type": "integer", "minimum": 1}},
                    "additionalProperties": False},
    "annotations": {"readOnlyHint": True, "destructiveHint": False, "openWorldHint": False},
}


class InvocationHistory:
    days = 7
    capacity = 1000
    page_size = 20
    _safe_fields = {"id", "target", "kind", "from", "through", "date", "page", "state", "type",
                    "batch_id", "limit", "offset", "timeout_seconds", "paused", "simulate_outage",
                    "start", "profile", "include_analysis", "include_metadata", "include_dependencies"}
    _list_fields = {"day_ids", "months", "years"}
    _identifier = re.compile(r"[A-Za-z0-9][A-Za-z0-9:._-]{0,95}\Z")

    def __init__(self, path=None):
        self.lock = threading.Lock()
        self.db = sqlite3.connect(path or ":memory:", check_same_thread=False)
        with self.db:
            self.db.execute("""CREATE TABLE IF NOT EXISTS invocation (
                id INTEGER PRIMARY KEY, started REAL NOT NULL, payload TEXT NOT NULL)""")

    @classmethod
    def args_summary(cls, name, args):
        summary = {}
        for key, value in list(args.items())[:32]:
            if key in cls._list_fields and isinstance(value, list):
                summary[key] = {"itemCount": len(value)}
            elif key in cls._safe_fields and (value is None or type(value) in (bool, int)):
                summary[key] = value
            elif key in cls._safe_fields and isinstance(value, str) and cls._identifier.fullmatch(value):
                if key != "target" or name != "narrative_sample_start" or args.get("kind") != "hollow":
                    summary[key] = value
            elif key in cls._safe_fields or key in {"text", "content", "query", "title"}:
                summary[key] = {"redacted": True, **({"chars": len(value)} if isinstance(value, str) else {})}
        return summary

    def record(self, name, args, result, started, duration_ms):
        output = result.get("structuredContent", {})
        row = {
            "tool": name if self._identifier.fullmatch(name) else "unknown_tool",
            "startedAt": datetime.fromtimestamp(started, timezone.utc).isoformat(),
            "durationMs": duration_ms,
            "status": "error" if result.get("isError") else "ok",
            "arguments": self.args_summary(name, args),
            "resultKeys": list(output)[:25] if isinstance(output, dict) else [],
        }
        if isinstance(output, dict) and isinstance(output.get("items"), list):
            row["itemCount"] = len(output["items"])
        with self.lock, self.db:
            self.db.execute("INSERT INTO invocation (started, payload) VALUES (?, ?)",
                            (started, json.dumps(row, ensure_ascii=False)))
            self._prune(time.time())

    def _prune(self, now):
        self.db.execute("DELETE FROM invocation WHERE started < ?", (now - self.days * 86400,))
        self.db.execute("""DELETE FROM invocation WHERE id IN (
            SELECT id FROM invocation ORDER BY started DESC, id DESC LIMIT -1 OFFSET ?)""", (self.capacity,))

    def page(self, page):
        if type(page) is not int or page < 1:
            raise ValueError("page must be a positive integer")
        with self.lock, self.db:
            self._prune(time.time())
            total = self.db.execute("SELECT COUNT(*) FROM invocation").fetchone()[0]
            page = min(page, max(1, (total + self.page_size - 1) // self.page_size))
            rows = self.db.execute("""SELECT id, payload FROM invocation
                ORDER BY started DESC, id DESC LIMIT ? OFFSET ?""",
                (self.page_size, (page - 1) * self.page_size)).fetchall()
        return {"items": [{"id": row_id, **json.loads(payload)} for row_id, payload in rows],
                "page": page, "pageSize": self.page_size, "total": total,
                "hasNext": page * self.page_size < total}


class Bridge:
    def __init__(self, history=None):
        self.changed = threading.Condition()
        self.owner = None
        self.seen = 0
        self.page_state = None
        self.runtime = {}
        self.disconnected_reason = "not_paired"
        self.last_gap = None
        self.tools = []
        self.tool_revision = 0
        self.queue = deque()
        self.calls = {}
        self.reload_call = None
        self.reload_revision = None
        self.reload_until = 0
        self.history = history or InvocationHistory()

    def live(self):
        return self.owner is not None and time.monotonic() - self.seen < 30

    def ready(self):
        return self.live() and self.reload_revision is None

    def status(self):
        with self.changed:
            connected = self.ready()
            return {
                "connected": connected,
                "state": ("connected" if connected else
                          self.disconnected_reason if self.owner is None else
                          "reloading" if self.reload_revision is not None and time.monotonic() < self.reload_until else
                          "poll_timeout"),
                "lastPageState": self.page_state,
                **{key: self.runtime.get(key) if connected else None
                   for key in ("appStartedAt", "buildId", "builtAt")},
                "lastRecoveredGapSeconds": self.last_gap,
                "pendingCalls": len(self.calls),
                "writable": connected and any(tool["name"] == "diary_create" for tool in self.tools),
                "lastSeenSecondsAgo": round(time.monotonic() - self.seen, 1) if self.seen else None,
            }

    def read_history(self, page, owner=None):
        with self.changed:
            if not self.ready() or (owner is not None and owner != self.owner):
                return None
        return self.history.page(page)

    def poll(self, owner, tools, wait=False, revision=0, page_state=None, runtime=None):
        with self.changed:
            if self.live() and self.owner != owner:
                return None
            if self.owner == owner and not self.live():
                self.last_gap = round(time.monotonic() - self.seen, 1)
            elif self.owner != owner:
                self.last_gap = None
            if self.owner != owner or not self.live():
                self.queue.clear()
                self.calls.clear()
                self.tool_revision = 0
                self.reload_call = self.reload_revision = None
                self.changed.notify_all()
            if self.reload_revision is not None:
                if revision <= self.reload_revision and time.monotonic() < self.reload_until:
                    return None
                self.reload_revision = None
            data = runtime if isinstance(runtime, dict) else {}
            self.runtime = {}
            for key in ("appStartedAt", "builtAt"):
                stamp = data.get(key)
                if isinstance(stamp, str) and re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,6})?Z", stamp):
                    self.runtime[key] = stamp
            build = data.get("buildId")
            if isinstance(build, str) and re.fullmatch(r"[a-zA-Z0-9_.-]{1,64}", build):
                self.runtime["buildId"] = build
            self.page_state = page_state if page_state in ("visible", "hidden", "native") else None
            self.owner, self.seen = owner, time.monotonic()
            self.set_tools(owner, tools, revision)
            if wait and not self.queue:
                self.changed.wait_for(
                    lambda: self.queue or self.owner != owner or revision < self.tool_revision or self.reload_revision is not None,
                    timeout=12,
                )
            if self.owner != owner:
                return None
            if revision < self.tool_revision or self.reload_revision is not None:
                return {}
            self.seen = time.monotonic()
            while self.queue:
                call_id, name, arguments = self.queue.popleft()
                if call_id in self.calls:
                    if name == "app_reload":
                        self.reload_call = call_id
                    return {"id": call_id, "name": name, "arguments": arguments}
            return {}

    def set_tools(self, owner, tools, revision):
        with self.changed:
            if not self.live() or self.owner != owner:
                return False
            if revision < self.tool_revision:
                return True
            changed = revision != self.tool_revision or tools != self.tools
            if tools != self.tools:
                admitted = {tool["name"] for tool in tools}
                for call_id, name, _ in self.queue:
                    if name not in admitted and call_id in self.calls:
                        self.calls[call_id] = failure("该工具未启用。")
                self.queue = deque(call for call in self.queue if call[1] in admitted)
                self.tools = tools
            self.tool_revision = revision
            if changed:
                self.changed.notify_all()
            return True

    def finish(self, owner, call_id, result):
        with self.changed:
            if not self.live() or owner != self.owner or call_id not in self.calls:
                return False
            if call_id == self.reload_call:
                if result.get("structuredContent", {}).get("reloadAccepted") is True:
                    self.reload_revision = self.tool_revision
                    self.reload_until = time.monotonic() + 30
                self.reload_call = None
            self.calls[call_id] = result
            self.changed.notify_all()
            return True

    def disconnect(self, owner, reason=None):
        with self.changed:
            if owner == self.owner:
                self.disconnected_reason = reason if reason in ("disabled", "access_unavailable") else "disconnected"
                self.owner = None
                self.reload_call = self.reload_revision = None
                self.queue.clear()
                self.calls.clear()
                self.changed.notify_all()

    def invoke(self, name, arguments):
        with self.changed:
            if not self.ready():
                status = self.status()
                return failure({
                    "reloading": "拾年页面正在重新加载，请稍后查询 bridge_status。",
                    "poll_timeout": f"拾年页面已 {status['lastSeenSecondsAgo']} 秒没有轮询，请检查页面是否休眠或连接中断。",
                    "access_unavailable": "拾年已暂停本地访问，请检查应用锁或页面状态。",
                    "disabled": "拾年已关闭 MCP 连接。",
                }.get(status["state"], "拾年尚未配对，或页面已断开。"))
            if name not in {tool["name"] for tool in self.tools}:
                return failure("该工具未启用。")
            if len(self.calls) >= 16:
                return failure("请求过多，请稍后再试。")
            call_id = secrets.token_urlsafe(18)
            self.calls[call_id] = None
            self.queue.append((call_id, name, arguments))
            self.changed.notify_all()
            try:
                self.changed.wait_for(
                    lambda: call_id not in self.calls or self.calls[call_id] is not None,
                    timeout=75,
                )
                result = self.calls.get(call_id)
                return result if result is not None else failure(
                    "拾年未确认请求结果。请先查询当前状态，再决定是否重试。"
                )
            finally:
                self.calls.pop(call_id, None)
                self.queue = deque(call for call in self.queue if call[0] != call_id)


def failure(message):
    return {"content": [{"type": "text", "text": message}], "isError": True}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        # Do not log tokens, arguments or diary content.
        pass

    def setup(self):
        super().setup()
        self.connection.settimeout(10)

    def reply(self, status, value=None, *, cors=False):
        data = b"" if value is None else json.dumps(value, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Cache-Control", "no-store")
        if data:
            self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        if status == 405:
            self.send_header("Allow", "POST")
        if cors and self.headers.get("Origin") == self.server.origin:
            self.send_header("Access-Control-Allow-Origin", self.server.origin)
            self.send_header("Access-Control-Allow-Methods", "POST, OPTIONS")
            self.send_header("Access-Control-Allow-Headers", "Authorization, Content-Type")
            self.send_header("Access-Control-Allow-Private-Network", "true")
            self.send_header("Vary", "Origin")
        self.end_headers()
        if data:
            self.wfile.write(data)

    def accept_origin(self, browser):
        host = self.headers.get("Host", "")
        origin = self.headers.get("Origin")
        return host in {f"127.0.0.1:{self.server.server_port}", f"localhost:{self.server.server_port}"} and (
            origin is None or (browser and origin == self.server.origin)
        )

    def do_OPTIONS(self):
        if self.path.startswith("/bridge/") and self.accept_origin(True):
            self.reply(204, cors=True)
        else:
            self.reply(403)

    def do_GET(self):
        self.reply(405 if self.accept_origin(False) and self.path == "/mcp" else 403)

    def do_POST(self):
        browser = self.path.startswith("/bridge/")
        if not self.accept_origin(browser):
            self.reply(403)
            return
        if self.path not in {"/mcp", "/bridge/poll", "/bridge/tools", "/bridge/finish", "/bridge/disconnect", "/bridge/history"}:
            self.reply(404)
            return
        token = self.server.pair_token if browser else self.server.agent_token
        bearer = self.headers.get("Authorization", "")
        if not secrets.compare_digest(bearer.encode(), f"Bearer {token}".encode()):
            self.reply(401, cors=browser)
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= MAX_BODY or self.headers.get_content_type() != "application/json":
                self.reply(413 if length > MAX_BODY else 400, cors=browser)
                return
            body = json.loads(self.rfile.read(length))
            if not isinstance(body, dict):
                raise ValueError
            if browser:
                self.bridge_request(body)
            else:
                self.mcp_request(body)
        except (ValueError, TypeError, KeyError, TimeoutError):
            self.reply(400, cors=browser)
        except sqlite3.Error:
            self.reply(503, cors=browser)

    def bridge_request(self, body):
        bridge = self.server.bridge
        owner = body["owner"]
        if not isinstance(owner, str) or not owner:
            raise ValueError
        if self.path in {"/bridge/poll", "/bridge/tools"}:
            tools = body["tools"]
            revision = body.get("revision", 0)
            if not isinstance(tools, list) or any(
                not isinstance(item, dict) or not isinstance(item.get("name"), str)
                for item in tools
            ) or type(revision) is not int or revision < 0:
                raise ValueError
            if self.path == "/bridge/tools":
                self.reply(200 if bridge.set_tools(owner, tools, revision) else 409, {}, cors=True)
                return
            call = bridge.poll(owner, tools, wait=body.get("wait") is True, revision=revision,
                               page_state=body.get("pageState"), runtime=body.get("runtime"))
            self.reply(409 if call is None else 200, call, cors=True)
        elif self.path == "/bridge/finish":
            self.reply(200 if bridge.finish(owner, body["id"], body["result"]) else 409, {}, cors=True)
        elif self.path == "/bridge/history":
            history = bridge.read_history(body.get("page", 1), owner)
            self.reply(409 if history is None else 200, history, cors=True)
        else:
            bridge.disconnect(owner, body.get("reason"))
            self.reply(200, {}, cors=True)

    def mcp_request(self, body):
        method, request_id = body.get("method"), body.get("id")
        params = body.get("params", {})
        version = self.headers.get("MCP-Protocol-Version")
        if version is not None and version not in VERSIONS:
            self.reply(400)
            return
        response = {"jsonrpc": "2.0", "id": request_id}
        if body.get("jsonrpc") != "2.0" or not isinstance(method, str) or not isinstance(params, dict):
            response["error"] = {"code": -32600, "message": "Invalid Request"}
        elif "id" not in body:
            self.reply(202)
            return
        elif method == "initialize":
            desired = params.get("protocolVersion")
            response["result"] = {
                "protocolVersion": desired if desired in VERSIONS else VERSIONS[0],
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "shinen-local", "version": "1.0.0"},
                "instructions": "在拾年开发者模式的 MCP 页面配对。只读模式不会提供写入工具。",
            }
        elif method == "ping":
            response["result"] = {}
        elif method == "tools/list":
            bridge = self.server.bridge
            with bridge.changed:
                response["result"] = {"tools": [STATUS_TOOL, *([HISTORY_TOOL, *bridge.tools] if bridge.ready() else [])]}
        elif method == "tools/call" and isinstance(params.get("name"), str) and isinstance(params.get("arguments", {}), dict):
            name = params["name"]
            arguments = params.get("arguments", {})
            bridge = self.server.bridge
            if name == STATUS_TOOL["name"]:
                status = self.server.bridge.status()
                response["result"] = {"structuredContent": status, "content": [
                    {"type": "text", "text": json.dumps(status)}
                ]}
            elif name == HISTORY_TOOL["name"]:
                history = bridge.read_history(arguments.get("page", 1))
                response["result"] = failure("拾年尚未配对，或页面已离线。") if history is None else {
                    "structuredContent": history, "content": [{"type": "text", "text": json.dumps(history, ensure_ascii=False)}],
                }
            else:
                started = time.time()
                timer = time.monotonic()
                result = bridge.invoke(name, arguments)
                response["result"] = result
                try:
                    bridge.history.record(name, arguments, result, started, round((time.monotonic() - timer) * 1000))
                except sqlite3.Error:
                    # An unavailable history file must not change a call's outcome.
                    pass
        elif method == "tools/call":
            response["error"] = {"code": -32602, "message": "Invalid params"}
        else:
            response["error"] = {"code": -32601, "message": "Method not found"}
        self.reply(200, response)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--origin", default="http://127.0.0.1:8080")
    parser.add_argument("--credentials", type=Path, help="Reuse tokens from a file in the local user profile.")
    parser.add_argument("--stdio", action="store_true", help="Connect a standard stdio MCP client to the existing bridge.")
    args = parser.parse_args()
    origin = urlsplit(args.origin)
    if not 1 <= args.port <= 65535 or origin.scheme != "http" or origin.hostname not in {"127.0.0.1", "localhost"} or origin.netloc != args.origin.removeprefix("http://") or origin.username is not None:
        parser.error("Specify a valid port and an HTTP loopback origin, with no URL path.")
    credentials = load_credentials(args.credentials) if args.credentials else None
    if args.stdio:
        if not credentials:
            parser.error("--stdio requires --credentials")
        proxy_stdio(args.port, credentials["agent"])
        return
    with ThreadingHTTPServer(("127.0.0.1", args.port), Handler) as server:
        history_path = args.credentials.with_name('history.sqlite3') if args.credentials else None
        try:
            history = InvocationHistory(history_path)
        except sqlite3.Error:
            history = InvocationHistory()
        server.bridge = Bridge(history)
        server.origin = args.origin
        server.pair_token = credentials["pair"] if credentials else secrets.token_urlsafe(24)
        server.agent_token = credentials["agent"] if credentials else secrets.token_urlsafe(32)
        print(f"MCP URL: http://127.0.0.1:{args.port}/mcp", flush=True)
        if credentials is None:
            print(f"Shinen pairing token: {server.pair_token}", flush=True)
            print(f"MCP bearer token: {server.agent_token}", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


def load_credentials(path):
    if not path.exists():
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("x", encoding="utf-8") as file:
            json.dump({"pair": secrets.token_urlsafe(32), "agent": secrets.token_urlsafe(32)}, file)
        path.chmod(0o600)
    credentials = json.loads(path.read_text(encoding="utf-8-sig"))
    if any(not isinstance(credentials.get(key), str) or len(credentials[key]) < 24
           for key in ("pair", "agent")) or credentials["pair"] == credentials["agent"]:
        raise ValueError("Invalid local MCP credentials.")
    return credentials


def proxy_stdio(port, token):
    opener = build_opener(ProxyHandler({}))
    endpoint = f"http://127.0.0.1:{port}/mcp"
    headers = {"Authorization": f"Bearer {token}", "Content-Type": "application/json",
               "Accept": "application/json, text/event-stream"}
    for line in sys.stdin.buffer:
        try:
            request = json.loads(line)
            if not isinstance(request, dict):
                continue
        except ValueError:
            continue
        try:
            with opener.open(Request(endpoint, data=line, headers=headers), timeout=80) as response:
                reply = response.read()
        except (HTTPError, URLError, TimeoutError):
            if "id" not in request:
                continue
            reply = json.dumps({"jsonrpc": "2.0", "id": request["id"], "error": {
                "code": -32000, "message": "Shinen local bridge is unavailable; check the background process."
            }}).encode()
        if reply:
            sys.stdout.buffer.write(reply.rstrip(b"\r\n") + b"\n")
            sys.stdout.buffer.flush()


if __name__ == "__main__":
    main()
