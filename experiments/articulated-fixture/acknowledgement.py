#!/usr/bin/env python3
"""Public-original simulated acknowledgement gate, no real actuator or safety claim."""
import itertools,json,sqlite3,tempfile,sys
from pathlib import Path
from contextlib import closing

class Gate:
    def __init__(self,path):
        self.path=path
        with closing(self.db()) as c:
            c.execute("CREATE TABLE IF NOT EXISTS state (id INTEGER PRIMARY KEY CHECK(id=1), body TEXT NOT NULL)")
            c.execute("INSERT OR IGNORE INTO state VALUES(1,?)",(json.dumps(dict(epoch=1,goal=0,command="HALT",last_seq=-1,sample=None)),))
    def db(self):
        c=sqlite3.connect(self.path,isolation_level=None)
        c.execute("PRAGMA synchronous=FULL")
        return c
    def read(self,c):
        return json.loads(c.execute("SELECT body FROM state WHERE id=1").fetchone()[0])
    def save(self,c,s):
        c.execute("UPDATE state SET body=? WHERE id=1",(json.dumps(s,sort_keys=True),))
    def issue(self,generation,command,epoch=1):
        with closing(self.db()) as c:
            c.execute("BEGIN IMMEDIATE");s=self.read(c)
            if type(generation) is not int or generation<=s["goal"] or epoch!=s["epoch"] or command not in ("EXTEND","HALT","RETRACT"):
                c.rollback();return False
            s.update(goal=generation,command=command,sample=None)
            self.save(c,s);c.commit();return True
    def observe(self,x,now):
        with closing(self.db()) as c:
            c.execute("BEGIN IMMEDIATE");s=self.read(c)
            if any(type(x.get(k)) is not int for k in ("epoch","generation","seq","tick")) or type(x.get("moving")) is not bool or x.get("position") not in ("OPEN","CLOSED","MID") or type(x.get("applied")) is not bool:
                c.rollback();return "INVALID"
            # Non-advancing sequence cannot update the accepted observation or freshness.
            if x["epoch"]!=s["epoch"] or x["generation"]!=s["goal"] or x["seq"]<=s["last_seq"] or not 0<=now-x["tick"]<=2 or not x["applied"]:
                c.rollback();return "REJECTED"
            s.update(last_seq=x["seq"],sample=x)
            self.save(c,s);c.commit();return "ACCEPTED"
    def permit(self,now):
        with closing(self.db()) as c:s=self.read(c)
        x=s["sample"]
        return bool(s["command"]=="EXTEND" and x and x["generation"]==s["goal"] and x["epoch"]==s["epoch"] and 0<=now-x["tick"]<=2 and x["applied"] and x["position"]=="OPEN" and not x["moving"])
    def rotate(self,epoch):
        with closing(self.db()) as c:
            c.execute("BEGIN IMMEDIATE");s=self.read(c)
            assert type(epoch) is int and epoch>s["epoch"]
            s.update(epoch=epoch,sample=None,last_seq=-1,command="HALT")
            self.save(c,s);c.commit()

def sample(**kw):
    d=dict(epoch=1,generation=2,seq=11,tick=5,position="OPEN",moving=False,applied=True);d.update(kw);return d
def run():
    rows=[]
    # Full factorial: stale generation, stale sequence, stale/future time,
    # motion feedback, acknowledgement bit, and receiver restart.
    for gen,seq,tick,moving,applied,restart in itertools.product((1,2),(10,11),(2,5,8),(False,True),(False,True),(False,True)):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/"gate.db";g=Gate(p)
            assert g.issue(1,"EXTEND");assert g.observe(sample(generation=1,seq=10,tick=4),4)=="ACCEPTED"
            assert g.permit(4);assert g.issue(2,"EXTEND");assert not g.permit(5)
            if restart:g=Gate(p)
            x=sample(generation=gen,seq=seq,tick=tick,moving=moving,applied=applied)
            status=g.observe(x,5)
            expected=(gen==2 and seq==11 and tick==5 and not moving and applied)
            actual=g.permit(5)
            assert actual==expected,(x,status,actual,expected)
            assert not g.permit(8)
            rows.append(dict(generation=gen,seq=seq,tick=tick,moving=moving,applied=applied,restart=restart,status=status,permitted=actual,expected=expected))
    with tempfile.TemporaryDirectory() as d:
        p=Path(d)/"gate.db";g=Gate(p);assert g.issue(2,"EXTEND")
        assert g.observe(sample(),5)=="ACCEPTED" and g.permit(5)
        assert g.observe(sample(position="CLOSED"),5)=="REJECTED" and g.permit(5)
        assert g.observe(sample(seq=12,tick=6,position="MID",moving=True),6)=="ACCEPTED" and not g.permit(6)
        assert g.observe(sample(),6)=="REJECTED" and not g.permit(6)
        g.rotate(2);g=Gate(p);assert not g.permit(6)
        assert g.issue(3,"EXTEND",2)
        assert g.observe(sample(generation=3,seq=13,tick=6),6)=="REJECTED"
        assert g.observe(sample(epoch=2,generation=3,seq=0,tick=6),6)=="ACCEPTED" and g.permit(6)
        with closing(g.db()) as c:c.execute("CREATE TRIGGER stop_update BEFORE UPDATE ON state BEGIN SELECT RAISE(ABORT,'fixture fault'); END")
        try:g.issue(4,"HALT",2)
        except sqlite3.IntegrityError:pass
        else:raise AssertionError("fault not injected")
        assert Gate(p).permit(6) # old committed intent remains; failed issue is not a STOP acknowledgement
    return dict(grade="GENERIC_ACKNOWLEDGEMENT_POLICY_ONLY",cases=len(rows),permitted=sum(r["permitted"] for r in rows),mismatches=sum(r["permitted"]!=r["expected"] for r in rows),controls=["same-sequence conflict","same-generation old sample","epoch change and restart","transaction failure"],rows=rows,limits=["Logical single database and synthetic clock; no authenticated delivery, physical stopping, sensor truth or distributed consensus.","Freshness bound is not continuous physical occupancy or state proof. Failed issue cannot be treated as delivered."])
if __name__=="__main__":
    d=run();Path(sys.argv[1]).write_text(json.dumps(d,sort_keys=True,indent=2)+"\n");print({k:v for k,v in d.items() if k!="rows"})
