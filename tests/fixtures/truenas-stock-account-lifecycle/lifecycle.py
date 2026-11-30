#!/usr/bin/env python3
"""Distinct stock 25.10.8 lifecycle hypothesis, using pinned public boot fixture.
Only synthetic disposable VM accounts. No HLIB private product or real site.
"""
import json
from pathlib import Path
import runpy
import secrets
import sys
import time

# The workflow verifies the exact public fixture commit before running.
upstream=Path(sys.argv[1]).resolve(strict=True)
sys.path.insert(0,str(upstream))
import stock_auth_hil as stock

def qualify(port,pin):
    receipt={"schema":"public.truenas25.10.8-account-lifecycle/v1",
             "synthetic_only":True,"private_product_tested":False,
             "state":"INCOMPLETE_OR_NEGATIVE","semantic_auth_policy":"PENDING_SECURITY_REVIEW",
             "checks":{},"observations":{},"cleanup":"GUEST_DISK_TEARDOWN_REQUIRED",
             "no_role_login":"NOT_RUN","auth_logout":"NOT_RUN"}
    checks=receipt["checks"]; obs=receipt["observations"]
    admin_secret=secrets.token_urlsafe(32)
    original=secrets.token_urlsafe(32)
    replacement=secrets.token_urlsafe(32)
    admin=None; groups=[]; uid=None; privilege=None
    username="fixture_local_lifecycle"
    def require(label,condition):
        checks[label]="PASS" if condition else "FAIL"
        if not condition: raise stock.HILBoundary(label)
    def login(rpc,name,password,info=True):
        return rpc.call("auth.login_ex",{"mechanism":"PASSWORD_PLAIN","username":name,
                        "password":password,"login_options":{"user_info":info}})
    def positive(label,password,primary):
        session=stock.StockRPC(port,pin)
        try:
            auth=login(session,username,password)
            result=stock.login_outcome(auth)
            obs[label+"_login"]=result
            require(label+"_success",result=="SUCCESS")
            info=auth.get("user_info")
            first=stock.strict_local_uid(info)
            require(label+"_strict_local_authority",first is not None and first>0
                    and info.get("source")=="LOCAL" and info.get("pw_name")==username
                    and info.get("pw_gid")==primary and auth.get("authenticator")=="LEVEL_1"
                    and info.get("account_attributes")==["LOCAL"])
            current=session.call("auth.me")
            require(label+"_fresh_identity",stock.strict_local_uid(current)==first
                    and current.get("pw_gid")==primary and current.get("pw_name")==username
                    and current.get("source")=="LOCAL"
                    and current.get("account_attributes")==["LOCAL"])
            # Observe, not infer, supplementary group shape. No IDs serialized.
            grouplist=current.get("grouplist")
            obs[label+"_grouplist_shape"]="NULL" if grouplist is None else (
                "LIST" if isinstance(grouplist,list) else "OTHER")
            obs[label+"_supplementary_present"]=isinstance(grouplist,list) and eligible_gid in grouplist
            require(label+"_logout",session.call("auth.logout") is True)
            try:
                session.call("auth.me")
            except stock.APIRefusal as exc:
                obs[label+"_postlogout_category"]=exc.category
                require(label+"_typed_postlogout_denial",exc.category=="NOT_AUTHENTICATED")
            else:
                require(label+"_typed_postlogout_denial",False)
            return first
        finally:
            session.close()
    def negative(label,password):
        session=stock.StockRPC(port,pin)
        try:
            outcome=stock.login_outcome(login(session,username,password))
            obs[label+"_login"]=outcome
            if outcome=="SUCCESS":
                session.call("auth.logout")
            require(label+"_explicit_auth_refusal",outcome=="AUTH_ERR")
        finally:session.close()
    def group(name):
        ident=admin.call("group.create",{"name":name,"smb":False})
        require(name+"_created",type(ident) is int)
        groups.append(ident)
        value=admin.call("group.query",[["id","=",ident]],{"get":True})
        gid=value.get("gid")
        require(name+"_gid",type(gid) is int and gid>0)
        return ident,gid
    def read_user():
        value=admin.call("user.query",[["id","=",uid]],{"get":True})
        require("owned_user_readback",isinstance(value,dict) and value.get("id")==uid and
                value.get("username")==username and value.get("local") is True)
        return value
    def update(label,changes):
        value=admin.call("user.update",uid,changes)
        require(label+"_updated",isinstance(value,dict) and value.get("id")==uid)
        return read_user()
    try:
        boot=stock.StockRPC(port,pin)
        try:
            require("fresh_guest",boot.call("user.has_local_administrator_set_up") is False)
            boot.call("user.setup_local_administrator","truenas_admin",admin_secret,{})
        finally:boot.close()
        admin=stock.StockRPC(port,pin)
        require("synthetic_admin_login",stock.login_outcome(login(admin,"truenas_admin",admin_secret,False))=="SUCCESS")
        primary_id,primary_gid=group("fixture_primary_lifecycle")
        eligible_id,eligible_gid=group("fixture_eligible_lifecycle")
        require("distinct_native_groups",primary_gid!=eligible_gid)
        privilege_result=admin.call("privilege.create",{
            "name":"Disposable login-only lifecycle","local_groups":[eligible_gid],
            "ds_groups":[],"roles":[],"web_shell":False})
        privilege=privilege_result.get("id")
        require("empty_role_privilege_created",type(privilege) is int and
                privilege_result.get("roles")==[] and privilege_result.get("web_shell") is False)
        created=admin.call("user.create",{"username":username,"full_name":"Disposable local lifecycle fixture",
                 "password":original,"group":primary_id,"groups":[eligible_id],"smb":False})
        uid=created.get("id")
        require("synthetic_user_created",type(uid) is int)
        current=read_user()
        require("supplementary_only_eligibility",current.get("group",{}).get("id")==primary_id
                and eligible_id in current.get("groups",[]))
        native_uid=positive("supplementary_login",original,primary_gid)
        receipt["no_role_login"]="SUCCESS"
        receipt["auth_logout"]="PASS"
        current=update("remove_eligible_group",{"groups":[]})
        require("eligible_group_removed",eligible_id not in current.get("groups",[]))
        negative("removed_group",original)
        current=update("restore_eligible_group",{"groups":[eligible_id]})
        require("eligible_group_restored",eligible_id in current.get("groups",[]))
        require("restored_same_uid",positive("group_restored",original,primary_gid)==native_uid)
        update("password_changed",{"password":replacement})
        negative("old_password",original)
        require("new_password_same_uid",positive("new_password",replacement,primary_gid)==native_uid)
        current=update("locked",{"locked":True})
        require("locked_readback",current.get("locked") is True)
        negative("locked",replacement)
        current=update("unlocked",{"locked":False})
        require("unlocked_readback",current.get("locked") is False)
        require("unlocked_same_uid",positive("unlocked",replacement,primary_gid)==native_uid)
        admin.call("user.delete",uid,{"delete_group":False})
        require("deleted_owned_user_absent",admin.call("user.query",[["id","=",uid]])==[])
        uid=None
        negative("deleted",replacement)
        receipt["state"]="SOURCE_HYPOTHESIS_EXECUTED"
        receipt["qualification"]="STOCK_LIFECYCLE_OBSERVATION_ONLY"
    except Exception as e:
        receipt["failure_class"]=type(e).__name__
        receipt["first_failure"]=next((label for label,value in checks.items() if value=="FAIL"),"bounded_rpc_or_transport")
    finally:
        cleaned=[]
        if admin:
            for method,ident,opts in (
                [("user.delete",uid,{"delete_group":False}),
                 ("privilege.delete",privilege,None)]+
                [("group.delete",g,{"delete_users":False}) for g in reversed(groups)]):
                if ident is None:continue
                try:
                    if opts is None:admin.call(method,ident)
                    else:admin.call(method,ident,opts)
                    cleaned.append(method)
                except Exception:pass
            admin.close()
        receipt["owned_objects_deleted_during_cleanup"]=cleaned
        if receipt["state"]=="SOURCE_HYPOTHESIS_EXECUTED" and len(cleaned)!=len(groups)+1:
            receipt["state"]="INCOMPLETE_OR_NEGATIVE"
            receipt["first_failure"]="owned_object_cleanup"
        encoded=json.dumps(receipt)
        if any(secret in encoded for secret in (admin_secret,original,replacement)):
            return {"schema":receipt["schema"],"state":"FAIL_SECRET_IN_RECEIPT"}
    return receipt

# Do not invoke any agent-dispatch scheduler, gateway, runner or MCP.
# Reuse only the published and previously qualified disposable QEMU source.
stock.test_stock_host_login=qualify
runpy.run_path(str(upstream/"stock_first_boot.py"),run_name="__main__")
