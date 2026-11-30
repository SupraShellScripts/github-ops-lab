#!/usr/bin/env python3
"""Public generic NGINX auth_request transport-fault experiment.
Real loopback nginx processes, real Basic authentication, disposable TLS.
No private product source, real credentials, external listener or host install.
"""
import base64
import contextlib
import http.client
import json
import os
from pathlib import Path
import secrets
import socket
import socketserver
import ssl
import subprocess
import sys
import tempfile
import threading
import time


class Failure(Exception):
    pass


def port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def command(args, data=None):
    return subprocess.run(args, input=data, check=True, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL, timeout=15).stdout


class Nginx:
    def __init__(self, root, name, listen, http):
        self.dir = root / name
        self.dir.mkdir()
        self.listen = listen
        self.proc = None
        self.config = self.dir / "nginx.conf"
        self.config.write_text(f"""worker_processes 1;
pid {self.dir}/nginx.pid;
error_log {self.dir}/error.log warn;
events {{ worker_connections 128; }}
http {{
 access_log off;
 client_body_temp_path {self.dir}/client_body;
 proxy_temp_path {self.dir}/proxy;
 fastcgi_temp_path {self.dir}/fastcgi;
 uwsgi_temp_path {self.dir}/uwsgi;
 scgi_temp_path {self.dir}/scgi;
 {http}
}}
""")

    def start(self):
        command(["nginx", "-t", "-p", str(self.dir)+"/", "-c", str(self.config)])
        self.proc = subprocess.Popen(
            ["nginx","-p",str(self.dir)+"/","-c",str(self.config),"-g","daemon off;"],
            stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        for _ in range(60):
            if self.proc.poll() is not None:
                raise Failure("owned_nginx_exited")
            with socket.socket() as s:
                if s.connect_ex(("127.0.0.1", self.listen)) == 0:
                    return
            time.sleep(.1)
        raise Failure("owned_nginx_start_timeout")

    def stop(self):
        if self.proc is not None and self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait(timeout=3)


class SlowHandler(socketserver.BaseRequestHandler):
    def handle(self):
        # Intentionally no response after verified TLS and bounded read.
        self.request.settimeout(2)
        try:
            self.request.recv(8192)
        except OSError:
            return
        time.sleep(2.8)


class SlowServer(socketserver.ThreadingTCPServer):
    daemon_threads = True

    def get_request(self):
        conn, addr = super().get_request()
        try:
            conn.settimeout(2)
            return self.tls.wrap_socket(conn, server_side=True), addr
        except Exception:
            conn.close()
            raise


def observe(report, root):
    checks = report["checks"]
    states = report["observations"]
    def require(label, value):
        checks[label] = "PASS" if value else "FAIL"
        if not value:
            raise Failure(label)

    cert, key = root/"cert.pem", root/"key.pem"
    command(["openssl","req","-x509","-newkey","rsa:2048","-nodes","-days","1",
             "-subj","/CN=localhost","-addext","subjectAltName=DNS:localhost,IP:127.0.0.1",
             "-keyout",str(key),"-out",str(cert)])
    key.chmod(0o600)
    tls = ssl.create_default_context(cafile=str(cert))
    server_tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    server_tls.load_cert_chain(cert,key)
    password = secrets.token_urlsafe(24)
    passwd = root/"htpasswd"
    passwd.write_bytes(b"synthetic:"+command(["openssl","passwd","-6","-stdin"],
                                             (password+"\n").encode()))
    passwd.chmod(0o600)
    (root/"allow.txt").write_text("authenticated\n")
    authport, originport = port(), port()
    auth = Nginx(root,"auth",authport,f"""
server {{
 listen 127.0.0.1:{authport} ssl;
 ssl_certificate {cert};
 ssl_certificate_key {key};
 location = /verify {{
   auth_basic "Disposable test";
   auth_basic_user_file {passwd};
   alias {root}/allow.txt;
 }}
 location = /busy {{ return 503; }}
 location = /limited {{ return 429; }}
}}
""")
    origin = Nginx(root,"origin",originport,f"""
server {{
 listen 127.0.0.1:{originport};
 location = /resource {{
   if ($http_authorization != "") {{ return 418; }}
   if ($http_x_forwarded_user != "") {{ return 418; }}
   if ($http_remote_user != "") {{ return 418; }}
   return 200 "public-synthetic-origin\\n";
 }}
 location = /error {{ return 500 "synthetic-origin-error\\n"; }}
}}
""")
    slow = SlowServer(("127.0.0.1",0),SlowHandler)
    slow.tls = server_tls
    thread = threading.Thread(target=slow.serve_forever,daemon=True)
    thread.start()
    procs=[auth,origin]
    try:
        origin.start()
        auth.start()
        for phase, error_codes in (("baseline","429 503"),("corrected","429 502 503 504")):
            frontport=port()
            blocks=[]
            routes=(
                ("resource",authport,"/verify","localhost","/resource"),
                ("busy",authport,"/busy","localhost","/resource"),
                ("limited",authport,"/limited","localhost","/resource"),
                ("bad_tls",authport,"/verify","wrong.invalid","/resource"),
                ("timeout",slow.server_address[1],"/verify","localhost","/resource"),
                ("app_error",authport,"/verify","localhost","/error"),
            )
            for name,aport,uri,sni,originuri in routes:
                blocks.append(f"""
location = /_auth_{name} {{
 internal;
 proxy_pass https://127.0.0.1:{aport}{uri};
 proxy_intercept_errors on;
 error_page {error_codes} = @deny;
 proxy_pass_request_body off;
 proxy_set_header Content-Length "";
 proxy_set_header Authorization $http_authorization;
 proxy_ssl_verify on;
 proxy_ssl_server_name on;
 proxy_ssl_name {sni};
 proxy_ssl_trusted_certificate {cert};
 proxy_connect_timeout 1s;
 proxy_read_timeout 1s;
 proxy_cache off;
}}
location = /{name} {{
 auth_request /_auth_{name};
 proxy_pass http://127.0.0.1:{originport}{originuri};
 proxy_set_header Authorization "";
 proxy_set_header X-Forwarded-User "";
 proxy_set_header Remote-User "";
}}
""")
            front=Nginx(root,phase,frontport,f"""
server {{
 listen 127.0.0.1:{frontport} ssl;
 ssl_certificate {cert};
 ssl_certificate_key {key};
 location @deny {{ internal; return 403; }}
 {"".join(blocks)}
}}
""")
            procs.append(front)
            front.start()
            def fetch(name, supplied=password):
                c=http.client.HTTPSConnection("127.0.0.1",frontport,context=tls,timeout=6)
                headers={"X-Forwarded-User":"synthetic-untrusted","Remote-User":"synthetic-untrusted"}
                if supplied is not None:
                    headers["Authorization"]="Basic "+base64.b64encode(
                        ("synthetic:"+supplied).encode()).decode()
                try:
                    c.request("GET","/"+name,headers=headers)
                    response=c.getresponse()
                    body=response.read(4096)
                    return response.status,body
                finally:
                    c.close()
            expected_transport=500 if phase=="baseline" else 403
            expected={
                "resource":200,"busy":403,"limited":403,
                "bad_tls":expected_transport,"timeout":expected_transport,
                "app_error":500,"_auth_resource":404,
            }
            for name,wanted in expected.items():
                code,body=fetch(name)
                states[phase+"_"+name]=code
                require(phase+"_"+name,code==wanted and
                        (name!="resource" or body==b"public-synthetic-origin\n"))
            code,_=fetch("resource",secrets.token_urlsafe(24))
            states[phase+"_wrong_password"]=code
            require(phase+"_wrong_password",code==401)
            code,_=fetch("resource",None)
            require(phase+"_missing_password",code==401)
            auth.stop()
            code,_=fetch("resource")
            states[phase+"_backend_stopped"]=code
            require(phase+"_backend_stopped",code==expected_transport)
            auth.start()
            code,body=fetch("resource")
            require(phase+"_backend_restarted",code==200 and body==b"public-synthetic-origin\n")
            front.stop()
    finally:
        for proc in reversed(procs):
            proc.stop()
        slow.shutdown()
        slow.server_close()
        thread.join(timeout=3)
        report["cleanup"]["owned_nginx_stopped"]=all(
            p.proc is None or p.proc.poll() is not None for p in procs)
        report["cleanup"]["stall_listener_stopped"]=not thread.is_alive()


def main():
    if os.environ.get("GITHUB_ACTIONS")!="true" or os.environ.get("RUNNER_ENVIRONMENT")!="github-hosted" or os.geteuid()==0:
        raise SystemExit("ordinary disposable hosted runner required")
    report={"schema":"public.nginx-auth-transport/v1","synthetic_only":True,
            "product_tested":False,"checks":{},"observations":{},"cleanup":{},"status":"FAIL"}
    target=Path(sys.argv[1])
    if target.parent != Path(os.environ["RUNNER_TEMP"]) or target.exists():
        raise SystemExit("invalid report path")
    try:
        with tempfile.TemporaryDirectory(prefix="nginx-auth-transport-") as temp:
            report["nginx"]=subprocess.run(["nginx","-v"],capture_output=True,text=True,
                                            check=True,timeout=5).stderr.strip()
            observe(report,Path(temp))
        report["cleanup"]["owned_scratch_removed"]=not Path(temp).exists()
        if not all(report["cleanup"].values()):
            raise Failure("cleanup")
        report["status"]="PASS_NATIVE_NGINX_TRANSPORT_ONLY"
    except Exception as e:
        report["failure_class"]=type(e).__name__
        if isinstance(e,Failure):
            report["first_failure"]=str(e)
    target.write_text(json.dumps(report,sort_keys=True,indent=2)+"\n")
    print(json.dumps(report,sort_keys=True))
    return 0 if report["status"]=="PASS_NATIVE_NGINX_TRANSPORT_ONLY" else 1


if __name__=="__main__":
    raise SystemExit(main())
