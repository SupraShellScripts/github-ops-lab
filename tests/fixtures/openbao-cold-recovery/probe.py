#!/usr/bin/env python3
"""Actual upstream OpenBao non-dev offline cold recovery on disposable hosted Linux.
Synthetic single-node store only. No product code or secret-bearing artifacts.
"""
import hashlib
import http.client
import json
import os
from pathlib import Path
import secrets
import shutil
import socket
import ssl
import subprocess
import sys
import tarfile
import tempfile
import time

ARCHIVE_SHA="131df9a21cf3dd2dff47107110b369c9974cbdaa482bcbc723b81b3403c68ecd"
BINARY_SHA="3bc86bbae4adaa1c79bb84670a09d4add3a4a4533d8f7eae95e23127a64a6ff8"


class Failure(Exception):
    pass


def sha256(path):
    with open(path,"rb") as stream:
        return hashlib.file_digest(stream,"sha256").hexdigest()


def cmd(args):
    return subprocess.run(args,check=True,timeout=20,stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL).stdout


def tree_digest(root):
    digest=hashlib.sha256()
    count=0
    for p in sorted(root.rglob("*")):
        if p.is_symlink() or not (p.is_file() or p.is_dir()):
            raise Failure("unexpected_storage_entry")
        if p.is_file():
            digest.update(str(p.relative_to(root)).encode()+b"\0"+bytes.fromhex(sha256(p)))
            count+=1
    if count==0:
        raise Failure("empty_storage_copy")
    return count,digest.hexdigest()


class Server:
    def __init__(self,root,bao,port,cert,key):
        self.root,self.bao,self.port,self.cert,self.key=root,bao,port,cert,key
        self.proc=None
        self.ctx=ssl.create_default_context(cafile=str(cert))

    def api(self,method,path,payload=None,token=None):
        headers={}
        if payload is not None:
            headers["Content-Type"]="application/json"
        if token is not None:
            headers["X-Vault-Token"]=token
        conn=http.client.HTTPSConnection("127.0.0.1",self.port,context=self.ctx,timeout=12)
        try:
            conn.request(method,"/v1/"+path,
                         body=None if payload is None else json.dumps(payload),headers=headers)
            resp=conn.getresponse()
            raw=resp.read(1024*1024+1)
            if len(raw)>1024*1024:
                raise Failure("response_limit")
            return resp.status,json.loads(raw) if raw else {}
        finally:
            conn.close()

    def start(self,store):
        if self.proc is not None and self.proc.poll() is None:
            raise Failure("parallel_store_open_forbidden")
        config=self.root/"server.hcl"
        config.write_text(f"""ui = false
disable_mlock = true
api_addr = "https://127.0.0.1:{self.port}"
storage "pebbledb" {{
  path = "{store}"
}}
listener "tcp" {{
  address = "127.0.0.1:{self.port}"
  tls_cert_file = "{self.cert}"
  tls_key_file = "{self.key}"
}}
""")
        config.chmod(0o600)
        self.proc=subprocess.Popen([str(self.bao),"server","-config="+str(config)],
                                   stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        for _ in range(80):
            if self.proc.poll() is not None:
                raise Failure("provider_exited")
            try:
                status,body=self.api("GET","sys/health")
                if status in (200,429,472,473,501,503):
                    return status,body
            except (OSError,http.client.HTTPException):
                pass
            time.sleep(.25)
        raise Failure("provider_start_timeout")

    def stop(self):
        if self.proc is None:
            return
        if self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(timeout=15)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait(timeout=5)
                raise Failure("provider_graceful_stop_timeout")
        if self.proc.returncode != 0:
            raise Failure("provider_nonzero_stop")
        with socket.socket() as s:
            s.settimeout(1)
            if s.connect_ex(("127.0.0.1",self.port))==0:
                raise Failure("provider_listener_not_closed")


def run(report,root,archive):
    checks=report["checks"]
    observed=report["observations"]
    def require(label,value):
        checks[label]="PASS" if value else "FAIL"
        if not value:
            raise Failure(label)

    require("official_archive_digest",sha256(archive)==ARCHIVE_SHA)
    bao=root/"bao"
    with tarfile.open(archive,"r:gz") as tar:
        members=[m for m in tar.getmembers() if m.isfile() and Path(m.name).name=="bao"]
        require("one_expected_executable",len(members)==1 and 0<members[0].size<300*1024*1024)
        with tar.extractfile(members[0]) as source,bao.open("xb") as dest:
            shutil.copyfileobj(source,dest)
    bao.chmod(0o700)
    require("official_binary_digest",sha256(bao)==BINARY_SHA)
    version=cmd([str(bao),"version"]).decode().strip()
    require("pinned_version","v2.7.3" in version)
    report["version"]=version
    cert,key=root/"tls.pem",root/"tls.key"
    cmd(["openssl","req","-x509","-newkey","rsa:2048","-nodes","-days","1",
         "-subj","/CN=localhost","-addext","subjectAltName=DNS:localhost,IP:127.0.0.1",
         "-keyout",str(key),"-out",str(cert)])
    key.chmod(0o600)
    with socket.socket() as s:
        s.bind(("127.0.0.1",0))
        port=s.getsockname()[1]
    live,backup,restored=root/"live",root/"backup",root/"restored"
    live.mkdir(mode=0o700)
    srv=Server(root,bao,port,cert,key)
    def expect(label,method,path,codes,payload=None,token=None):
        status,body=srv.api(method,path,payload,token)
        observed[label]=status
        require(label,status in codes)
        return body
    def unseal(label):
        body=expect(label,"POST","sys/unseal",(200,),{"key":unseal_key})
        require(label+"_unsealed",body.get("sealed") is False)
    def read(label,token,witness):
        body=expect(label,"GET","lab/data/witness",(200,),token=token)
        require(label+"_exact_value",body.get("data",{}).get("data",{}).get("value")==witness)
    try:
        code,health=srv.start(live)
        require("nondev_uninitialized",code==501 and health.get("initialized") is False)
        init=expect("initialize_synthetic_shamir","POST","sys/init",(200,),
                    {"secret_shares":1,"secret_threshold":1})
        root_token=init["root_token"]
        unseal_key=init["keys_base64"][0]
        del init
        unseal("initial_unseal")
        expect("enable_kv_v2","POST","sys/mounts/lab",(200,204),
               {"type":"kv","options":{"version":"2"}},root_token)
        value1,value2=secrets.token_urlsafe(24),secrets.token_urlsafe(24)
        expect("write_before_backup","POST","lab/data/witness",(200,),
               {"data":{"value":value1}},root_token)
        expect("limited_reader_policy","PUT","sys/policies/acl/lab-reader",(200,204),
               {"policy":'path "lab/data/witness" { capabilities = ["read"] }'},root_token)
        issued=expect("issue_synthetic_reader","POST","auth/token/create",(200,),
                      {"policies":["lab-reader"],"ttl":"15m","explicit_max_ttl":"15m",
                       "no_default_policy":True},root_token)
        token=issued["auth"]["client_token"]
        accessor=issued["auth"]["accessor"]
        del issued
        read("reader_before_backup",token,value1)
        expect("reader_write_denied","POST","lab/data/witness",(403,),
               {"data":{"value":value2}},token)
        srv.stop()
        require("source_stopped_before_copy",srv.proc.poll()==0)
        shutil.copytree(live,backup)
        count,digest=tree_digest(backup)
        require("offline_backup_exact",tree_digest(live)==(count,digest))
        observed["backup_file_count"]=count
        observed["backup_tree_sha256"]=digest

        code,health=srv.start(live)
        require("restart_remains_sealed",code==503 and health.get("initialized") is True and health.get("sealed") is True)
        unseal("restart_unseal")
        read("restart_reader",token,value1)
        expect("revoke_after_backup","POST","auth/token/revoke-accessor",(200,204),
               {"accessor":accessor},root_token)
        expect("revoked_reader_denied","GET","lab/data/witness",(403,),token=token)
        expect("write_after_backup","POST","lab/data/witness",(200,),
               {"data":{"value":value2}},root_token)
        read("post_backup_update",root_token,value2)
        srv.stop()
        require("live_stopped_before_restore",srv.proc.poll()==0)
        require("backup_unchanged",tree_digest(backup)==(count,digest))
        shutil.copytree(backup,restored)
        require("restored_copy_exact",tree_digest(restored)==(count,digest))

        code,health=srv.start(restored)
        require("restored_store_sealed",code==503 and health.get("initialized") is True and health.get("sealed") is True)
        unseal("restore_unseal")
        read("restored_point_in_time_value",root_token,value1)
        status,_=srv.api("GET","lab/data/witness",token=token)
        observed["restored_reader_status"]=status
        require("restored_reader_classified",status in (200,403))
        report["revocation_rollback_observed"]=status==200
        if status==200:
            read("restored_reader_original_scope",token,value1)
            expect("reconcile_revocation","POST","auth/token/revoke-accessor",(200,204),
                   {"accessor":accessor},root_token)
        expect("reconciled_reader_denied","GET","lab/data/witness",(403,),token=token)
        read("restored_admin_read_after_reconcile",root_token,value1)
        report["recovery_scope"]="single_node_offline_copy_no_HA_no_product_state"
    finally:
        try:
            srv.stop()
        finally:
            report["cleanup"]["owned_provider_stopped"]=srv.proc is None or srv.proc.poll() is not None


def main():
    if os.environ.get("GITHUB_ACTIONS")!="true" or os.environ.get("RUNNER_ENVIRONMENT")!="github-hosted" or os.geteuid()==0:
        raise SystemExit("ordinary disposable hosted runner required")
    archive,target=map(Path,sys.argv[1:])
    if target.parent!=Path(os.environ["RUNNER_TEMP"]) or target.exists():
        raise SystemExit("invalid report path")
    report={"schema":"public.openbao-cold-recovery/v1","synthetic_only":True,
            "product_tested":False,"checks":{},"observations":{},"cleanup":{},"status":"FAIL"}
    try:
        with tempfile.TemporaryDirectory(prefix="bao-recovery-") as tmp:
            run(report,Path(tmp),archive)
        report["cleanup"]["owned_storage_keys_and_copies_removed"]=not Path(tmp).exists()
        if not all(report["cleanup"].values()):
            raise Failure("cleanup")
        report["status"]="PASS_UPSTREAM_COLD_RECOVERY_EXPERIMENT"
    except Exception as e:
        report["failure_class"]=type(e).__name__
        if isinstance(e,Failure):
            report["first_failure"]=str(e)
    target.write_text(json.dumps(report,indent=2,sort_keys=True)+"\n")
    print(json.dumps(report,sort_keys=True))
    return 0 if report["status"]=="PASS_UPSTREAM_COLD_RECOVERY_EXPERIMENT" else 1


if __name__=="__main__":
    raise SystemExit(main())
