"""Loopback-only Atlas Git dashboard. No filesystem routes or command inputs."""
from html import escape
from http.server import BaseHTTPRequestHandler, HTTPServer
from subprocess import check_output
import sys


def git(*args):
    return escape(check_output(["git", "-C", sys.argv[1], *args], text=True, timeout=5))


class Dashboard(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != "/" or self.headers.get("Host") != "127.0.0.1:43827":
            return self.send_error(404)
        try:
            branch = git("status", "--short", "--branch", "--untracked-files=no")
            log = git("log", "-8", "--format=%h  %s")
        except Exception:
            return self.send_error(503)
        body = f"""<!doctype html><meta charset=utf-8><meta http-equiv=refresh content=30>
        <title>Atlas development</title><style>body{{background:#071421;color:#f1f6fa;
        font:16px system-ui;max-width:54rem;margin:8vh auto;padding:1rem}}h2{{color:#79e6ca}}
        pre{{padding:1.3rem;background:#132536;border-radius:1rem;line-height:2;white-space:pre-wrap}}</style>
        <h1>Atlas development</h1><h2>Branch and tracked changes</h2><pre>{branch}</pre>
        <h2>Recent commits</h2><pre>{log}</pre>Updates every 30 seconds""".encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'")
        self.end_headers()
        self.wfile.write(body)


if __name__ == "__main__":
    HTTPServer(("127.0.0.1", 43827), Dashboard).serve_forever()
