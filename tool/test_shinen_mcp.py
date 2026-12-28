import json
from pathlib import Path
from tempfile import TemporaryDirectory
import threading
import time
import unittest
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from shinen_mcp import Bridge, Handler, InvocationHistory, ThreadingHTTPServer


class ShinenMcpTest(unittest.TestCase):
    def setUp(self):
        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        server.bridge = Bridge()
        server.origin = "http://127.0.0.1:8080"
        server.agent_token = "agent-secret"
        server.pair_token = "browser-secret"
        self.server = server
        self.url = f"http://127.0.0.1:{server.server_port}"
        threading.Thread(target=server.serve_forever, daemon=True).start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.server.bridge.history.db.close()

    def post(self, path, body, token, origin=None):
        headers = {"Content-Type": "application/json", "Authorization": f"Bearer {token}"}
        if origin:
            headers["Origin"] = origin
        req = Request(self.url + path, data=json.dumps(body).encode(), headers=headers)
        try:
            response = urlopen(req, timeout=3)
        except HTTPError as error:
            with error:
                return error.code, None
        with response:
            data = response.read()
            return response.status, json.loads(data) if data else None

    def rpc(self, method, params=None):
        return self.post("/mcp", {"jsonrpc": "2.0", "id": 1, "method": method,
                                 "params": params or {}}, "agent-secret")

    def test_runtime_tracks_paired_build_and_clears_on_legacy_poll(self):
        data = {"appStartedAt": "2026-12-28T03:30:00.123456Z", "buildId": "abc123",
                "builtAt": "2026-12-28T03:25:00.000Z"}
        body = {"owner": "tab-a", "tools": [], "runtime": {**data, "extra": "discard"}}
        def status():
            return self.rpc("tools/call", {"name": "bridge_status"})[1]["result"]["structuredContent"]
        self.assertIsNone(status()["appStartedAt"])
        self.assertEqual(self.post("/bridge/poll", body, "browser-secret", self.server.origin)[0], 200)
        result = status()
        self.assertEqual({k: result[k] for k in data}, data)
        self.assertNotIn("extra", result)
        del body["runtime"]
        self.assertEqual(self.post("/bridge/poll", body, "browser-secret", self.server.origin)[0], 200)
        self.assertIsNone(status()["buildId"])

    def test_updates_catalog_without_repairing_and_ignores_a_stale_poll(self):
        reader = {"name": "diary_get"}
        writer = {"name": "diary_create"}
        browser = {"owner": "tab-a", "tools": [reader], "revision": 1}

        def update(path, **changes):
            return self.post(path, {**browser, **changes}, "browser-secret", self.server.origin)[0]

        def listed():
            return [item["name"] for item in self.rpc("tools/list")[1]["result"]["tools"]]

        self.assertEqual(update("/bridge/poll"), 200)
        self.assertEqual(update("/bridge/tools", owner="tab-b", tools=[reader, writer], revision=2), 409)
        self.assertEqual(update("/bridge/tools", tools=[reader, writer], revision=2), 200)
        self.assertIn("diary_create", listed())
        self.assertTrue(self.rpc("tools/call", {"name": "bridge_status"})[1]["result"]["structuredContent"]["writable"])
        self.assertEqual(update("/bridge/tools", revision=3), 200)
        self.assertEqual(update("/bridge/poll", tools=[reader, writer], revision=2), 200)
        self.assertNotIn("diary_create", listed())
        self.assertTrue(self.rpc("tools/call", {"name": "diary_create"})[1]["result"]["isError"])
        self.assertEqual(self.server.bridge.owner, "tab-a")

    def test_expired_background_tab_recovers_without_replaying_calls(self):
        bridge = self.server.bridge
        self.assertEqual(bridge.status()["state"], "not_paired")
        tools = [{"name": "queue_status"}]
        bridge.poll("tab", tools, page_state="hidden")
        bridge.seen -= 120
        self.assertEqual(bridge.status()["state"], "poll_timeout")
        self.assertEqual(bridge.status()["lastPageState"], "hidden")
        self.assertTrue(bridge.invoke("queue_status", {})["isError"])
        self.assertEqual(bridge.poll("tab", tools, page_state="visible"), {})
        self.assertGreaterEqual(bridge.status()["lastRecoveredGapSeconds"], 120)
        self.assertTrue(bridge.status()["connected"])
        bridge.disconnect("tab", "access_unavailable")
        self.assertEqual(bridge.status()["state"], "access_unavailable")
        self.assertFalse(bridge.status()["connected"])

    def test_reload_wakes_a_poll_from_the_previous_revision(self):
        bridge = self.server.bridge
        tools = [{"name": "diary_get"}]
        bridge.poll("tab-a", tools, revision=1)
        result = []
        started = threading.Event()

        def old_poll():
            with bridge.changed:
                started.set()
                result.append(bridge.poll("tab-a", tools, wait=True, revision=1))

        worker = threading.Thread(target=old_poll, daemon=True)
        worker.start()
        self.assertTrue(started.wait(1))
        self.assertEqual(bridge.poll("tab-a", tools, revision=2), {})
        worker.join(1)
        self.assertEqual(result, [{}])

    def test_app_reload_rejects_stale_polls_until_new_page_registers(self):
        bridge = self.server.bridge
        tools = [{"name": "app_reload"}, {"name": "diary_get"}]
        bridge.poll("tab-a", tools, revision=1)
        bridge.reload_call = "reload"
        bridge.calls["reload"] = None
        self.assertTrue(bridge.finish("tab-a", "reload", {"structuredContent": {"reloadAccepted": True}}))
        self.assertFalse(bridge.status()["connected"])
        self.assertTrue(bridge.invoke("diary_get", {"id":"one"})["isError"])
        self.assertIsNone(bridge.poll("tab-a", tools, revision=1))
        self.assertEqual(bridge.poll("tab-a", tools, revision=2), {})
        self.assertTrue(bridge.status()["connected"])

    def test_mcp_calls_the_paired_browser_and_respects_origin_and_tokens(self):
        status, init = self.rpc("initialize", {"protocolVersion": "2025-06-18"})
        self.assertEqual((status, init["result"]["protocolVersion"]), (200, "2025-06-18"))
        status, _ = self.post("/mcp", {"jsonrpc": "2.0", "method": "notifications/initialized"}, "agent-secret")
        self.assertEqual(status, 202)
        self.assertEqual([item["name"] for item in self.rpc("tools/list")[1]["result"]["tools"]], ["bridge_status"])
        tool = {"name": "diary_get", "inputSchema": {"type": "object"}}
        browser = {"owner": "tab-a", "tools": [tool]}
        self.assertEqual(self.post("/bridge/poll", browser, "agent-secret", self.server.origin)[0], 401)
        self.assertEqual(self.post("/bridge/poll", browser, "browser-secret", "http://outside.invalid")[0], 403)
        self.assertEqual(self.post("/bridge/poll", browser, "browser-secret", self.server.origin)[0], 200)
        self.assertEqual(self.post("/bridge/poll", {**browser, "owner": "tab-b"}, "browser-secret", self.server.origin)[0], 409)
        self.assertEqual(self.rpc("tools/list")[1]["result"]["tools"][2:], [tool])
        calls = []
        poller = threading.Thread(target=lambda: calls.append(
            self.post("/bridge/poll", {**browser, "wait": True}, "browser-secret", self.server.origin)))
        poller.start()
        replies = []
        worker = threading.Thread(target=lambda: replies.append(
            self.rpc("tools/call", {"name": "diary_get", "arguments": {"id": "one"}})))
        worker.start()
        poller.join(3)
        status, call = calls[0]
        self.assertEqual(status, 200)
        self.assertEqual(call["arguments"], {"id": "one"})
        result = {"content": [{"type": "text", "text": "local test source"}]}
        self.assertEqual(self.post("/bridge/finish", {"owner": "tab-a", "id": call["id"], "result": result},
                                   "browser-secret", self.server.origin)[0], 200)
        worker.join(3)
        self.assertEqual(replies[0][1]["result"], result)
        self.assertEqual(self.post("/bridge/history", {"owner": "tab-b"}, "browser-secret", self.server.origin)[0], 409)
        history = self.rpc("tools/call", {"name": "bridge_history"})[1]["result"]["structuredContent"]
        self.assertEqual(history["items"][0]["tool"], "diary_get")
        self.assertEqual(history["items"][0]["arguments"], {"id": "one"})
        self.assertTrue(self.rpc("tools/call", {"name": "diary_delete"})[1]["result"]["isError"])
        self.post("/bridge/disconnect", {"owner": "tab-a"}, "browser-secret", self.server.origin)
        self.assertEqual([item["name"] for item in self.rpc("tools/list")[1]["result"]["tools"]], ["bridge_status"])

    def test_history_keeps_twenty_per_page_and_redacts_diary_content(self):
        history = self.server.bridge.history
        now = time.time()
        history.record("old", {}, {}, now - 8 * 86400, 1)
        self.assertEqual(history.page(1)["total"], 0)
        for index in range(InvocationHistory.capacity + 1):
            history.record("diary_update", {"id": f"entry-{index}", "content": "private diary"},
                           {"structuredContent": {"entry": {"content": "private diary"}}}, now, 4)
        first = history.page(1)
        last = history.page(999)
        self.assertEqual(first["total"], 1000)
        self.assertEqual(first["items"][0]["arguments"]["id"], "entry-1000")
        self.assertEqual(first["items"][0]["arguments"]["content"], {"redacted": True, "chars": 13})
        self.assertNotIn("private diary", json.dumps(first))
        self.assertEqual(len(first["items"]), 20)
        self.assertTrue(first["hasNext"])
        self.assertEqual(last["page"], 50)
        self.assertEqual(last["items"][-1]["arguments"]["id"], "entry-1")
        self.assertFalse(last["hasNext"])

    def test_history_survives_bridge_restart(self):
        with TemporaryDirectory() as folder:
            path = Path(folder) / "history.sqlite3"
            first = InvocationHistory(path)
            first.record("queue_status", {}, {}, time.time(), 9)
            first.db.close()
            second = InvocationHistory(path)
            self.assertEqual(second.page(1)["items"][0]["tool"], "queue_status")
            second.db.close()
