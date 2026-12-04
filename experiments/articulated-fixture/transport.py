#!/usr/bin/env python3
"""Original disposable simulated message receiver; not a hardware controller."""
import itertools, json, sqlite3, tempfile, sys
from pathlib import Path
from contextlib import closing

class Receiver:
    def __init__(self,path):
        self.path=path
        with closing(self.connect()) as c:
            c.execute('CREATE TABLE IF NOT EXISTS applied (generation INTEGER PRIMARY KEY, command TEXT NOT NULL)')
    def connect(self):
        c=sqlite3.connect(self.path,isolation_level=None);c.execute('PRAGMA synchronous=FULL');return c
    def accept(self,g,cmd):
        if type(g) is not int or g<1 or cmd not in ('EXTEND','HALT','RETRACT'):return 'INVALID'
        with closing(self.connect()) as c:
            c.execute('BEGIN IMMEDIATE')
            prev=c.execute('SELECT command FROM applied WHERE generation=?',(g,)).fetchone()
            high=c.execute('SELECT max(generation) FROM applied').fetchone()[0] or 0
            if prev is not None:r='DUPLICATE' if prev[0]==cmd else 'CONFLICT'
            elif g<high:r='STALE'
            else:c.execute('INSERT INTO applied VALUES (?,?)',(g,cmd));r='APPLIED'
            c.commit();return r
    def state(self):
        with closing(self.connect()) as c:return c.execute('SELECT generation,command FROM applied ORDER BY generation DESC LIMIT 1').fetchone()

def run():
    commands=((1,'EXTEND'),(2,'HALT'),(3,'RETRACT'),(1,'EXTEND'))
    rows=[]
    # Fixed independent expected oracle: greatest generation actually delivered, not delivery order.
    for order,restart,drop in itertools.product(sorted(set(itertools.permutations(commands))),(False,True),(False,True)):
        sent=order[:-1] if drop else order;naive=sent[-1];expected=max(sent,key=lambda x:x[0]);statuses=[];model=[]
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/'state.db';r=Receiver(p)
            for i,(g,c) in enumerate(sent):
                if restart and i==1:r=Receiver(p)
                statuses.append(r.accept(g,c));model.append(r.state())
                assert r.state()==max(sent[:i+1],key=lambda x:x[0])
            assert r.state()==expected
            assert r.accept(expected[0],'HALT' if expected[1]!='HALT' else 'EXTEND')=='CONFLICT'
            assert r.state()==expected
            assert r.accept(expected[0],expected[1])=='DUPLICATE'
            assert r.accept(0,'EXTEND')=='INVALID'
            assert r.state()==expected
        rows.append(dict(order=sent,restart=restart,drop_last=drop,naive_violation=naive!=expected,fenced_violation=model[-1]!=expected,statuses=statuses,observed=model))
    assert any(r['naive_violation'] for r in rows) and not any(r['fenced_violation'] for r in rows)
    # Inject a transaction failure before insert: prior persisted state must survive.
    with tempfile.TemporaryDirectory() as d:
        p=Path(d)/'state.db';r=Receiver(p);assert r.accept(1,'EXTEND')=='APPLIED'
        with closing(r.connect()) as c:c.execute("CREATE TRIGGER reject_insert BEFORE INSERT ON applied BEGIN SELECT RAISE(ABORT,'fixture fault'); END")
        try:r.accept(2,'HALT')
        except sqlite3.IntegrityError:pass
        else:raise AssertionError('missing failure')
        assert Receiver(p).state()==(1,'EXTEND')
    return {'grade':'GENERIC_SIMULATED_RECEIVER_NOT_HARDWARE','cases':len(rows),'naive_violations':sum(r['naive_violation'] for r in rows),'fenced_violations':sum(r['fenced_violation'] for r in rows),'rollback_control':'PASS','rows':rows,'limits':['Single local database; simulated acceptance only, no physical motion, authenticated sensor or external delivery guarantee.']}
if __name__=='__main__':
    result=run();Path(sys.argv[1]).write_text(json.dumps(result,sort_keys=True,indent=2)+'\n');print({k:v for k,v in result.items() if k!='rows'})
