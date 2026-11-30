#!/usr/bin/env python3
"""Actual OpenBao Agent process-supervisor experiment, not an HLIB release.
Only disposable synthetic credentials, no real host env, tokens or logs retained.
"""
import hashlib
import hmac
import http.client
import http.server
import json
import os
from pathlib import Path
import secrets
import shutil
import signal
import socket
import ssl
import subprocess
import sys
import tarfile
import tempfile
import threading

from probe import ARCHIVE_SHA, BINARY_SHA, Server, cmd, sha256

class Failure(Exception):
    pass

CHILD = r"""
import http.client,json,os,ssl,sys
from pathlib import Path
port=int(sys.argv[1])
ctx=ssl.create_default_context(cafile=sys.argv[2])
key=os.environ.get("FIXTURE_SERVICE_KEY","")
c=http.client.HTTPSConnection("127.0.0.1",port,context=ctx,timeout=5)
try:
    c.request("GET","/work",headers={"Authorization":"Bearer "+key})
    r=c.getresponse();r.read()
    status=r.status
finally:
    c.close()
value={"actual_service_status":status,"injected_key_present":bool(key),
       "parent_marker_present":"UNRELATED_FIXTURE_MARKER" in os.environ,
       "persona_profile_correct":os.environ.get("FIXTURE_PERSONA")=="actor-a",
       "provider_token_env_absent":all(n not in os.environ for n in ("BAO_TOKEN","VAULT_TOKEN","GH_TOKEN","GITHUB_TOKEN")),
       "sibling_key_env_absent":"SIBLING_KEY" not in os.environ}
with Path(sys.argv[3]).open("x",encoding="utf-8") as f:json.dump(value,f,sort_keys=True)
raise SystemExit(0 if status==204 else 1)
"""

def exercise(root,archive,report):
    def require(label,condition):
        report["checks"][label]="PASS" if condition else "FAIL"
        if not condition: raise Failure(label)
    require("official_archive_digest",sha256(archive)==ARCHIVE_SHA)
    bao=root/"bao"
    with tarfile.open(archive,"r:gz") as tar:
        members=[m for m in tar.getmembers() if m.isfile() and Path(m.name).name=="bao"]
        require("expected_executable",len(members)==1 and 0<members[0].size<300*1024*1024)
        with tar.extractfile(members[0]) as src,bao.open("xb") as dst: shutil.copyfileobj(src,dst)
    bao.chmod(0o700)
    require("official_binary_digest",sha256(bao)==BINARY_SHA)
    report["version"]=cmd([str(bao),"version"]).decode().strip()
    require("pinned_provider_version","v2.7.3" in report["version"])
    cert,key=root/"cert.pem",root/"key.pem"
    cmd(["openssl","req","-x509","-newkey","rsa:2048","-nodes","-days","1",
         "-subj","/CN=localhost","-addext","subjectAltName=DNS:localhost,IP:127.0.0.1",
         "-keyout",str(key),"-out",str(cert)])
    key.chmod(0o600)
    with socket.socket() as sock:
        sock.bind(("127.0.0.1",0));port=sock.getsockname()[1]
    service_key=secrets.token_urlsafe(32)
    sibling_key=secrets.token_urlsafe(32)
    class Work(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            allowed=self.path=="/work" and hmac.compare_digest(self.headers.get("Authorization",""),"Bearer "+service_key)
            self.send_response(204 if allowed else 403);self.end_headers()
        def log_message(self,*args):pass
    work=http.server.ThreadingHTTPServer(("127.0.0.1",0),Work)
    sslctx=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER);sslctx.load_cert_chain(cert,key)
    work.socket=sslctx.wrap_socket(work.socket,server_side=True)
    thread=threading.Thread(target=work.serve_forever,daemon=True);thread.start()
    provider=Server(root,bao,port,cert,key)
    agents=[]
    try:
        report["stage"]="provider"
        store=root/"store";store.mkdir(mode=0o700)
        status,body=provider.start(store)
        require("actual_nondev_uninitialized",status==501 and body.get("initialized") is False)
        status,body=provider.api("POST","sys/init",{"secret_shares":1,"secret_threshold":1})
        require("initialize",status==200)
        root_token,unseal=body["root_token"],body["keys_base64"][0]
        status,body=provider.api("POST","sys/unseal",{"key":unseal})
        require("unsealed",status==200 and body.get("sealed") is False)
        def admin(method,path,payload,codes):
            status,body=provider.api(method,path,payload,root_token)
            if status not in codes: raise Failure("provider_setup_"+str(status))
            return body
        admin("POST","sys/mounts/locker",{"type":"kv","options":{"version":"2"}},(200,204))
        admin("POST","locker/data/actor-a",{"data":{"api_key":service_key}},(200,))
        admin("POST","locker/data/actor-b",{"data":{"api_key":sibling_key}},(200,))
        require("two_actual_kv_items",True)
        policy='path "locker/data/actor-a" { capabilities = ["read"] }\npath "auth/token/lookup-self" { capabilities = ["read"] }\npath "auth/token/renew-self" { capabilities = ["update"] }'
        admin("PUT","sys/policies/acl/actor-a",{"policy":policy},(200,204))
        issued=admin("POST","auth/token/create",{"policies":["actor-a"],"ttl":"5m",
                      "explicit_max_ttl":"5m","no_default_policy":True},(200,))
        actor_token=issued["auth"]["client_token"];accessor=issued["auth"]["accessor"]
        status,body=provider.api("GET","locker/data/actor-a",token=actor_token)
        require("actor_exact_own_secret",status==200 and body["data"]["data"]["api_key"]==service_key)
        require("sibling_secret_denied",provider.api("GET","locker/data/actor-b",token=actor_token)[0]==403)
        require("actor_write_denied",provider.api("POST","locker/data/actor-a",{"data":{"api_key":"not permitted"}},actor_token)[0]==403)
        token_file=root/"actor.token";token_file.write_text(actor_token);token_file.chmod(0o600)
        child=root/"child.py";child.write_text(CHILD);child.chmod(0o600)
        home=root/"home";home.mkdir(mode=0o700)
        # token_file is specifically a DEV-ONLY OpenBao auto-auth method.
        # Neither root token nor a real runner secret is ever passed to the child.
        report["auto_auth_scope"]="token_file_development_fixture_only"
        def run_agent(label,inherit_marker):
            report["stage"]=label
            result=root/(label+".json")
            config=root/(label+".hcl")
            config.write_text(f'''auto_auth {{
 method {{
  type = "token_file"
  config = {{ token_file_path = "{token_file}" }}
 }}
}}
vault {{
 address = "https://127.0.0.1:{port}"
 ca_cert = "{cert}"
}}
template_config {{
 static_secret_render_interval = "5m"
 exit_on_retry_failure = true
}}
env_template "FIXTURE_SERVICE_KEY" {{
 contents = <<EOH
{{{{ with secret "locker/data/actor-a" }}}}{{{{ .Data.data.api_key }}}}{{{{ end }}}}
EOH
 error_on_missing_key = true
}}
exec {{
 command = ["{sys.executable}", "{child}", "{work.server_address[1]}", "{cert}", "{result}"]
 restart_on_secret_changes = "never"
}}
''')
            # Avoid a trailing newline introduced by HCL heredoc in header.
            cfg=config.read_text()
            cfg=cfg.replace('contents = <<EOH\n{{ with secret "locker/data/actor-a" }}{{ .Data.data.api_key }}{{ end }}\nEOH',
                            'contents = "{{ with secret \\"locker/data/actor-a\\" }}{{ .Data.data.api_key }}{{ end }}"')
            config.write_text(cfg);config.chmod(0o600)
            env={"PATH":"/usr/bin:/bin","HOME":str(home),"LANG":"C.UTF-8","FIXTURE_PERSONA":"actor-a"}
            if inherit_marker: env["UNRELATED_FIXTURE_MARKER"]=secrets.token_urlsafe(24)
            proc=subprocess.Popen([str(bao),"agent","-config="+str(config)],env=env,cwd=root,
                                  stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,start_new_session=True)
            agents.append(proc)
            try:
                code=proc.wait(timeout=55)
            except subprocess.TimeoutExpired:
                os.killpg(proc.pid,signal.SIGTERM)
                try:proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    os.killpg(proc.pid,signal.SIGKILL);proc.wait(timeout=3)
                raise Failure("agent_or_child_timeout")
            require(label+"_child_exit",code==0 and result.is_file())
            data=json.loads(result.read_text())
            require(label+"_actual_relying_service",data["actual_service_status"]==204 and data["injected_key_present"])
            require(label+"_persona_and_token_boundary",data["persona_profile_correct"] and data["provider_token_env_absent"] and data["sibling_key_env_absent"])
            require(label+"_marker_observation",data["parent_marker_present"]==inherit_marker)
            report["observations"][label]=data
        run_agent("stock_parent_marker",True)
        run_agent("allowlisted_parent",False)
        report["stage"]="revocation"
        admin("POST","auth/token/revoke-accessor",{"accessor":accessor},(200,204))
        require("revoked_provider_read_denied",provider.api("GET","locker/data/actor-a",token=actor_token)[0]==403)
        # Copied static service credentials outlive provider authorization; the
        # relying service must rotate the value to invalidate such copies.
        def request(secret):
            c=http.client.HTTPSConnection("127.0.0.1",work.server_address[1],
                       context=ssl.create_default_context(cafile=str(cert)),timeout=5)
            try:
                c.request("GET","/work",headers={"Authorization":"Bearer "+secret})
                r=c.getresponse();r.read();return r.status
            finally:c.close()
        require("copied_static_key_still_accepted_after_provider_revocation",request(service_key)==204)
        old=service_key
        service_key=secrets.token_urlsafe(32)
        admin("POST","locker/data/actor-a",{"data":{"api_key":service_key}},(200,))
        require("relying_service_rotation_invalidates_old_key",request(old)==403)
        require("new_relying_service_key_positive_control",request(service_key)==204)
        report["scope"]="actual_upstream_env_delivery_not_use_without_reveal_not_hlib"
    finally:
        for proc in agents:
            if proc.poll() is None:
                os.killpg(proc.pid,signal.SIGTERM)
                try:proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    os.killpg(proc.pid,signal.SIGKILL);proc.wait(timeout=3)
        report["cleanup"]["owned_agents_stopped"]=all(p.poll() is not None for p in agents)
        try:provider.stop()
        finally:
            report["cleanup"]["owned_provider_stopped"]=provider.proc is None or provider.proc.poll() is not None
            work.shutdown();work.server_close();thread.join(timeout=3)
            report["cleanup"]["owned_relying_service_stopped"]=not thread.is_alive()

def main():
    if os.environ.get("GITHUB_ACTIONS")!="true" or os.environ.get("RUNNER_ENVIRONMENT")!="github-hosted" or os.geteuid()==0:
        raise SystemExit("ordinary disposable hosted runner required")
    archive,target=map(Path,sys.argv[1:])
    if target.parent!=Path(os.environ["RUNNER_TEMP"]) or target.exists():raise SystemExit("invalid report")
    report={"schema":"public.openbao-agent-delivery/v1","synthetic_only":True,"product_tested":False,
            "checks":{},"observations":{},"cleanup":{},"status":"FAIL","stage":"admission"}
    try:
        with tempfile.TemporaryDirectory(prefix="agent-delivery-") as tmp:exercise(Path(tmp),archive,report)
        report["cleanup"]["owned_scratch_removed"]=not Path(tmp).exists()
        if not all(report["cleanup"].values()):raise Failure("cleanup")
        report["status"]="PASS_UPSTREAM_AGENT_DELIVERY_ONLY"
    except Exception as e:
        report["failure_class"]=type(e).__name__
        if isinstance(e,Failure):report["first_failure"]=str(e)
    target.write_text(json.dumps(report,indent=2,sort_keys=True)+"\n")
    print(json.dumps(report,sort_keys=True))
    return 0 if report["status"]=="PASS_UPSTREAM_AGENT_DELIVERY_ONLY" else 1
if __name__=="__main__":raise SystemExit(main())
