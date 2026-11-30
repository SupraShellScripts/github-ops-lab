#!/usr/bin/env python3
"""Public reference workload. Actual TLS NGINX + Chromium, not a private product UI.
All accounts, credentials, content, certificate and processes are disposable.
"""
import base64
import hashlib
import html
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess
import sys
import tempfile
import time

from playwright.sync_api import sync_playwright

class Failure(Exception):
    pass

def command(args, data=None):
    return subprocess.run(args,input=data,check=True,stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL,timeout=20).stdout

def reserve_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1",0))
        return s.getsockname()[1]

class Server:
    def __init__(self,root,name,port,config):
        self.root=root/name
        self.root.mkdir()
        self.port=port
        self.proc=None
        self.config=self.root/"nginx.conf"
        self.config.write_text(f"""worker_processes 1;
pid {self.root}/nginx.pid;
error_log {self.root}/error.log warn;
events {{ worker_connections 256; }}
http {{
  access_log off;
  client_body_temp_path {self.root}/body;
  proxy_temp_path {self.root}/proxy;
  fastcgi_temp_path {self.root}/fastcgi;
  uwsgi_temp_path {self.root}/uwsgi;
  scgi_temp_path {self.root}/scgi;
  {config}
}}
""")
    def start(self):
        command(["nginx","-t","-p",str(self.root)+"/","-c",str(self.config)])
        self.proc=subprocess.Popen(["nginx","-p",str(self.root)+"/","-c",
                    str(self.config),"-g","daemon off;"],
                    stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        for _ in range(50):
            if self.proc.poll() is not None:
                raise Failure("nginx_exited")
            with socket.socket() as s:
                if s.connect_ex(("127.0.0.1",self.port))==0:
                    return
            time.sleep(.1)
        raise Failure("nginx_start_timeout")
    def stop(self):
        if self.proc is not None and self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait(timeout=5)

TEXT={
 "en":("Protected reference workspace","Public synthetic workload","Authorized access",
       "The authentication gateway permitted this request. No application identity is asserted.",
       "Resource status","Review the protected resource","Connection details","Return to overview",
       "This reference uses native HTTP authentication and a shared protected resource.",
       "Resource reached","Access denied","Authentication is unavailable or access was refused. Retry when the service is ready.","Retry"),
 "de":("Geschützter Referenzarbeitsbereich","Öffentliche synthetische Arbeitslast","Zugriff erlaubt",
       "Das Authentifizierungs-Gateway hat diese Anfrage zugelassen. Es wird keine Anwendungsidentität bestätigt.",
       "Ressourcenstatus","Geschützte Ressource prüfen","Verbindungsdetails","Zur Übersicht",
       "Diese Referenz verwendet native HTTP-Authentifizierung und eine gemeinsam geschützte Ressource.",
       "Ressource erreicht","Zugriff verweigert","Die Authentifizierung ist nicht verfügbar oder der Zugriff wurde verweigert. Versuchen Sie es erneut.","Erneut versuchen"),
 "th":("พื้นที่อ้างอิงที่ได้รับการป้องกัน","งานทดสอบสังเคราะห์สาธารณะ","อนุญาตการเข้าถึง",
       "เกตเวย์อนุญาตคำขอนี้ แต่ไม่ได้ยืนยันตัวตนของผู้ใช้ในแอปพลิเคชัน",
       "สถานะทรัพยากร","ตรวจสอบทรัพยากรที่ได้รับการป้องกัน","รายละเอียดการเชื่อมต่อ","กลับสู่ภาพรวม",
       "ตัวอย่างนี้ใช้การยืนยันตัวตน HTTP และทรัพยากรที่ได้รับการป้องกันร่วมกัน",
       "เข้าถึงทรัพยากรแล้ว","ปฏิเสธการเข้าถึง","ไม่สามารถยืนยันตัวตนหรือการเข้าถึงถูกปฏิเสธ โปรดลองอีกครั้ง","ลองอีกครั้ง")
}
CSS=""":root{color-scheme:light dark;--bg:#f4f6f9;--paper:#fff;--ink:#172438;--muted:#49596c;--line:#c4cfdb;--accent:#1254a0;--good:#165f39;--warn:#943c24}
@media(prefers-color-scheme:dark){:root{--bg:#111b29;--paper:#1c2b3d;--ink:#f1f5fa;--muted:#bdcadd;--line:#4c5d72;--accent:#92c4ff;--good:#98e0b3;--warn:#ffb39b}}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--ink);font:16px/1.6 system-ui,sans-serif}a{color:var(--accent)}a:focus-visible,button:focus-visible{outline:3px solid var(--accent);outline-offset:4px}header{background:var(--paper);border-bottom:1px solid var(--line)}.wrap{max-width:900px;margin:auto;padding:20px 24px}nav{display:flex;flex-wrap:wrap;gap:16px}nav a{display:inline-flex;min-height:44px;align-items:center}main{padding-top:36px!important}h1{font-size:clamp(1.65rem,4vw,2.4rem);line-height:1.25;margin:4px 0 12px}h2{font-size:1.2rem;margin:0 0 10px}.eyebrow{font-weight:600;color:var(--muted);font-size:.875rem;letter-spacing:.02em}.panel{border:1px solid var(--line);border-radius:12px;background:var(--paper);padding:24px;margin:20px 0}.state{font-weight:700;color:var(--good)}.bad{color:var(--warn)}.action{display:inline-flex;align-items:center;min-height:44px;padding:8px 16px;border:1px solid var(--accent);border-radius:8px;text-decoration:none;font-weight:600}.meta{color:var(--muted);font-size:.95rem}dl{display:grid;grid-template-columns:1fr 1fr;gap:6px 16px}dt{color:var(--muted)}dd{margin:0;overflow-wrap:anywhere}.skip{position:absolute;left:8px;top:-100px;padding:8px;background:var(--paper)}.skip:focus{top:8px}footer{border-top:1px solid var(--line)}@media(max-width:440px){.wrap{padding:16px}.panel{padding:16px}dl{grid-template-columns:1fr}}"""
def render(lang,detail=False,denied=False):
    t=TEXT[lang]
    nav=" ".join(f'<a href="/{l}/index.html" lang="{l}"'+(' aria-current="page"' if l==lang else '')+f'>{label}</a>' for l,label in (("en","English"),("de","Deutsch"),("th","ไทย")))
    title=t[10] if denied else (t[6] if detail else t[0])
    skip,language,reference,identity,access_only,footer={
      "en":("Skip to content","Language","REFERENCE WORKLOAD","Identity","Access only","Disposable public reference"),
      "de":("Zum Inhalt springen","Sprache","REFERENZARBEITSLAST","Identität","Nur Zugriff","Temporäre öffentliche Referenz"),
      "th":("ข้ามไปยังเนื้อหา","ภาษา","งานอ้างอิง","ตัวตน","อนุญาตการเข้าถึงเท่านั้น","ตัวอย่างสาธารณะชั่วคราว")
    }[lang]
    if denied:
        # Self-contained denied page: no authenticated subresources.
        body=f'<section class="panel"><p class="state bad">HTTP 403</p><p>{t[11]}</p><a class="action" href="/{lang}/index.html">{t[12]}</a></section>'
    elif detail:
        body=f'<section class="panel"><p class="state">{t[9]}</p><dl><dt>HTTP</dt><dd>200</dd><dt>TLS</dt><dd>HTTPS</dd><dt>{identity}</dt><dd>{access_only}</dd></dl><a class="action" href="/{lang}/index.html">{t[7]}</a></section>'
    else:
        body=f'<section class="panel"><p class="state">{t[2]} · HTTP 200</p><p>{t[3]}</p><h2>{t[4]}</h2><p>{t[9]}</p><a class="action" href="/{lang}/details.html">{t[5]}</a></section><p class="meta">{t[8]}</p>'
    style=f"<style>{CSS}</style>" if denied else '<link rel="stylesheet" href="/assets/main.css">'
    return f'<!doctype html><html lang="{lang}"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="color-scheme" content="light dark"><title>{html.escape(title)}</title>{style}</head><body><a class="skip" href="#main">{skip}</a><header><div class="wrap"><p class="eyebrow">{t[1]}</p><nav aria-label="{language}">{nav}</nav></div></header><main class="wrap" id="main" tabindex="-1"><p class="eyebrow">{reference}</p><h1>{title}</h1>{body}</main><footer><div class="wrap meta">NGINX · HTTPS · {footer}</div></footer></body></html>'

def execute(root,out,report):
    def check(name,condition):
        report["checks"][name]="PASS" if condition else "FAIL"
        if not condition:
            raise Failure(name)
    cert,key=root/"cert.pem",root/"key.pem"
    command(["openssl","req","-x509","-newkey","rsa:2048","-nodes","-days","1",
             "-subj","/CN=localhost","-addext","subjectAltName=DNS:localhost,IP:127.0.0.1",
             "-keyout",str(key),"-out",str(cert)])
    key.chmod(0o600)
    password=secrets.token_urlsafe(24)
    pwfile=root/"htpasswd"
    pwfile.write_bytes(b"synthetic:"+command(["openssl","passwd","-6","-stdin"],(password+"\n").encode()))
    pwfile.chmod(0o600)
    (root/"allow.txt").write_text("allowed")
    site=root/"site"
    (site/"assets").mkdir(parents=True)
    (site/"assets/main.css").write_text(CSS)
    for i in range(12):
        (site/"assets"/f"witness-{i}.txt").write_text(f"public reference resource {i}\n")
    for lang in TEXT:
        d=site/lang
        d.mkdir()
        (d/"index.html").write_text(render(lang))
        (d/"details.html").write_text(render(lang,detail=True))
        (root/f"denied-{lang}.html").write_text(render(lang,denied=True))
    authport,originport,frontport=[reserve_port() for _ in range(3)]
    check("distinct_loopback_ports",len({authport,originport,frontport})==3)
    auth=Server(root,"auth",authport,f"""
server {{
 listen 127.0.0.1:{authport} ssl;
 ssl_certificate {cert};
 ssl_certificate_key {key};
 location = /verify {{
  auth_basic "Synthetic reference";
  auth_basic_user_file {pwfile};
  alias {root}/allow.txt;
 }}
}}
""")
    origin=Server(root,"origin",originport,f"""
server {{
 listen 127.0.0.1:{originport};
 root {site};
 types {{ text/html html; text/css css; text/plain txt; }}
 location / {{
  if ($http_authorization != "") {{ return 418; }}
  if ($http_remote_user != "") {{ return 418; }}
  if ($http_x_forwarded_user != "") {{ return 418; }}
  add_header Cache-Control "no-store" always;
  try_files $uri =404;
 }}
}}
""")
    front=Server(root,"front",frontport,f"""
server {{
 listen 127.0.0.1:{frontport} ssl;
 ssl_certificate {cert};
 ssl_certificate_key {key};
 error_page 403 /_access_denied;
 location = /_access_denied {{
  internal;
  default_type text/html;
  alias {root}/denied-en.html;
  add_header Cache-Control "no-store" always;
 }}
 location = /_auth {{
  internal;
  proxy_pass https://127.0.0.1:{authport}/verify;
  proxy_pass_request_body off;
  proxy_set_header Content-Length "";
  proxy_set_header Authorization $http_authorization;
  proxy_ssl_verify on;
  proxy_ssl_name localhost;
  proxy_ssl_server_name on;
  proxy_ssl_trusted_certificate {cert};
  proxy_connect_timeout 1s;
  proxy_read_timeout 2s;
  proxy_intercept_errors on;
  error_page 429 502 503 504 = @deny;
  proxy_cache off;
 }}
 location @deny {{ internal; return 403; }}
 location / {{
  auth_request /_auth;
  proxy_pass http://127.0.0.1:{originport};
  proxy_set_header Authorization "";
  proxy_set_header Remote-User "";
  proxy_set_header X-Forwarded-User "";
 }}
}}
""")
    servers=[auth,origin,front]
    # Establish browser trust without globally ignoring certificate failures.
    spki=command(["openssl","x509","-in",str(cert),"-pubkey","-noout"])
    der=command(["openssl","pkey","-pubin","-outform","DER"],spki)
    pin=base64.b64encode(hashlib.sha256(der).digest()).decode()
    origin_url=f"https://127.0.0.1:{frontport}"
    try:
        for s in servers:
            s.start()
        with sync_playwright() as pw:
            browser=pw.chromium.launch(executable_path=os.environ["CHROME_BIN"],headless=True,
              args=["--ignore-certificate-errors-spki-list="+pin,"--disable-background-networking"])
            report["browser"]=browser.version
            # Check that the same browser rejects the untrusted cert without the pin.
            untrusted=pw.chromium.launch(executable_path=os.environ["CHROME_BIN"],headless=True,
                       args=["--disable-background-networking"])
            try:
                untrusted_context=untrusted.new_context()
                try:
                    untrusted_context.new_page().goto(origin_url+"/en/index.html",timeout=8000)
                    rejected=False
                except Exception as exc:
                    rejected="ERR_CERT_AUTHORITY_INVALID" in str(exc)
                check("untrusted_cert_rejected_without_pin",rejected)
                untrusted_context.close()
            finally:
                untrusted.close()
            def context(width,height,theme,credentials=True):
                options=dict(viewport={"width":width,"height":height},color_scheme=theme,
                  locale="en-US",extra_http_headers={"Remote-User":"synthetic-spoof","X-Forwarded-User":"synthetic-spoof"})
                if credentials:
                    options["http_credentials"]={"username":"synthetic","password":password,"origin":origin_url}
                ctx=browser.new_context(**options)
                ctx.route("**/*",lambda route: route.continue_() if route.request.url.startswith(origin_url+"/") else route.abort())
                return ctx
            cases=[("en",1280,800,"light"),("de",1280,800,"dark"),("th",375,812,"light"),("en",320,740,"dark")]
            for lang,w,h,theme in cases:
                label=f"{lang}-{w}-{theme}"
                ctx=context(w,h,theme)
                page=ctx.new_page()
                css=[]
                def collect_css(response):
                    if response.url==origin_url+"/assets/main.css":
                        css.append((response.status,response.headers.get("content-type","").split(";")[0].lower()))
                page.on("response",collect_css)
                response=page.goto(origin_url+f"/{lang}/index.html",wait_until="networkidle",timeout=15000)
                check(label+"_real_navigation",response.status==200 and page.locator("h1").inner_text()==TEXT[lang][0])
                check(label+"_document_language",page.locator("html").get_attribute("lang")==lang)
                check(label+"_one_main_and_heading",page.locator("main").count()==1 and page.locator("h1").count()==1)
                check(label+"_no_horizontal_overflow",page.evaluate("document.documentElement.scrollWidth <= innerWidth"))
                check(label+"_css_http_mime",css==[(200,"text/css")])
                expected_background="rgb(17, 27, 41)" if theme=="dark" else "rgb(244, 246, 249)"
                check(label+"_computed_theme",page.evaluate("getComputedStyle(document.body).backgroundColor")==expected_background)
                check(label+"_computed_layout",page.locator("main .action").evaluate("(el) => el.getBoundingClientRect().height >= 44 && getComputedStyle(el).display === 'inline-flex'") and page.locator(".panel").evaluate("(el) => getComputedStyle(el).borderTopWidth === '1px'"))
                page.keyboard.press("Tab")
                check(label+"_keyboard_skip",page.evaluate("document.activeElement.classList.contains('skip')"))
                page.keyboard.press("Enter")
                check(label+"_skip_destination",page.evaluate("document.activeElement.id === 'main'"))
                page.keyboard.press("Tab")
                check(label+"_keyboard_focus",page.evaluate("document.activeElement.classList.contains('action') && getComputedStyle(document.activeElement).outlineStyle === 'solid'"))
                page.screenshot(path=str(out/(label+".png")),full_page=True)
                page.keyboard.press("Enter")
                page.wait_for_url("**/details.html")
                check(label+"_protected_detail",page.locator("h1").inner_text()==TEXT[lang][6])
                if label=="en-1280-light":
                    page.screenshot(path=str(out/"en-detail.png"),full_page=True)
                    requests=page.evaluate("""async () => {
                      const values = await Promise.all(Array.from({length:12},(_,i) =>
                          fetch('/assets/witness-'+i+'.txt',{cache:'no-store'}).then(async r=>[r.status,await r.text()])));
                      return values.map((v,i)=>v[0]===200 && v[1].trim()==='public reference resource '+i);
                    }""")
                    check("actual_browser_asset_fanout_12",len(requests)==12 and all(requests))
                ctx.close()
            # Existing credentials do not bypass a stopped backend.
            ctx=context(1280,800,"light")
            page=ctx.new_page()
            auth.stop()
            response=page.goto(origin_url+"/en/index.html",wait_until="networkidle")
            check("backend_stopped_denied",response.status==403 and page.locator("h1").inner_text()==TEXT["en"][10])
            check("denied_computed_style",page.evaluate("getComputedStyle(document.body).backgroundColor")== "rgb(244, 246, 249)")
            page.screenshot(path=str(out/"backend-unavailable.png"),full_page=True)
            auth.start()
            response=page.goto(origin_url+"/en/index.html",wait_until="networkidle")
            check("backend_restart_recovers",response.status==200 and page.locator("h1").inner_text()==TEXT["en"][0])
            check("recovered_computed_style",page.evaluate("getComputedStyle(document.body).backgroundColor")== "rgb(244, 246, 249)")
            page.screenshot(path=str(out/"backend-recovered.png"),full_page=True)
            ctx.close()
            browser.close()
    finally:
        for s in reversed(servers):
            s.stop()
        report["cleanup"]["owned_nginx_stopped"]=all(s.proc is None or s.proc.poll() is not None for s in servers)

def main():
    if os.environ.get("GITHUB_ACTIONS")!="true" or os.environ.get("RUNNER_ENVIRONMENT")!="github-hosted" or os.geteuid()==0:
        raise SystemExit("requires ordinary disposable hosted runner")
    out=Path(sys.argv[1])
    if out.parent!=Path(os.environ["RUNNER_TEMP"]) or out.exists():
        raise SystemExit("invalid output path")
    out.mkdir(mode=0o700)
    report={"schema":"public.protected-browser-workload/v1","product_tested":False,
            "synthetic_only":True,"checks":{},"cleanup":{},"images":{},"status":"FAIL"}
    try:
        with tempfile.TemporaryDirectory(prefix="protected-browser-") as tmp:
            execute(Path(tmp),out,report)
        report["cleanup"]["owned_scratch_removed"]=not Path(tmp).exists()
        if not all(report["cleanup"].values()):
            raise Failure("cleanup")
        report["status"]="PASS_REFERENCE_WORKLOAD_ONLY"
    except Exception as exc:
        report["failure_class"]=type(exc).__name__
        if isinstance(exc,Failure):
            report["first_failure"]=str(exc)
    for p in sorted(out.glob("*.png")):
        report["images"][p.name]={"sha256":hashlib.sha256(p.read_bytes()).hexdigest(),"bytes":p.stat().st_size}
    (out/"report.json").write_text(json.dumps(report,indent=2,sort_keys=True)+"\n")
    print(json.dumps(report,sort_keys=True))
    return 0 if report["status"]=="PASS_REFERENCE_WORKLOAD_ONLY" else 1

if __name__=="__main__":
    raise SystemExit(main())
