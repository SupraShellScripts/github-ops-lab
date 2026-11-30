#!/usr/bin/env python3
"""Public synthetic file viewer: isolate an NGINX origin from unrelated local UID.
Trusted origin/proxy share one service UID in this reference. No claim against
that UID, root, or production policy. No private source or real data.
"""
import base64
import grp
import hashlib
import http.client
import json
import os
from pathlib import Path
import pwd
import secrets
import socket
import ssl
import stat
import subprocess
import sys
import tempfile
import time

from playwright.sync_api import sync_playwright
from probe import Server, command, reserve_port

class Failure(Exception):
    pass

def sudo(args):
    return command(["sudo","-n",*args])

class UnixOrigin(Server):
    def __init__(self, root, name, path, config):
        super().__init__(root,name,0,config)
        self.path=path

    def start(self):
        command(["nginx","-t","-p",str(self.root)+"/","-c",str(self.config)])
        self.proc=subprocess.Popen(["nginx","-p",str(self.root)+"/","-c",str(self.config),"-g","daemon off;"],
                                  stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        for _ in range(60):
            if self.proc.poll() is not None:
                raise Failure("unix_origin_exited")
            try:
                st=self.path.lstat()
                if stat.S_ISSOCK(st.st_mode):
                    os.chmod(self.path,0o600)
                    with socket.socket(socket.AF_UNIX) as s:
                        s.settimeout(1)
                        s.connect(str(self.path))
                    return
            except (FileNotFoundError,ConnectionRefusedError):
                pass
            time.sleep(.1)
        raise Failure("unix_origin_timeout")

def exists(name, lookup):
    try:
        lookup(name)
        return True
    except KeyError:
        return False

# Run only as the separately provisioned synthetic ordinary account. Fixed
# outcome classes, no data or identities printed. Positive controls prove
# real connectivity; an arbitrary failure never counts as permission denial.
CHILD=r"""
import errno,os,socket,sys
uid,gid=int(sys.argv[1]),int(sys.argv[2])
if os.geteuid()!=uid or uid==0 or gid in os.getgroups() or os.getegid()==gid:
    sys.exit(90)
kind,target=sys.argv[3:5]
if kind=="identity": sys.exit(0)
try:
    if kind=="file":
        with open(target,"rb") as f: f.read(128)
    else:
        with socket.socket(socket.AF_UNIX if kind=="unix" else socket.AF_INET) as s:
            s.settimeout(3)
            s.connect(target if kind=="unix" else ("127.0.0.1",int(target)))
            s.sendall(b"GET /witness.txt HTTP/1.0\r\nHost: localhost\r\n\r\n")
            chunks=[]
            while True:
                buf=s.recv(1024)
                if not buf: break
                chunks.append(buf)
                if sum(map(len,chunks))>8192: sys.exit(92)
            if b"200 OK" not in b"".join(chunks) or b"public synthetic document" not in b"".join(chunks):
                sys.exit(91)
    sys.exit(0)
except OSError as e:
    if e.errno in (errno.EACCES,errno.EPERM): sys.exit(77)
    if e.errno==errno.ECONNREFUSED: sys.exit(79)
    sys.exit(92)
"""

HTML="""<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Protected file reference</title><style>
:root{color-scheme:light dark;--bg:#f2f5f9;--paper:#fff;--ink:#17263a;--muted:#536377;--line:#c4ceda;--accent:#1858a1;--status:#17613a}
@media(prefers-color-scheme:dark){:root{--bg:#121c29;--paper:#1e2b3d;--ink:#edf4fa;--muted:#c4d0de;--line:#516073;--accent:#9cc8ff;--status:#a4e3b9}}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--ink);font:16px/1.6 system-ui,sans-serif}header{border-bottom:1px solid var(--line);background:var(--paper)}.wrap{max-width:900px;margin:auto;padding:20px 24px}main{padding-top:36px!important}h1{font-size:clamp(1.65rem,5vw,2.5rem);line-height:1.2;margin:8px 0 12px}h2{font-size:1.2rem;margin:0 0 8px}.eyebrow,.muted{color:var(--muted)}.eyebrow{font-size:.85rem;letter-spacing:.04em;font-weight:600}.panel{background:var(--paper);border:1px solid var(--line);border-radius:12px;padding:24px;margin:24px 0}.state{color:var(--status);font-weight:700}.file{display:flex;justify-content:space-between;align-items:center;flex-wrap:wrap;gap:16px;border-top:1px solid var(--line);padding-top:18px;margin-top:18px}a{color:var(--accent)}.button{display:inline-flex;align-items:center;min-height:44px;padding:8px 16px;border:1px solid var(--accent);border-radius:8px;text-decoration:none;font-weight:600}a:focus-visible{outline:3px solid var(--accent);outline-offset:3px}.skip{position:absolute;top:-100px;left:8px;padding:8px;background:var(--paper)}.skip:focus{top:8px}footer{border-top:1px solid var(--line)}@media(max-width:420px){.wrap,.panel{padding:16px}}
</style></head><body><a class="skip" href="#main">Skip to content</a>
<header><div class="wrap"><strong>Protected file reference</strong><div class="eyebrow">PUBLIC SYNTHETIC WORKLOAD</div></div></header>
<main class="wrap" id="main" tabindex="-1"><h1>Shared files</h1><p class="muted">A disposable document service behind an authenticated HTTPS gateway.</p>
<section class="panel"><p class="state">Access permitted</p><h2>Reference document</h2><p>The gateway has authorized this request. No personal application identity is asserted.</p><div class="file"><div><strong>witness.txt</strong><div class="muted">Plain text · synthetic document</div></div><a class="button" href="/witness.txt" download>Download file</a></div></section>
<section class="panel"><h2>Connection boundary</h2><p>Protected content is served over a private Unix socket rather than a TCP origin port. The trusted service account owns the socket and the content directory.</p></section></main>
<footer><div class="wrap muted">NGINX · HTTPS · Local Unix socket · Reference only</div></footer></body></html>"""
DENIED=HTML.replace("<h1>Shared files</h1>","<h1>Access unavailable</h1>").split('<section class="panel">',1)[0]+"""<section class="panel"><h2>Request refused · HTTP 403</h2><p>The authentication service is unavailable. No protected file has been served.</p><a class="button" href="/">Retry</a></section></main></body></html>"""

def exercise(root,out,report):
    servers=[]
    name="rdte"+secrets.token_hex(5)
    account_owned=False
    def check(label,value):
        report["checks"][label]="PASS" if value else "FAIL"
        if not value:
            raise Failure(label)
    try:
        check("ordinary_service_uid",os.geteuid()!=0 and os.getegid()!=0)
        sudo(["true"])
        check("fresh_synthetic_account",not exists(name,pwd.getpwnam) and not exists(name,grp.getgrnam))
        account_owned=True
        sudo(["useradd","--no-create-home","--user-group","--shell","/usr/sbin/nologin",name])
        other=pwd.getpwnam(name)
        def child(kind,target=""):
            p=subprocess.run(["sudo","-n","-u",name,"--","/usr/bin/python3","-c",CHILD,
                              str(other.pw_uid),str(os.getegid()),kind,str(target)],cwd="/tmp",
                             stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=15)
            return p.returncode
        check("independent_ordinary_uid",other.pw_uid!=os.geteuid() and child("identity")==0)
        check("protected_directory_mode",stat.S_IMODE(root.stat().st_mode)==0o700)
        site=root/"site";site.mkdir()
        (site/"index.html").write_text(HTML)
        witness=b"public synthetic document\n"
        (site/"witness.txt").write_bytes(witness)
        (root/"denied.html").write_text(DENIED)
        cert,key=root/"cert.pem",root/"key.pem"
        command(["openssl","req","-x509","-newkey","rsa:2048","-nodes","-days","1","-subj","/CN=localhost","-addext","subjectAltName=DNS:localhost,IP:127.0.0.1","-keyout",str(key),"-out",str(cert)])
        key.chmod(0o600)
        password=secrets.token_urlsafe(32)
        (root/"htpasswd").write_bytes(b"synthetic:"+command(["openssl","passwd","-6","-stdin"],(password+"\n").encode()))
        (root/"htpasswd").chmod(0o600)
        (root/"allow.txt").write_text("ok")
        tcp,authport,frontport=[reserve_port() for _ in range(3)]
        check("distinct_fixture_ports",len({tcp,authport,frontport})==3)
        origin_config=f"""
 root {site};
 types {{ text/html html; text/plain txt; }}
 add_header Cache-Control "no-store" always;
 location / {{
  if ($http_authorization != "") {{ return 418; }}
  if ($http_remote_user != "") {{ return 418; }}
  if ($http_x_forwarded_user != "") {{ return 418; }}
  try_files $uri $uri/index.html =404;
 }}
"""
        baseline=Server(root,"tcp-origin",tcp,f"server {{ listen 127.0.0.1:{tcp}; {origin_config} }}")
        servers.append(baseline);baseline.start()
        check("baseline_unrelated_uid_direct_tcp_read",child("tcp",tcp)==0)
        baseline.stop()
        check("baseline_tcp_closed",child("tcp",tcp)==79)
        path=root/"origin.sock"
        origin=UnixOrigin(root,"unix-origin",path,f"server {{ listen unix:{path}; {origin_config} }}")
        servers.append(origin);origin.start()
        st=path.lstat()
        check("owned_unix_socket_mode",stat.S_ISSOCK(st.st_mode) and st.st_uid==os.geteuid() and stat.S_IMODE(st.st_mode)==0o600)
        check("unrelated_uid_unix_denied",child("unix",path)==77)
        check("unrelated_uid_content_read_denied",child("file",site/"witness.txt")==77)
        # The service UID is intentionally trusted; it can reach its own origin.
        with socket.socket(socket.AF_UNIX) as s:
            s.settimeout(3);s.connect(str(path));s.sendall(b"GET /witness.txt HTTP/1.0\r\nHost: localhost\r\n\r\n")
            data=b""
            while True:
                x=s.recv(1024)
                if not x: break
                data+=x
                if len(data)>8192: raise Failure("trusted_response_limit")
        check("trusted_uid_direct_origin_control",b"200 OK" in data and witness in data)
        auth=Server(root,"auth",authport,f"""
server {{
 listen 127.0.0.1:{authport} ssl;
 ssl_certificate {cert}; ssl_certificate_key {key};
 location = /verify {{
  auth_basic "Synthetic file reference";
  auth_basic_user_file {root}/htpasswd;
  alias {root}/allow.txt;
 }}
}}
""")
        front=Server(root,"front",frontport,f"""
server {{
 listen 127.0.0.1:{frontport} ssl;
 ssl_certificate {cert}; ssl_certificate_key {key};
 error_page 403 /_denied;
 location = /_denied {{ internal; default_type text/html; alias {root}/denied.html; }}
 location = /_auth {{
  internal;
  proxy_pass https://127.0.0.1:{authport}/verify;
  proxy_pass_request_body off;
  proxy_set_header Content-Length "";
  proxy_set_header Authorization $http_authorization;
  proxy_ssl_verify on; proxy_ssl_name localhost; proxy_ssl_server_name on;
  proxy_ssl_trusted_certificate {cert};
  proxy_intercept_errors on;
  error_page 429 502 503 504 = @deny;
  proxy_connect_timeout 1s; proxy_read_timeout 2s; proxy_cache off;
 }}
 location @deny {{ internal; return 403; }}
 location / {{
  auth_request /_auth;
  proxy_pass http://unix:{path}:;
  proxy_set_header Authorization "";
  proxy_set_header Remote-User "";
  proxy_set_header X-Forwarded-User "";
 }}
}}
""")
        servers.extend([auth,front]);auth.start();front.start()
        ctx=ssl.create_default_context(cafile=str(cert))
        def fetch(uri,credentials=None):
            c=http.client.HTTPSConnection("127.0.0.1",frontport,context=ctx,timeout=5)
            headers={"Remote-User":"spoof","X-Forwarded-User":"spoof"}
            if credentials is not None:
                headers["Authorization"]="Basic "+base64.b64encode(("synthetic:"+credentials).encode()).decode()
            try:
                c.request("GET",uri,headers=headers)
                response=c.getresponse()
                return response.status,response.read(8192)
            finally: c.close()
        check("gateway_missing_credentials_denied",fetch("/witness.txt")[0]==401)
        check("gateway_wrong_credentials_denied",fetch("/witness.txt",secrets.token_urlsafe(32))[0]==401)
        check("gateway_exact_file_and_headers",fetch("/witness.txt",password)==(200,witness))
        check("internal_auth_inaccessible",fetch("/_auth",password)[0]==404)
        url=f"https://127.0.0.1:{frontport}"
        pin=base64.b64encode(hashlib.sha256(command(["openssl","pkey","-pubin","-outform","DER"],command(["openssl","x509","-in",str(cert),"-pubkey","-noout"]))).digest()).decode()
        with sync_playwright() as pw:
            browser=pw.chromium.launch(executable_path=os.environ["CHROME_BIN"],headless=True,args=["--ignore-certificate-errors-spki-list="+pin,"--disable-background-networking"])
            report["browser"]=browser.version
            for w,h,theme in ((1280,800,"light"),(375,812,"dark")):
                tag=f"{w}-{theme}"
                context=browser.new_context(viewport={"width":w,"height":h},color_scheme=theme,
                    http_credentials={"username":"synthetic","password":password,"origin":url},
                    extra_http_headers={"Remote-User":"spoof","X-Forwarded-User":"spoof"},accept_downloads=True)
                context.route("**/*",lambda route:route.continue_() if route.request.url.startswith(url+"/") else route.abort())
                page=context.new_page()
                response=page.goto(url+"/",wait_until="networkidle")
                check(tag+"_protected_browser",response.status==200 and page.locator("h1").inner_text()=="Shared files")
                check(tag+"_rendered_layout",page.evaluate("document.documentElement.scrollWidth <= innerWidth") and page.locator(".panel").first.evaluate("el=>getComputedStyle(el).borderTopWidth==='1px'"))
                page.keyboard.press("Tab");check(tag+"_skip_focus",page.evaluate("document.activeElement.classList.contains('skip')"))
                page.keyboard.press("Enter");check(tag+"_main_focus",page.evaluate("document.activeElement.id==='main'"))
                page.keyboard.press("Tab");check(tag+"_download_focus",page.evaluate("document.activeElement.classList.contains('button')"))
                page.screenshot(path=str(out/(f"protected-files-{tag}.png")),full_page=True)
                with page.expect_download() as event: page.keyboard.press("Enter")
                download=event.value
                check(tag+"_exact_download",download.suggested_filename=="witness.txt" and Path(download.path()).read_bytes()==witness)
                download.delete()
                context.close()
            context=browser.new_context(viewport={"width":1280,"height":800},
                   http_credentials={"username":"synthetic","password":password,"origin":url})
            page=context.new_page()
            auth.stop()
            response=page.goto(url+"/",wait_until="networkidle")
            check("browser_backend_stopped_denied",response.status==403 and page.locator("h1").inner_text()=="Access unavailable")
            page.screenshot(path=str(out/"backend-unavailable.png"),full_page=True)
            check("file_denied_while_auth_stopped",fetch("/witness.txt",password)[0]==403)
            auth.start()
            response=page.goto(url+"/",wait_until="networkidle")
            check("browser_recovered",response.status==200 and page.locator("h1").inner_text()=="Shared files")
            page.screenshot(path=str(out/"backend-recovered.png"),full_page=True)
            context.close();browser.close()
        check("final_unrelated_uid_denied",child("unix",path)==77 and child("tcp",tcp)==79)
        report["observations"]={"tcp_origin_direct_read":"ALLOWED_BASELINE","unix_origin_unrelated_uid":"PERMISSION_DENIED","unix_origin_trusted_uid":"ALLOWED","trust_scope":"shared_service_uid_root_admin_excluded"}
    finally:
        for server in reversed(servers):
            server.stop()
        report["cleanup"]["owned_services_stopped"]=all(s.proc is None or s.proc.poll() is not None for s in servers)
        if account_owned:
            if exists(name,pwd.getpwnam): sudo(["userdel",name])
            if exists(name,grp.getgrnam): sudo(["groupdel",name])
        report["cleanup"]["synthetic_account_and_group_absent"]=not account_owned or (not exists(name,pwd.getpwnam) and not exists(name,grp.getgrnam))

def main():
    if os.environ.get("GITHUB_ACTIONS")!="true" or os.environ.get("RUNNER_ENVIRONMENT")!="github-hosted" or os.geteuid()==0:
        raise SystemExit("ordinary disposable hosted runner required")
    out=Path(sys.argv[1])
    if out.parent!=Path(os.environ["RUNNER_TEMP"]) or out.exists(): raise SystemExit("invalid output path")
    out.mkdir(mode=0o700)
    report={"schema":"public.unix-origin-isolation/v1","synthetic_only":True,"product_tested":False,"checks":{},"cleanup":{},"images":{},"status":"FAIL"}
    try:
        with tempfile.TemporaryDirectory(prefix="unix-origin-rdte-") as tmp:
            exercise(Path(tmp),out,report)
        report["cleanup"]["owned_scratch_removed"]=not Path(tmp).exists()
        if not all(report["cleanup"].values()): raise Failure("cleanup")
        report["status"]="PASS_UNIX_ORIGIN_REFERENCE_ONLY"
    except Exception as exc:
        report["failure_class"]=type(exc).__name__
        if isinstance(exc,Failure): report["first_failure"]=str(exc)
    for p in sorted(out.glob("*.png")):
        report["images"][p.name]={"bytes":p.stat().st_size,"sha256":hashlib.sha256(p.read_bytes()).hexdigest()}
    (out/"report.json").write_text(json.dumps(report,indent=2,sort_keys=True)+"\n")
    print(json.dumps(report,sort_keys=True))
    return 0 if report["status"]=="PASS_UNIX_ORIGIN_REFERENCE_ONLY" else 1

if __name__=="__main__":
    raise SystemExit(main())
