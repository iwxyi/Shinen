"""Serve the isolated Flutter probe until Edge reports its result."""
import subprocess
import sys
import time
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import unquote


class Probe(SimpleHTTPRequestHandler):
    def do_GET(self):
        if self.path.startswith("/THEME_MEDIA_"):
            self.server.result = unquote(self.path[1:])
            self.send_response(204)
            self.end_headers()
        else:
            super().do_GET()


root = Path("build/theme-media-smoke").resolve()
with ThreadingHTTPServer(("127.0.0.1", 0), lambda *args: Probe(*args, directory=str(root))) as server:
    server.result = None
    server.timeout = 0.25
    browser = subprocess.Popen([
        sys.argv[1], "--headless", "--no-first-run", "--disable-extensions",
        "--disable-sync", "--disable-background-networking",
        f"--user-data-dir={root.parent / 'edge-theme-smoke'}",
        f"http://127.0.0.1:{server.server_port}/",
    ], creationflags=subprocess.CREATE_NO_WINDOW, stderr=subprocess.DEVNULL)
    try:
        deadline = time.monotonic() + 60
        while not server.result and time.monotonic() < deadline and browser.poll() is None:
            server.handle_request()
        if server.result != "THEME_MEDIA_OK":
            sys.exit(server.result or "No response from browser")
        print(server.result)
    finally:
        browser.kill()
        browser.wait()
