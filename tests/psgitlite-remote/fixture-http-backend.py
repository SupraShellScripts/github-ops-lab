#!/usr/bin/env python3
"""CI-only loopback adapter for the independent native Git HTTP backend.
Not part of PSGitLite's runtime or a service emulation of GitHub/GitLab.
"""
import argparse
import os
import pathlib
import subprocess
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

parser = argparse.ArgumentParser()
parser.add_argument("--root", required=True, type=pathlib.Path)
parser.add_argument("--port-file", required=True, type=pathlib.Path)
args = parser.parse_args()
root = args.root.resolve()

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *values):
        # Paths in this fixture are synthetic. Do not copy to production logging.
        pass

    def do_GET(self):
        self.serve_git()

    def do_POST(self):
        self.serve_git()

    def serve_git(self):
        uri = urlsplit(self.path)
        allowed = (
            "/github-like/owner/dle.git/",
            "/gitlab-like/group/subgroup/dle.git/",
        )
        if not any(uri.path.startswith(p) for p in allowed):
            self.send_error(404)
            return
        suffix = uri.path.rsplit("/", 1)[-1]
        if suffix not in ("refs", "git-upload-pack", "git-receive-pack"):
            self.send_error(404)
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self.send_error(400)
            return
        if not 0 <= length <= 17825792:
            self.send_error(413)
            return
        if self.headers.get("Authorization"):
            self.send_error(403)
            return
        body = self.rfile.read(length)
        # One-shot synthetic fault controls owned by the disposable test root.
        # No client-provided filesystem paths or arbitrary command execution.
        readback_fault = root / ".fail-next-upload-advertisement"
        if self.command == "GET" and uri.query == "service=git-upload-pack" and readback_fault.is_file():
            readback_fault.unlink()
            self.send_error(503)
            return
        race_fault = root / ".race-next-fetch"
        if self.command == "POST" and suffix == "git-upload-pack" and race_fault.is_file():
            race_fault.unlink()
            raced = root.parent / (uri.path.split("/")[1] + "-raced")
            raced.mkdir()
            (raced / "sentinel.txt").write_text("competing workspace", encoding="ascii")
        env = os.environ.copy()
        env.update({
            "GIT_PROJECT_ROOT": str(root),
            "GIT_HTTP_EXPORT_ALL": "1",
            "PATH_INFO": uri.path,
            "QUERY_STRING": uri.query,
            "REQUEST_METHOD": self.command,
            "CONTENT_TYPE": self.headers.get("Content-Type", ""),
            "CONTENT_LENGTH": str(length),
            "REMOTE_USER": "synthetic-ci",
            "REMOTE_ADDR": "127.0.0.1",
            "SERVER_PROTOCOL": "HTTP/1.1",
        })
        try:
            result = subprocess.run(
                ["git", "http-backend"],
                input=body, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                env=env, timeout=30, check=False,
            )
        except subprocess.TimeoutExpired:
            self.send_error(504)
            return
        if result.returncode:
            self.send_error(500)
            return
        header, separator, payload = result.stdout.partition(b"\r\n\r\n")
        if not separator:
            header, separator, payload = result.stdout.partition(b"\n\n")
        if not separator or len(payload) > 17825792:
            self.send_error(502)
            return
        fields = []
        status = 200
        for line in header.decode("ascii").splitlines():
            key, value = line.split(":", 1)
            if key.lower() == "status":
                status = int(value.strip().split()[0])
            elif key.lower() not in ("content-length", "connection", "transfer-encoding"):
                fields.append((key, value.strip()))
        self.send_response(status)
        for key, value in fields:
            self.send_header(key, value)
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(payload)
        self.close_connection = True

with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
    args.port_file.write_text(str(server.server_port), encoding="ascii")
    server.serve_forever()
