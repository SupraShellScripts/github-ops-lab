#!/usr/bin/env python3
"""Actual upstream Vaultwarden personal-locker experiment, synthetic identities only.

Retain only finite assertions and screenshots of masked/list states; no database,
browser profile, trace, tokens, credentials or logs are artifacts.
"""
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import socket
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.request

from playwright.sync_api import sync_playwright, expect

IMAGE = "ghcr.io/dani-garcia/vaultwarden:1.37.5"
SOURCE = "6ed6921cc2b0e03b4d74189574d2a5e71c512e97"


class Failure(Exception):
    pass


def command(args, timeout=120):
    p = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)
    if p.returncode:
        raise Failure("command_failed:" + Path(args[0]).name)
    return p.stdout


def exercise(root, out, report):
    def check(label, condition):
        report["checks"][label] = "PASS" if condition else "FAIL"
        if not condition:
            raise Failure(label)

    def docker(*args, timeout=120):
        return command(["docker", *args], timeout)

    suffix = secrets.token_hex(6)
    name = "locker-rdte-" + suffix
    volume = name + "-data"
    marker = "rdte.fixture=" + suffix
    owned_volume = False
    container_ids = []
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    endpoint = "https://127.0.0.1:" + str(port)
    cert, key = root / "cert.pem", root / "key.pem"
    command(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
             "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost,IP:127.0.0.1",
             "-keyout", str(key), "-out", str(cert)])
    key.chmod(0o600)
    tls = ssl.create_default_context(cafile=str(cert))
    pubkey = command(["openssl", "x509", "-in", str(cert), "-pubkey", "-noout"])
    der = subprocess.run(["openssl", "pkey", "-pubin", "-outform", "DER"], input=pubkey,
                         capture_output=True, check=True, timeout=10).stdout
    pin = base64.b64encode(hashlib.sha256(der).digest()).decode()
    report["source_commit"] = SOURCE
    report["stage"] = "image"
    docker("pull", "--platform", "linux/amd64", IMAGE, timeout=180)
    image = json.loads(docker("image", "inspect", IMAGE))[0]
    digest = next((v for v in image["RepoDigests"] if v.startswith(IMAGE.rsplit(":",1)[0]+"@sha256:")), "")
    check("immutable_upstream_image", bool(re.fullmatch(r"ghcr.io/dani-garcia/vaultwarden@sha256:[a-f0-9]{64}", digest)))
    report["image"] = {"reference":digest,"uncompressed_bytes":image["Size"],
                       "configured_user":image["Config"].get("User") or "default"}
    docker("pull", "--platform", "linux/amd64", digest)
    def start(signups):
        cid = docker("run", "-d", "--name", name, "--label", marker,
                     "--security-opt", "no-new-privileges:true", "--cpus", "2",
                     "--memory", "1g", "--pids-limit", "256",
                     "-p", "127.0.0.1:"+str(port)+":8080",
                     "--mount", "type=volume,source="+volume+",target=/data",
                     "--mount", "type=bind,source="+str(root)+",target=/fixture-tls,readonly",
                     "-e", "ROCKET_PORT=8080", "-e", "DOMAIN="+endpoint,
                     "-e", 'ROCKET_TLS={certs="/fixture-tls/cert.pem",key="/fixture-tls/key.pem"}',
                     "-e", "SIGNUPS_ALLOWED="+("true" if signups else "false"),
                     "-e", "SIGNUPS_VERIFY=false", "-e", "DISABLE_ICON_DOWNLOAD=true",
                     "-e", "SENDS_ALLOWED=false", "-e", "LOG_LEVEL=error",
                     digest, timeout=90).decode().strip()
        container_ids.append(cid)
        for _ in range(90):
            try:
                with urllib.request.urlopen(endpoint+"/",context=tls,timeout=2) as res:
                    if res.status == 200:
                        return cid
            except OSError:
                pass
            time.sleep(.5)
        raise Failure("verified_tls_readiness_timeout")

    def remove():
        docker("stop", "--time", "10", name)
        docker("rm", name)

    accounts = {
        "a": ("owner-a@example.com", "Synthetic Owner A", secrets.token_urlsafe(32)+"Aa1!"),
        "b": ("owner-b@example.com", "Synthetic Owner B", secrets.token_urlsafe(32)+"Aa1!"),
    }
    items = {
        "a": ("Synthetic build service", "fixture-build-user", secrets.token_urlsafe(32)),
        "b": ("Synthetic research service", "fixture-research-user", secrets.token_urlsafe(32)),
    }
    def screenshot(page, tag):
        # Capture only the vault list (no open editor, no secret value).
        for (_, _, secret) in list(accounts.values())+list(items.values()):
            if secret in page.locator("body").inner_text():
                raise Failure("plaintext_in_screenshot_surface")
        page.screenshot(path=str(out / (tag+".png")), full_page=True)
    try:
        # Random, never preexisting fixture names; no adjacent resources.
        check("fresh_owned_volume",volume not in docker("volume","ls","-q").decode().splitlines())
        docker("volume","create","--label",marker,volume)
        owned_volume=True
        first=start(True)
        check("verified_https_start",True)
        report["stage"]="browser"
        with sync_playwright() as pw:
            browser = pw.chromium.launch(executable_path=os.environ["CHROME_BIN"],
                         headless=True, args=["--ignore-certificate-errors-spki-list="+pin,
                                              "--disable-background-networking"])
            report["browser"]=browser.version
            def context(viewport=(1280,800)):
                ctx=browser.new_context(viewport={"width":viewport[0],"height":viewport[1]},
                                        locale="en-GB",permissions=["clipboard-read","clipboard-write"])
                ctx.route("**/*",lambda route:route.continue_()
                          if route.request.url.startswith(endpoint+"/") else route.abort())
                page=ctx.new_page()
                page.set_default_timeout(25000)
                page.goto(endpoint+"/",wait_until="domcontentloaded")
                expect(page.get_by_role("button",name="Continue",exact=True)).to_be_visible(timeout=30000)
                check("browser_secure_context",page.evaluate("window.isSecureContext && !!crypto.subtle"))
                return ctx,page
            def toast(page,text):
                node=page.locator("bit-toast").filter(has_text=text)
                expect(node).to_be_visible(timeout=25000)
                close=node.get_by_role("button",name="Close")
                if close.count():
                    close.click(force=True)
            def signup(page,owner):
                email,display,password=accounts[owner]
                # Observe finite status/path categories only, never raw request
                # bodies, query, credentials, response bodies or console text.
                events=[]; errors=[]
                def observe_response(response):
                    for label,route in (("send_verification","/identity/accounts/register/send-verification-email"),("finish","/identity/accounts/register/finish"),("login","/identity/connect/token"),("legacy_register","/api/accounts/register")):
                        if response.url.split("?",1)[0].endswith(route):
                            events.append({"operation":label,"status":response.status})
                def observe_error(error):
                    raw=str(error).lower()
                    category=next((v for v in ("crypto","wasm","webassembly","network","fetch","worker","password","typeerror") if v in raw),"other")
                    errors.append(category)
                page.on("response",observe_response)
                page.on("pageerror",observe_error)
                report["stage"]="signup_"+owner+"_open"
                page.get_by_role("link",name="Create account").click()
                page.get_by_label(re.compile("Email address")).fill(email)
                page.get_by_label("Name",exact=True).fill(display)
                report["stage"]="signup_"+owner+"_continue"
                page.get_by_role("button",name="Continue",exact=True).click()
                report["stage"]="signup_"+owner+"_password_fields"
                page.get_by_role("textbox",name="Master password * (required)",exact=True).fill(password)
                page.get_by_role("textbox",name=re.compile("Confirm master password")).fill(password)
                # The browser has intentionally no external network. Disable
                # the optional breach lookup for random synthetic passwords only;
                # this is not a production password policy recommendation.
                breach=page.get_by_role("checkbox",name=re.compile("Check known data breaches"))
                report["breach_checkbox_"+owner+"_initial"]=breach.is_checked()
                if breach.is_checked(): breach.uncheck()
                check("offline_synthetic_breach_lookup_disabled_"+owner,not breach.is_checked())
                report["stage"]="signup_"+owner+"_submit"
                page.get_by_role("button",name="Create account",exact=True).click()
                # A transient toast is not the account-creation oracle. Require
                # the actual authenticated vault and independently log in later.
                try:
                    add_later=page.get_by_text("Add it later",exact=True)
                    new_item=page.get_by_role("button",name="New item",exact=True)
                    new_menu=page.get_by_role("button",name="New",exact=True)
                    expect(add_later.or_(new_item).or_(new_menu).first).to_be_visible(timeout=35000)
                    if add_later.is_visible():
                        screenshot(page,"owner-"+owner+"-extension-onboarding")
                        add_later.click()
                        skip=page.get_by_role("button",name="Skip to web app",exact=True)
                        expect(skip).to_be_visible(timeout=10000)
                        screenshot(page,"owner-"+owner+"-extension-confirmation")
                        skip.click()
                    expect(new_item.or_(new_menu).first).to_be_visible(timeout=35000)
                except Exception:
                    report["signup_http"]=events[:20]
                    report["signup_error_categories"]=errors[:20]
                    report["signup_observation"]={"vault_title":bool(re.search("Vaults",page.title())),
                        "login_heading":page.get_by_role("heading",name="Log in",exact=True).count()>0,
                        "master_password_visible":page.get_by_role("textbox",name="Master password * (required)",exact=True).count()>0,
                        "known_success_toast":page.locator("bit-toast").filter(has_text="Your new account has been created").count()>0,
                        "known_invalid_email":page.get_by_text(re.compile("invalid email",re.I)).count()>0,
                        "known_password_policy":page.get_by_text(re.compile("password must|password requirements",re.I)).count()>0,
                        "known_registration_denied":page.get_by_text(re.compile("registration not allowed|already exists",re.I)).count()>0,
                        "known_network_error":page.get_by_text(re.compile("network error|unexpected error|failed to fetch",re.I)).count()>0}
                    # No credentials or raw errors in retained images. Mask all
                    # form inputs and alerts. Screenshot must be finite synthetic UI.
                    page.screenshot(path=str(out/("signup-"+owner+"-failure-masked.png")),full_page=True,
                        mask=[page.locator("input"),page.locator("textarea"),page.locator("bit-toast"),page.locator("[role=alert]")])
                    raise
                report["signup_http_"+owner]=events[:20]
                report["stage"]="signup_"+owner+"_vault_visible"
                page.remove_listener("response",observe_response)
                page.remove_listener("pageerror",observe_error)
            def login(page,owner):
                email,_,password=accounts[owner]
                report["stage"]="login_"+owner+"_start"
                page.get_by_label(re.compile("Email address")).fill(email)
                page.get_by_role("button",name="Continue",exact=True).click()
                page.get_by_role("textbox",name="Master password * (required)",exact=True).fill(password)
                page.get_by_role("button",name="Log in",exact=True).click()
                report["stage"]="login_"+owner+"_vault"
                expect(page).to_have_title(re.compile("Vaults.*Vaultwarden Web"),timeout=35000)
            def row(page,owner):
                return page.get_by_role("row").filter(has_text=items[owner][0])
            def add(page,owner):
                label,user,secret=items[owner]
                report["stage"]="add_"+owner+"_open"
                new_item=page.get_by_role("button",name="New item",exact=True)
                if new_item.is_visible():
                    new_item.click()
                else:
                    page.get_by_role("button",name="New",exact=True).click()
                    page.get_by_role("menuitem",name="Login",exact=True).click()
                page.get_by_role("textbox",name="Item name * (required)",exact=True).fill(label)
                page.get_by_role("textbox",name="Username",exact=True).fill(user)
                page.get_by_role("textbox",name="Password",exact=True).fill(secret)
                report["stage"]="add_"+owner+"_save"
                page.get_by_role("button",name="Save",exact=True).click()
                toast(page,"Item added")
                page.get_by_role("button",name="Close",exact=True).click()
                expect(row(page,owner)).to_be_visible()
            def verify_item(page,owner,other,tag):
                report["stage"]="verify_"+tag
                label,user,secret=items[owner]
                expect(row(page,owner)).to_be_visible()
                expect(row(page,other)).to_have_count(0)
                check(tag+"_isolated_vault_list",True)
                screenshot(page,tag)
                row(page,owner).get_by_role("button",name=label,exact=True).click()
                page.get_by_test_id("copy-username").click()
                toast(page,"Username copied")
                check(tag+"_exact_username",page.evaluate("navigator.clipboard.readText()")==user)
                page.get_by_test_id("copy-password").click()
                toast(page,"Password copied")
                check(tag+"_exact_password",page.evaluate("navigator.clipboard.readText()")==secret)
                page.evaluate("navigator.clipboard.writeText('')")
                page.get_by_role("button",name="Close",exact=True).click()

            ca,pa=context()
            screenshot(pa,"stock-login")
            signup(pa,"a");check("owner_a_native_vault_signup",True)
            add(pa,"a");check("owner_a_create_item",True)
            ca.close()
            cb,pb=context()
            signup(pb,"b");check("owner_b_native_vault_signup",True)
            add(pb,"b");check("owner_b_create_item",True)
            verify_item(pb,"b","a","owner-b")
            cb.close()
            ca,pa=context();login(pa,"a")
            verify_item(pa,"a","b","owner-a")
            ca.close()
            report["stage"]="retained_restart"
            remove()
            second=start(False)
            check("new_container_retained_volume",first!=second)
            ca,pa=context()
            login(pa,"a")
            verify_item(pa,"a","b","owner-a-restart")
            row(pa,"a").get_by_label("Options",exact=True).click()
            pa.get_by_role("menuitem",name="Delete",exact=True).click()
            pa.get_by_role("button",name="Yes",exact=True).click()
            toast(pa,"Item sent to bin")
            expect(row(pa,"a")).to_have_count(0)
            check("soft_delete_removed_from_active_vault",True)
            screenshot(pa,"owner-a-after-delete")
            ca.close()
            cb,pb=context()
            login(pb,"b")
            verify_item(pb,"b","a","owner-b-after-a-delete")
            cb.close()
            browser.close()
        report["stage"]="database_observation"
        docker("stop","--time","10",name)
        db=root/"private-db-observation"
        docker("cp",name+":/data/db.sqlite3",str(db))
        raw=db.read_bytes()
        check("nonempty_sqlite_database",raw.startswith(b"SQLite format 3\x00"))
        check("fixture_secret_absent_from_main_db_bytes",
              all(x[2].encode() not in raw for x in list(accounts.values())+list(items.values())))
        db.unlink()
        docker("rm",name)
        report["scope"]="stock_personal_vault_only_no_hlib_no_agent_delegation"
    finally:
        ids=docker("ps","-aq","--filter","label="+marker).decode().split()
        if ids:
            docker("rm","-f",*ids)
        report["cleanup"]["owned_containers_absent"]=not docker("ps","-aq","--filter","label="+marker).strip()
        if owned_volume:
            docker("volume","rm",volume)
        report["cleanup"]["owned_volume_absent"]=volume not in docker("volume","ls","-q").decode().splitlines()


def main():
    if os.environ.get("GITHUB_ACTIONS")!="true" or os.environ.get("RUNNER_ENVIRONMENT")!="github-hosted" or os.geteuid()==0:
        raise SystemExit("ordinary disposable hosted runner required")
    out=Path(sys.argv[1])
    if out.parent!=Path(os.environ["RUNNER_TEMP"]) or out.exists():
        raise SystemExit("invalid output")
    out.mkdir(mode=0o700)
    report={"schema":"public.vaultwarden-locker/v1","status":"FAIL","product_tested":False,
            "synthetic_only":True,"checks":{},"cleanup":{},"images":{},"stage":"admission"}
    try:
        with tempfile.TemporaryDirectory(prefix="vaultwarden-rdte-") as tmp:
            exercise(Path(tmp),out,report)
        report["cleanup"]["owned_scratch_removed"]=not Path(tmp).exists()
        if not all(report["cleanup"].values()):
            raise Failure("cleanup")
        report["status"]="PASS_STOCK_LOCKER_ONLY"
    except Exception as exc:
        report["failure_class"]=type(exc).__name__
        if isinstance(exc,Failure):
            report["first_failure"]=str(exc)
    for p in sorted(out.glob("*.png")):
        report["images"][p.name]={"bytes":p.stat().st_size,"sha256":hashlib.sha256(p.read_bytes()).hexdigest()}
    (out/"report.json").write_text(json.dumps(report,indent=2,sort_keys=True)+"\n")
    print(json.dumps(report,sort_keys=True))
    return 0 if report["status"]=="PASS_STOCK_LOCKER_ONLY" else 1


if __name__=="__main__":
    raise SystemExit(main())
