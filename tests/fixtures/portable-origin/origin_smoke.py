#!/usr/bin/env python3
"""Public-only Linux Unix socket and reverse-proxy smoke; generated test data."""
import contextlib
import errno
import grp
import http.client
import http.server
import json
import os
from pathlib import Path
import pwd
import secrets
import shutil
import socket
import socketserver
import subprocess
import sys
import tempfile
import threading
import time

def run_as(uid, gid, *args):
    return dict(args=args, user=uid, group=gid, extra_groups=[])

def origin(directory):
    directory = Path(directory)
    counter = directory / "counter"
    counter.write_text("0")
    counter.chmod(0o600)
    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass
        def do_GET(self):
            counter.write_text(str(int(counter.read_text()) + 1))
            payload = json.dumps({
                "authorization_present": "Authorization" in self.headers,
                "forwarded_user_present": "X-Forwarded-User" in self.headers,
            }).encode()
            self.send_response(500 if self.path == "/error" else 200)
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
    with socketserver.UnixStreamServer(str(directory / "origin.sock"), Handler) as server:
        (directory / "origin.sock").chmod(0o660)
        server.serve_forever()

def probe(path, kind):
    try:
        if kind == "connect":
            with socket.socket(socket.AF_UNIX) as s:
                s.settimeout(3)
                s.connect(path)
        else:
            with open(path, "rb") as f:
                f.read(1)
    except OSError as e:
        return 10 if e.errno == errno.EACCES else 11
    return 0

def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]

def main():
    if os.geteuid() != 0:
        raise RuntimeError("requires disposable root execution")
    ids = []
    for value in range(21000, 22000):
        try:
            pwd.getpwuid(value)
        except KeyError:
            try:
                grp.getgrgid(value)
            except KeyError:
                ids.append(value)
        if len(ids) == 3:
            break
    if len(ids) != 3:
        raise RuntimeError("no disposable numeric identities")
    proxy_uid, origin_uid, other_uid = ids
    shared_gid = proxy_uid
    checks = {}
    def check(name, actual):
        checks[name] = bool(actual)
        if not actual:
            raise AssertionError(name)
    work = Path(tempfile.mkdtemp(prefix="portable-origin-"))
    processes = []
    auth = None
    thread = None
    failure = None
    try:
        work.chmod(0o755)
        fixture = work / "fixture.py"
        shutil.copyfile(__file__, fixture)
        fixture.chmod(0o644)
        data = work / "origin"
        data.mkdir(mode=0o750)
        os.chown(data, origin_uid, shared_gid)
        runtime = work / "proxy"
        runtime.mkdir(mode=0o700)
        os.chown(runtime, proxy_uid, shared_gid)
        token = secrets.token_urlsafe(24)
        class Auth(http.server.BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass
            def do_GET(self):
                self.send_response(204 if secrets.compare_digest(
                    self.headers.get("Authorization", ""), "Bearer " + token) else 401)
                self.end_headers()
        auth = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Auth)
        auth_port = auth.server_port
        thread = threading.Thread(target=auth.serve_forever)
        thread.start()
        p = subprocess.Popen(**run_as(origin_uid, shared_gid, sys.executable,
            "-B", str(fixture), "origin", str(data)),
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        processes.append(p)
        sock = data / "origin.sock"
        for _ in range(100):
            if sock.exists():
                break
            if p.poll() is not None:
                break
            time.sleep(.05)
        check("owned_unix_listener", sock.is_socket() and p.poll() is None)
        def as_probe(uid, gid, target, kind):
            return subprocess.run(**run_as(uid, gid, sys.executable,
                "-B", str(fixture), "probe", str(target), kind),
                timeout=5, capture_output=True).returncode
        check("trusted_service_connects", as_probe(proxy_uid, shared_gid, sock, "connect") == 0)
        check("unrelated_identity_connect_denied", as_probe(other_uid, other_uid, sock, "connect") == 10)
        check("unrelated_identity_content_denied", as_probe(other_uid, other_uid, data / "counter", "read") == 10)
        check("proxy_identity_content_denied", as_probe(proxy_uid, shared_gid, data / "counter", "read") == 10)
        front_port = free_port()
        config = work / "nginx.conf"
        config.write_text(f"""
daemon off;
master_process off;
error_log stderr crit;
pid {runtime}/nginx.pid;
events {{ worker_connections 64; }}
http {{
 access_log off;
 client_body_temp_path {runtime}/body;
 proxy_temp_path {runtime}/proxy;
 fastcgi_temp_path {runtime}/fastcgi;
 uwsgi_temp_path {runtime}/uwsgi;
 scgi_temp_path {runtime}/scgi;
 upstream fixture_origin {{ server unix:{sock}; }}
 server {{
  listen 127.0.0.1:{front_port};
  location = /verify {{
   internal;
   proxy_pass http://127.0.0.1:{auth_port};
   proxy_pass_request_body off;
   proxy_set_header Content-Length "";
   proxy_set_header Authorization $http_authorization;
   proxy_intercept_errors on;
   error_page 502 503 504 = @deny;
  }}
  location @deny {{ return 403; }}
  location / {{
   auth_request /verify;
   proxy_pass_request_headers off;
   proxy_set_header Host fixture;
   proxy_pass http://fixture_origin;
  }}
 }}
}}
""")
        config.chmod(0o644)
        nginx = shutil.which("nginx")
        if not nginx:
            raise RuntimeError("nginx unavailable")
        cmd = (nginx, "-c", str(config), "-p", str(runtime) + "/")
        checked = subprocess.run(**run_as(proxy_uid, shared_gid, *cmd, "-t"),
                                 timeout=5, capture_output=True)
        check("real_nginx_parse", checked.returncode == 0)
        q = subprocess.Popen(**run_as(proxy_uid, shared_gid, *cmd),
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        processes.append(q)
        ready = False
        for _ in range(100):
            if q.poll() is not None:
                break
            try:
                with socket.create_connection(("127.0.0.1", front_port), timeout=.2):
                    ready = True
                    break
            except OSError:
                time.sleep(.05)
        check("proxy_ready", ready)
        def get(path="/", headers=None):
            c = http.client.HTTPConnection("127.0.0.1", front_port, timeout=5)
            try:
                c.request("GET", path, headers=headers or {})
                r = c.getresponse()
                return r.status, r.read(4096)
            finally:
                c.close()
        def effects():
            return int((data / "counter").read_text())
        check("no_credentials_no_effect", get()[0] == 401 and effects() == 0)
        check("wrong_credentials_no_effect", get(headers={"Authorization": "Bearer invalid"})[0] == 401 and effects() == 0)
        check("internal_route_not_public", get("/verify")[0] == 404 and effects() == 0)
        headers = {"Authorization": "Bearer " + token, "X-Forwarded-User": "fixture-spoof"}
        status, body = get(headers=headers)
        check("authorized_proxy_effect", status == 200 and effects() == 1)
        check("origin_receives_no_auth_or_spoof_header", json.loads(body) ==
              {"authorization_present": False, "forwarded_user_present": False})
        check("application_error_preserved", get("/error", headers)[0] == 500 and effects() == 2)
        auth.shutdown()
        thread.join(5)
        auth.server_close()
        auth = None
        check("unavailable_auth_fails_closed", get(headers=headers)[0] == 403 and effects() == 2)
    except Exception as e:
        failure = type(e).__name__
    finally:
        if auth is not None:
            auth.shutdown()
            thread.join(5)
            auth.server_close()
        for p in reversed(processes):
            if p.poll() is None:
                p.terminate()
                try:
                    p.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    p.kill()
                    p.wait(timeout=5)
        shutil.rmtree(work)
        checks["owned_cleanup"] = not work.exists() and all(p.poll() is not None for p in processes)
    print(json.dumps({"schema":"public.portable-origin-smoke/v1",
        "synthetic_only":True, "checks":checks, "failure_class":failure,
        "passed":failure is None and all(checks.values())}, sort_keys=True))
    return 0 if failure is None and all(checks.values()) else 1

if __name__ == "__main__":
    if len(sys.argv) > 1:
        if sys.argv[1] == "origin":
            origin(sys.argv[2])
        else:
            sys.exit(probe(sys.argv[2], sys.argv[3]))
    else:
        sys.exit(main())
