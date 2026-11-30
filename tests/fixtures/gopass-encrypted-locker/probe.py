#!/usr/bin/env python3
"""Actual upstream gopass/GnuPG/Git locker lifecycle. Synthetic keys only."""
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import subprocess
import sys
import tarfile
import tempfile
import time

ARCHIVE_SHA="956a8492d154245f29df481aa3cc6439789a047e1d942aeccc2daf2a6a94daa4"

class Failure(Exception): pass

def sha(path):
    with open(path,"rb") as f: return hashlib.file_digest(f,"sha256").hexdigest()

def exercise(root,archive,out,report):
    def check(label,condition):
        report["checks"][label]="PASS" if condition else "FAIL"
        if not condition: raise Failure(label)
    check("official_release_digest",sha(archive)==ARCHIVE_SHA)
    binary=root/"gopass"
    with tarfile.open(archive,"r:gz") as tar:
        entries=[m for m in tar.getmembers() if m.isfile() and Path(m.name).name=="gopass"]
        check("single_expected_binary",len(entries)==1 and 0<entries[0].size<150*1024*1024)
        with tar.extractfile(entries[0]) as src,binary.open("xb") as dst:
            dst.write(src.read())
    binary.chmod(0o700)
    report["binary_bytes"]=binary.stat().st_size
    report["binary_sha256"]=sha(binary)
    def call(args,env,*,data=None,ok=True,timeout=40):
        p=subprocess.run(args,input=data,stdin=subprocess.DEVNULL if data is None else None,
                         stdout=subprocess.PIPE,stderr=subprocess.PIPE,env=env,cwd=root,timeout=timeout)
        if ok and p.returncode!=0: raise Failure("command_failed:"+Path(args[0]).name+":"+str(p.returncode))
        return p
    def persona(label):
        home=root/label;home.mkdir(mode=0o700)
        gnupg=home/"gpg";gnupg.mkdir(mode=0o700)
        conf=home/"config";conf.mkdir(mode=0o700)
        env={"PATH":"/usr/bin:/bin","HOME":str(home),"GNUPGHOME":str(gnupg),
             "XDG_CONFIG_HOME":str(conf),"XDG_DATA_HOME":str(home/"data"),
             "XDG_CACHE_HOME":str(home/"cache"),"GOPASS_CONFIG":str(conf/"gopass-config"),
             "GOPASS_CONFIG_NOSYSTEM":"1","GOPASS_CONFIG_NO_MIGRATE":"1",
             "CHECKPOINT_DISABLE":"1","LANG":"C.UTF-8","TERM":"dumb",
             "GIT_CONFIG_NOSYSTEM":"1","GIT_CONFIG_GLOBAL":"/dev/null",
             "GIT_TERMINAL_PROMPT":"0","GIT_AUTHOR_NAME":"Disposable Locker",
             "GIT_COMMITTER_NAME":"Disposable Locker",
             "GIT_AUTHOR_EMAIL":"locker@example.test","GIT_COMMITTER_EMAIL":"locker@example.test"}
        return env
    a,b=persona("a"),persona("b")
    def gpg(env,*args,data=None,ok=True):
        return call(["/usr/bin/gpg","--batch","--no-tty",*args],env,data=data,ok=ok,timeout=60)
    def gp(env,*args,data=None,ok=True):
        return call([str(binary),*args],env,data=data,ok=ok)
    def git(*args):
        return call(["git","-C",str(store),*args],a).stdout
    def fingerprint(env):
        p=gpg(env,"--with-colons","--list-secret-keys")
        line=next(l for l in p.stdout.decode().splitlines() if l.startswith("fpr:"))
        value=line.split(":")[9]
        if not re.fullmatch(r"[A-F0-9]{40}",value):raise Failure("invalid_fingerprint")
        return value
    store=root/"store"
    name="synthetic/build-service"
    all_secrets=[]
    transcript=[]
    try:
        report["stage"]="key_generation"
        for label,env in (("a",a),("b",b)):
            # Passwordless synthetic keys only in the short-lived 0700 owned
            # test keyrings. Not a real key enrollment recommendation.
            gpg(env,"--pinentry-mode","loopback","--passphrase","","--quick-generate-key",
                "Synthetic "+label+" <"+label+"@example.test>","default","default","1d")
        af,bf=fingerprint(a),fingerprint(b)
        check("independent_keyrings",af!=bf)
        version=gp(a,"version").stdout.decode(errors="replace")
        check("exact_upstream_version","1.17.5" in version)
        report["version"]="1.17.5"
        report["stage"]="init"
        gp(a,"init","--crypto","gpgcli","--storage","gitfs","--path",str(store),af)
        check("actual_git_store",(store/".git").is_dir() and (store/".gpg-id").is_file())
        check("no_git_remotes",not git("remote").strip())
        report["stage"]="personal_item"
        first=secrets.token_urlsafe(32).encode();all_secrets.append(first)
        gp(a,"insert","--force",name,data=first+b"\nusername: fixture-builder\n")
        cipher=store/(name+".gpg")
        check("encrypted_file_present",cipher.is_file() and first not in cipher.read_bytes())
        check("exact_cli_password_read",gp(a,"show","--password",name).stdout.strip()==first)
        check("exact_structured_metadata",gp(a,"show",name,"username").stdout.strip()==b"fixture-builder")
        check("safe_display_masks_password",first not in gp(a,"show","--safe",name).stdout)
        listing=gp(a,"list","--flat").stdout.decode().splitlines()
        check("actual_item_list",name in listing)
        transcript.append("gopass list --flat\n"+name)
        def decrypt(env,content):
            return gpg(env,"--decrypt",data=content,ok=False)
        def readable(env,content,value):
            p=decrypt(env,content)
            return p.returncode==0 and p.stdout.splitlines()[0]==value
        def unreadable(env,content):
            p=decrypt(env,content)
            return p.returncode!=0 and not p.stdout
        check("owner_a_decrypt_positive",readable(a,cipher.read_bytes(),first))
        check("unrelated_key_b_decrypt_denied",unreadable(b,cipher.read_bytes()))
        report["stage"]="sharing"
        def stored_recipients():
            # Match upstream Unmarshal: strip inline comments and whitespace.
            return {line.split("#",1)[0].strip() for line in (store/".gpg-id").read_text().splitlines() if line.split("#",1)[0].strip()}
        before_recipients=stored_recipients()
        check("one_original_recipient",len(before_recipients)==1)
        public_b=gpg(b,"--export",bf).stdout
        gpg(a,"--import",data=public_b)
        gp(a,"recipients","add","--force",bf)
        shared=cipher.read_bytes()
        check("shared_cipher_b_actual_decrypt",readable(b,shared,first))
        check("shared_cipher_a_actual_decrypt",readable(a,shared,first))
        shared_commit=git("rev-parse","HEAD").decode().strip()
        check("shared_revision_committed",git("show",shared_commit+":"+name+".gpg")==shared)
        report["stage"]="remove_recipient"
        # AddRecipient canonicalizes the input (GPG may add a 0x prefix).
        # Use the exact literal recorded by the upstream recipient store.
        after_recipients=stored_recipients()
        added=after_recipients-before_recipients
        check("exact_recipient_id_recorded",len(added)==1 and len(after_recipients)==2 and before_recipients<=after_recipients)
        literal=next(iter(added))
        # Verify the exact stored literal resolves to B's primary fingerprint,
        # regardless of whether the donor used a short ID, email or full ID.
        listed=gpg(a,"--with-colons","--fingerprint","--list-keys",literal).stdout.decode().splitlines()
        fingerprints=[line.split(":")[9] for line in listed if line.startswith("fpr:")]
        check("stored_literal_resolves_to_added_key",sum(line.startswith("pub:") for line in listed)==1 and fingerprints[0]==bf)
        report["observations"]["added_recipient_identifier_length"]=len(literal)
        removal=gp(a,"recipients","remove","--store","","--force",literal,ok=False)
        if removal.returncode!=0:
            raw=(removal.stdout+removal.stderr).lower()
            report["observations"]["remove_error_category"]=next((label for phrase,label in
                [(b"recipient not in store","recipient_not_found"),(b"cannot remove all recipients","all_recipients"),
                 (b"failed to commit","commit_failed"),(b"failed to add file","git_stage_failed"),
                 (b"failed to save recipients","save_failed"),(b"reencrypt","reencryption_failed"),
                 (b"failed to encrypt","encrypt_failed"),(b"failed to decrypt","decrypt_failed")]
                if phrase in raw),"unclassified")
            report["observations"]["remove_exit_code"]=removal.returncode
            raise Failure("recipient_removal_failed")
        check("removed_b_current_cipher_denied",unreadable(b,cipher.read_bytes()))
        check("removed_b_historical_git_cipher_still_decrypts",readable(b,git("show",shared_commit+":"+name+".gpg"),first))
        # Removing a recipient is not credential rotation. Retained versions
        # can still be decrypted by the formerly authorized recipient.
        report["stage"]="rotation"
        gp(a,"generate","--force","--symbols","--strict",name,"32")
        rotated=gp(a,"show","--password",name).stdout.strip();all_secrets.append(rotated)
        check("actual_generated_rotation",len(rotated)==32 and rotated!=first and
              any(48<=x<=57 for x in rotated) and any(65<=x<=90 for x in rotated) and
              any(97<=x<=122 for x in rotated) and any(not chr(x).isalnum() for x in rotated))
        check("new_cipher_denied_to_removed_b",unreadable(b,cipher.read_bytes()))
        check("new_cipher_decrypts_for_a",readable(a,cipher.read_bytes(),rotated))
        check("history_preserves_old_copy",readable(b,git("show",shared_commit+":"+name+".gpg"),first))
        versions=git("log","--format=%H","--",name+".gpg").decode().splitlines()
        check("multiple_actual_git_versions",len(versions)>=4)
        report["observations"]["credential_git_versions"]=len(versions)
        report["stage"]="generators"
        sample=gp(a,"pwgen","--one-per-line","--symbols","24","16").stdout.splitlines()
        check("actual_password_generator",len(sample)==16 and len(set(sample))==16 and all(len(x)==24 for x in sample))
        all_secrets.extend(sample)
        for lang in ("en","de"):
            result=gp(a,"pwgen","--one-per-line","--xkcd","--xkcd-lang",lang,"5","1").stdout.strip()
            check("actual_"+lang+"_passphrase",bool(result) and len(result)>=10)
            all_secrets.append(result)
        report["stage"]="delete"
        gp(a,"rm","--force",name)
        check("deleted_from_current_store",not cipher.exists() and name not in gp(a,"list","--flat").stdout.decode().splitlines())
        check("deleted_read_refused",gp(a,"show","--password","--nofuzzysearch",name,ok=False).returncode!=0)
        check("delete_does_not_erase_git_history",readable(b,git("show",shared_commit+":"+name+".gpg"),first))
        # Actual plaintext search over the bounded store and git object payloads.
        # Git objects are compressed; use cat-file rather than only raw files.
        objects=git("rev-list","--objects","--all").decode().splitlines()
        blobs=0
        for line in objects:
            oid=line.split()[0]
            if git("cat-file","-t",oid).strip()==b"blob":
                payload=git("cat-file","blob",oid);blobs+=1
                if any(secret in payload for secret in all_secrets):
                    raise Failure("plaintext_in_git_blob")
        check("no_fixture_plaintext_in_git_blobs",blobs>0)
        report["observations"]["checked_git_blobs"]=blobs
        report["observations"]["scope"]="gpg_recipient_boundary_not_hlib_or_os_process_isolation"
        report["observations"]["history_revocation_limit"]="prior_shared_cipher_remains_decryptable"
        transcript.extend(["gopass recipients add [synthetic recipient B] — actual encrypted share passed",
                           "gopass recipients remove [synthetic recipient B] — current ciphertext denied",
                           "gopass generate — actual 32-character rotation passed",
                           "gopass rm — current item absent; historical ciphertext retained",
                           "Evidence contains no key, ciphertext, password, or actual personal data."])
        text="\n\n".join(transcript)+"\n"
        check("transcript_no_synthetic_secrets",all(x not in text.encode() for x in all_secrets))
        (out/"sanitized-cli-transcript.txt").write_text(text)
    finally:
        cleanup=[]
        for env in (a,b):
            cleanup.append(call(["/usr/bin/gpgconf","--kill","all"],env,ok=False,timeout=10).returncode==0)
        report["cleanup"]["owned_gpg_agents_stop_commands_succeeded"]=all(cleanup)

def main():
    if os.environ.get("GITHUB_ACTIONS")!="true" or os.environ.get("RUNNER_ENVIRONMENT")!="github-hosted" or os.geteuid()==0:
        raise SystemExit("ordinary disposable hosted runner required")
    archive,out=map(Path,sys.argv[1:])
    if out.parent!=Path(os.environ["RUNNER_TEMP"]) or out.exists():raise SystemExit("invalid output")
    out.mkdir(mode=0o700)
    report={"schema":"public.gopass-locker/v1","synthetic_only":True,"product_tested":False,
            "checks":{},"observations":{},"cleanup":{},"status":"FAIL","stage":"admission"}
    try:
        with tempfile.TemporaryDirectory(prefix="gopass-rdte-") as tmp:
            try: exercise(Path(tmp),archive,out,report)
            finally: owned=Path(tmp)
        report["cleanup"]["owned_keyrings_store_scratch_removed"]=not owned.exists()
        if not all(report["cleanup"].values()):raise Failure("cleanup")
        report["status"]="PASS_UPSTREAM_ENCRYPTED_LOCKER_ONLY"
    except Exception as e:
        if "owned" in locals(): report["cleanup"]["owned_keyrings_store_scratch_removed"]=not owned.exists()
        report["failure_class"]=type(e).__name__
        if isinstance(e,Failure):report["first_failure"]=str(e)
    (out/"report.json").write_text(json.dumps(report,indent=2,sort_keys=True)+"\n")
    print(json.dumps(report,sort_keys=True))
    return 0 if report["status"]=="PASS_UPSTREAM_ENCRYPTED_LOCKER_ONLY" else 1
if __name__=="__main__":raise SystemExit(main())
