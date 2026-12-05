#!/usr/bin/env python3
"""Public upstream KV v2 lifecycle and wrapping experiment using only synthetic data."""
import http.client
import json
import os
from pathlib import Path
import secrets
import shutil
import socket
import sys
import tarfile
import tempfile
from probe import ARCHIVE_SHA, BINARY_SHA, Server, cmd, sha256

class Failed(Exception):
    pass

def run(root, archive, lane, report):
    def check(name, condition):
        report["checks"][name] = "PASS" if condition else "FAIL"
        if not condition: raise Failed(name)
    check("archive_digest", sha256(archive) == ARCHIVE_SHA)
    binary = root / "bao"
    with tarfile.open(archive, "r:gz") as t:
        members = [m for m in t.getmembers() if m.isfile() and Path(m.name).name == "bao"]
        check("one_binary", len(members) == 1 and 0 < members[0].size < 300*1024*1024)
        with t.extractfile(members[0]) as src, binary.open("xb") as dst: shutil.copyfileobj(src, dst)
    binary.chmod(0o700)
    check("binary_digest", sha256(binary) == BINARY_SHA)
    check("version", "v2.7.3" in cmd([str(binary), "version"]).decode())
    cert, key = root/"cert.pem", root/"key.pem"
    cmd(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
         "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost,IP:127.0.0.1",
         "-keyout", str(key), "-out", str(cert)])
    key.chmod(0o600)
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0)); port = sock.getsockname()[1]
    server = Server(root, binary, port, cert, key)
    store = root/"store"; store.mkdir(mode=0o700)
    def call(name, method, path, codes, payload=None, token=None):
        status, body = server.api(method, path, payload, token)
        report["http"][name] = status
        check(name, status in codes)
        return body
    def wrapped(name, token, ttl):
        conn = http.client.HTTPSConnection("127.0.0.1", port, context=server.ctx, timeout=12)
        try:
            headers = {"X-Vault-Token": token}
            if ttl is not None: headers["X-Vault-Wrap-TTL"] = ttl
            conn.request("GET", "/v1/lab/data/item", headers=headers)
            response = conn.getresponse(); raw = response.read(1048577)
            check(name+"_bounded", len(raw) <= 1048576)
            report["http"][name] = response.status
            return response.status, json.loads(raw) if raw else {}
        finally: conn.close()
    try:
        code, health = server.start(store)
        check("nondev_uninitialized", code == 501 and health.get("initialized") is False)
        initial = call("init", "POST", "sys/init", (200,), {"secret_shares":1,"secret_threshold":1})
        admin, share = initial["root_token"], initial["keys_base64"][0]; del initial
        data = call("unseal", "POST", "sys/unseal", (200,), {"key":share})
        check("unsealed", data.get("sealed") is False)
        call("kv_v2","POST","sys/mounts/lab",(200,204),{"type":"kv","options":{"version":"2"}},admin)
        a,b,c = (secrets.token_urlsafe(24) for _ in range(3))
        def write(name,path,value,cas=None,codes=(200,)):
            body={"data":{"value":value}}
            if cas is not None: body["options"]={"cas":cas}
            return call(name,"POST","lab/data/"+path,codes,body,admin).get("data",{}).get("version")
        if lane == "cas":
            check("optional_initial_v1",write("optional_initial","optional",a)==1)
            check("unconditional_duplicate_v2",write("optional_repeat","optional",a)==2)
            call("require_cas","POST","lab/config",(200,204),{"cas_required":True},admin)
            write("missing_cas_denied","item",a,codes=(400,))
            check("create_v1",write("create","item",a,0)==1)
            check("rotate_v2",write("rotate","item",b,1)==2)
            write("stale_cas_denied","item",c,1,(400,))
            write("exact_retry_denied","item",b,1,(400,))
            data=call("read_after_conflict","GET","lab/data/item",(200,),token=admin)
            check("one_rotation",data["data"]["metadata"]["version"]==2 and data["data"]["data"]["value"]==b)
            call("soft_delete","DELETE","lab/data/item",(200,204),token=admin)
            call("soft_deleted_latest_denied","GET","lab/data/item",(404,),token=admin)
            meta=call("soft_deleted_metadata","GET","lab/metadata/item",(200,),token=admin)
            check("soft_delete_retains_history",meta["data"]["current_version"]==2)
            call("hard_delete","DELETE","lab/metadata/item",(200,204),token=admin)
            call("hard_deleted_metadata_absent","GET","lab/metadata/item",(404,),token=admin)
            check("recreated_version_resets",write("recreate","item",c,0)==1)
            check("stale_incarnation_cas_matches",write("old_cas_after_recreate","item",a,1)==2)
            report["observations"]["cas_is_not_incarnation_fence"]=True
        else:
            write("item","item",a,0); write("sibling","sibling",b,0)
            policies={
                "wrapped-reader":'path "lab/data/item" { capabilities = ["read"] min_wrapping_ttl = "1s" max_wrapping_ttl = "60s" }',
                "metadata-reader":'path "lab/metadata/item" { capabilities = ["read"] }',
            }
            def issue(name):
                call("policy_"+name,"PUT","sys/policies/acl/"+name,(200,204),{"policy":policies[name]},admin)
                auth=call("issue_"+name,"POST","auth/token/create",(200,),
                    {"policies":[name],"ttl":"5m","explicit_max_ttl":"5m","no_default_policy":True,"renewable":False},admin)["auth"]
                return auth["client_token"],auth["accessor"]
            use,_=issue("metadata-reader")
            call("metadata_allowed","GET","lab/metadata/item",(200,),token=use)
            call("metadata_reader_data_denied","GET","lab/data/item",(403,),token=use)
            reader,accessor=issue("wrapped-reader")
            call("sibling_denied","GET","lab/data/sibling",(403,),token=reader)
            call("write_denied","POST","lab/data/item",(403,),{"data":{"value":c}},reader)
            call("delete_denied","DELETE","lab/metadata/item",(403,),token=reader)
            status,_=wrapped("unwrapped",reader,None); check("unwrapped_denied",status in (400,403))
            status,_=wrapped("over_max_ttl",reader,"61s"); check("over_max_denied",status in (400,403))
            status,response=wrapped("wrap",reader,"60s")
            check("wrapped_response",status==200 and not response.get("data"))
            info=response["wrap_info"]
            check("ttl_and_path",0<info["ttl"]<=60 and info["creation_path"]=="lab/data/item")
            handle=info["token"]
            lookup=call("lookup_wrap","POST","sys/wrapping/lookup",(200,),token=handle)
            check("lookup_path",lookup["data"]["creation_path"]=="lab/data/item")
            value=call("unwrap","POST","sys/wrapping/unwrap",(200,),token=handle)
            check("exact_value",value["data"]["data"]["value"]==a)
            call("second_unwrap_denied","POST","sys/wrapping/unwrap",(400,403),token=handle)
            status,response=wrapped("wrap_before_revoke",reader,"60s")
            check("second_wrapped",status==200 and not response.get("data"))
            handle2=response["wrap_info"]["token"]
            call("revoke_reader","POST","auth/token/revoke-accessor",(200,204),{"accessor":accessor},admin)
            status,_=wrapped("revoked_reader",reader,"60s"); check("revoked_reader_denied",status in (400,403))
            status,response=server.api("POST","sys/wrapping/unwrap",token=handle2)
            report["http"]["unwrap_after_reader_revocation"]=status
            check("post_revocation_classified",status in (200,400,403))
            if status==200: check("post_revocation_value",response["data"]["data"]["value"]==a)
            report["observations"]["preexisting_wrap_survives_revocation"]=status==200
    finally:
        try: server.stop()
        finally: report["cleanup"]["provider_stopped"]=server.proc is None or server.proc.poll() is not None

def main():
    if os.environ.get("GITHUB_ACTIONS")!="true" or os.environ.get("RUNNER_ENVIRONMENT")!="github-hosted" or os.geteuid()==0:
        raise SystemExit("ordinary disposable hosted runner required")
    archive,target=map(Path,sys.argv[1:3]); lane=sys.argv[3]
    if lane not in ("cas","wrap") or target.parent!=Path(os.environ["RUNNER_TEMP"]) or target.exists():
        raise SystemExit("invalid fixture inputs")
    report={"schema":"public.kv-v2-boundaries/v1","lane":lane,"synthetic_only":True,"product_tested":False,
            "checks":{},"http":{},"observations":{},"cleanup":{},"status":"FAIL"}
    try:
        with tempfile.TemporaryDirectory(prefix="kv-v2-boundaries-") as tmp: run(Path(tmp),archive,lane,report)
        report["cleanup"]["owned_scratch_removed"]=not Path(tmp).exists()
        if not all(report["cleanup"].values()): raise Failed("cleanup")
        report["status"]="PASS_UPSTREAM_EXPERIMENT"
    except Exception as exc:
        report["failure_class"]=type(exc).__name__
        if isinstance(exc,Failed): report["first_failure"]=str(exc)
    with target.open("x",encoding="utf-8") as f: json.dump(report,f,sort_keys=True,indent=2)
    print(json.dumps(report,sort_keys=True))
    return 0 if report["status"]=="PASS_UPSTREAM_EXPERIMENT" else 1

if __name__=="__main__": raise SystemExit(main())
