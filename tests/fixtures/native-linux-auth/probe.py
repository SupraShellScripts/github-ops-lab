#!/usr/bin/env python3
"""Public synthetic Linux PAM/NSS and Unix peer credential compatibility probe.

Only for a disposable GitHub-hosted Linux VM. No product code, real user
credentials, private repository, network listener, or persistent host changes.
The fixture owns its randomly named accounts, groups, PAM service and socket.
"""
import hashlib
import json
import os
from pathlib import Path
import pwd
import grp
import secrets
import shutil
import socket
import stat
import struct
import subprocess
import sys
import tempfile

PATH = "/usr/sbin:/usr/bin:/sbin:/bin"
os.environ["PATH"] = PATH

class Failure(Exception):
    pass

def command(args, data=None, *, allow_failure=False, **kwargs):
    proc = subprocess.run(args, input=data, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL, timeout=20, **kwargs)
    if not allow_failure and proc.returncode != 0:
        raise Failure("command_failed:" + Path(args[0]).name)
    return proc

def absent(name, lookup):
    try:
        lookup(name)
    except KeyError:
        return True
    return False

def main():
    if (len(sys.argv) != 2 or os.geteuid() != 0
            or os.environ.get("GITHUB_ACTIONS") != "true"
            or os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted"):
        raise SystemExit("requires disposable GitHub-hosted Linux VM")
    report_path = Path(sys.argv[1])
    if report_path.parent != Path(os.environ["RUNNER_TEMP"]) or report_path.exists():
        raise SystemExit("invalid or occupied report path")
    result = {"schema": "public.native-linux-auth-smoke/v1",
              "synthetic_only": True, "product_tested": False,
              "platform": os.uname().sysname, "architecture": os.uname().machine,
              "kernel_release": os.uname().release, "checks": {},
              "cleanup": {}, "status": "FAIL"}
    checks = result["checks"]
    stage = "preflight"
    users, groups = [], []
    service_created = False
    suffix = secrets.token_hex(5)
    subject, broker, eligible = ("rdts"+suffix, "rdtb"+suffix, "rdtg"+suffix)
    service = "rdte-native-"+suffix
    service_path = Path("/etc/pam.d") / service
    nss_path = Path("/etc/nsswitch.conf")
    initial_nss = nss_path.read_bytes()
    result["stock_nss_sha256"] = hashlib.sha256(initial_nss).hexdigest()

    def require(label, value):
        checks[label] = "PASS" if value else "FAIL"
        if not value:
            raise Failure(label)

    def new_user(name):
        if not absent(name, pwd.getpwnam) or not absent(name, grp.getgrnam):
            raise Failure("synthetic_name_collision")
        # Reserve only fresh, random fixture names; clean even partial create.
        users.append(name)
        groups.append(name)
        command(["useradd", "--no-create-home", "--user-group", "--shell",
                 "/usr/sbin/nologin", name])

    def password(name, value):
        command(["chpasswd"], (name+":"+value+"\n").encode())

    try:
        for tool in ("pamtester", "unshare", "mount", "useradd", "groupadd",
                     "chpasswd", "usermod", "chage", "gpasswd", "getent"):
            require("tool_"+tool, shutil.which(tool) is not None)
        require("independent_mount_namespace",
                command(["unshare", "--mount", "--propagation", "private",
                         "/usr/bin/true"], allow_failure=True).returncode == 0)
        stage = "owned_fixture"
        new_user(subject)
        new_user(broker)
        require("fresh_eligibility_group", absent(eligible, grp.getgrnam))
        groups.append(eligible)
        command(["groupadd", eligible])
        secret = secrets.token_urlsafe(32)
        replacement = secrets.token_urlsafe(32)
        wrong = secrets.token_urlsafe(32)
        password(subject, secret)
        # Exclusive creation: never replace a pre-existing PAM service.
        fd = os.open(service_path, os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW, 0o644)
        service_created = True
        with os.fdopen(fd, "wb") as f:
            f.write(b"auth required pam_unix.so\naccount required pam_unix.so\n")
        uid, gid = pwd.getpwnam(subject).pw_uid, pwd.getpwnam(subject).pw_gid
        buid, bgid = pwd.getpwnam(broker).pw_uid, pwd.getpwnam(broker).pw_gid
        egid = grp.getgrnam(eligible).gr_gid
        require("ordinary_distinct_identities", uid > 0 and buid > 0 and uid != buid and gid != bgid)
        with tempfile.TemporaryDirectory(prefix="rdte-native-") as tmp:
            nss = Path(tmp)/"nsswitch.conf"
            lines = initial_nss.decode("utf-8").splitlines()
            names = {"passwd", "group", "shadow"}
            observed = set()
            out = []
            for line in lines:
                key = line.split(":",1)[0].strip()
                if key in names and ":" in line:
                    require("unique_nss_"+key, key not in observed)
                    observed.add(key)
                    out.append(key+": files")
                else:
                    out.append(line)
            out += [name+": files" for name in sorted(names-observed)]
            nss.write_text("\n".join(out)+"\n")
            nss.chmod(0o644)
            # Only the disposable child namespace sees this read-only mapping.
            # Never bind or inspect a password database.
            def in_ns(args, data=None):
                proc = command(["unshare","--mount","--propagation","private",
                    "/bin/sh","-c",
                    'mount --bind "$1" /etc/nsswitch.conf && mount -o remount,bind,ro /etc/nsswitch.conf || exit 125; shift; exec "$@"',
                    "rdte",str(nss),*args],data,allow_failure=True)
                if proc.returncode not in (0,1,2):
                    raise Failure("namespace_or_command_incomplete")
                return proc
            inside = in_ns(["/bin/cat","/etc/nsswitch.conf"])
            require("files_only_namespace", inside.returncode == 0 and inside.stdout == nss.read_bytes())
            require("outer_nss_unmodified", nss_path.read_bytes() == initial_nss)
            record = in_ns(["getent","-s","files","passwd",subject])
            require("native_local_account",
                    record.returncode == 0 and record.stdout.split(b":")[0] == subject.encode())
            def pam(operation, value=None):
                data = None if value is None else (value+"\n").encode()
                proc = in_ns(["pamtester",service,subject,operation], data)
                if proc.returncode not in (0,1):
                    raise Failure("pamtester_incomplete")
                return proc.returncode == 0
            def member():
                p = in_ns(["id","-G",subject])
                if p.returncode != 0:
                    raise Failure("native_group_lookup")
                return egid in [int(x) for x in p.stdout.split()]
            stage = "native_pam_lifecycle"
            require("valid_password",pam("authenticate",secret))
            require("valid_account",pam("acct_mgmt"))
            require("wrong_password_refused",not pam("authenticate",wrong))
            require("initial_group_absent",not member())
            command(["gpasswd","-a",subject,eligible])
            require("added_group_visible",member())
            command(["gpasswd","-d",subject,eligible])
            require("removed_group_visible",not member())
            password(subject,replacement)
            require("old_password_refused",not pam("authenticate",secret))
            require("new_password_accepted",pam("authenticate",replacement))
            command(["usermod","-L",subject])
            require("locked_password_refused",not pam("authenticate",replacement))
            result["locked_password_account_check"] = "ALLOWED" if pam("acct_mgmt") else "REFUSED"
            command(["usermod","-U",subject])
            require("unlocked_password_accepted",pam("authenticate",replacement))
            command(["chage","-E","1",subject])
            require("expired_account_refused",not pam("acct_mgmt"))
            command(["chage","-E","-1",subject])
            require("restored_account_accepted",pam("acct_mgmt"))
            stage = "unix_peer_credentials"
            with tempfile.TemporaryDirectory(prefix="rdte-peer-",dir="/run") as directory:
                os.chmod(directory,0o755)
                path = str(Path(directory)/"auth.sock")
                with socket.socket(socket.AF_UNIX,socket.SOCK_STREAM) as listener:
                    listener.bind(path)
                    os.chown(path,0,bgid)
                    os.chmod(path,0o660)
                    st = os.lstat(path)
                    require("root_owned_group_socket", stat.S_ISSOCK(st.st_mode) and
                            st.st_uid == 0 and st.st_gid == bgid and stat.S_IMODE(st.st_mode) == 0o660)
                    listener.listen(2)
                    listener.settimeout(2)
                    child = ("import socket,sys\n"
                             "s=socket.socket(socket.AF_UNIX)\n"
                             "try: s.connect(sys.argv[1])\n"
                             "except PermissionError: sys.exit(77)\n"
                             "finally: s.close()\n")
                    good = command(["/usr/bin/python3","-c",child,path],allow_failure=True,
                                   user=buid,group=bgid,extra_groups=[])
                    require("ordinary_broker_connects",good.returncode == 0)
                    conn,_ = listener.accept()
                    with conn:
                        pid,peeruid,peergid = struct.unpack("3i",conn.getsockopt(socket.SOL_SOCKET,socket.SO_PEERCRED,12))
                        require("kernel_peer_identity",pid>0 and peeruid==buid and peergid==bgid)
                    denied = command(["/usr/bin/python3","-c",child,path],allow_failure=True,
                                     user=uid,group=gid,extra_groups=[])
                    require("unrelated_user_socket_permission_denied",denied.returncode == 77)
                    listener.settimeout(0.2)
                    try:
                        unexpected,_ = listener.accept()
                    except socket.timeout:
                        no_peer = True
                    else:
                        unexpected.close()
                        no_peer = False
                    require("no_unrelated_peer_admitted",no_peer)
                os.unlink(path)
            stage = "deletion"
            command(["userdel",subject])
            require("deleted_local_account_absent",absent(subject,pwd.getpwnam))
            require("deleted_password_refused",not pam("authenticate",replacement))
            require("deleted_account_refused",not pam("acct_mgmt"))
            # pamtester reports success/failure rather than a typed PAM errno.
            # Positive controls and the scoped namespace preflight bound this
            # observation; do not infer a precise PAM cause from exit code alone.
            result["pam_negative_evidence"] = "pamtester_exit_status_observation"
            result["status"] = "PASS_NATIVE_PRIMITIVES_ONLY"
    except Exception as exc:
        result["first_failure_stage"] = stage
        result["failure_class"] = type(exc).__name__
        if isinstance(exc,Failure):
            result["first_failure"] = str(exc)
    finally:
        for name in reversed(users):
            try:
                if not absent(name,pwd.getpwnam):
                    command(["userdel",name])
            except Exception:
                pass
        for name in reversed(groups):
            try:
                if not absent(name,grp.getgrnam):
                    command(["groupdel",name])
            except Exception:
                pass
        if service_created:
            try:
                service_path.unlink()
            except OSError:
                pass
        result["cleanup"] = {
            "owned_users_absent": all(absent(name,pwd.getpwnam) for name in users),
            "owned_groups_absent": all(absent(name,grp.getgrnam) for name in groups),
            "owned_pam_service_absent": not service_created or not service_path.exists(),
            "outer_nss_unchanged": nss_path.read_bytes() == initial_nss}
        if not all(result["cleanup"].values()):
            result["status"] = "FAIL_CLEANUP"
        with report_path.open("x",encoding="utf-8") as f:
            json.dump(result,f,sort_keys=True,indent=2)
        report_path.chmod(0o644)
        print(json.dumps(result,sort_keys=True))
    return 0 if result["status"] == "PASS_NATIVE_PRIMITIVES_ONLY" else 1

if __name__ == "__main__":
    raise SystemExit(main())
