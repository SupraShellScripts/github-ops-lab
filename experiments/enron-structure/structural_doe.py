"""Public-safe aggregate-only sensitivity tests of published anonymous Enron group vectors.

Source: Benson et al., PNAS 2018, doi:10.1073/pnas.1800683115.
Distribution: Antelmi et al., Hypergraph Motif Representation Learning, KDD 2025,
CC BY 4.0 repository at 40dfe456055faca6d097fc8614c701163b6c254c.
Only numeric sizes/incidences; no names, addresses, text, timestamps or raw groups emitted.
"""
import os
for name in ('OMP_NUM_THREADS','OPENBLAS_NUM_THREADS','MKL_NUM_THREADS'):
    os.environ[name]='1'
import argparse, hashlib, json, random, sys, time, warnings
from collections import Counter, defaultdict
from pathlib import Path
import numpy as np
from scipy.optimize import linear_sum_assignment
import scipy, sklearn
from sklearn.decomposition import NMF
from sklearn.exceptions import ConvergenceWarning
PINS={'nverts.txt':'9f579d7c1c4a3f5db33e663525f2c271d794799a8900b3cd79f7f00d29b046f7','simplices.txt':'d6b1fa146d5c9a764e611139afa1b976454c8ea0eb76e793e5a859ea215f4151'}
def load(root):
    vals=[]
    for name,pin in PINS.items():
        data=(root/name).read_bytes()
        if hashlib.sha256(data).hexdigest()!=pin: raise ValueError('input digest mismatch')
        vals.append(list(map(int,data.splitlines())))
    sizes,ids=vals; nodes=sorted(set(ids)); idx={v:i for i,v in enumerate(nodes)}
    groups=[]; off=0
    for n in sizes:
        groups.append(set(idx[x] for x in ids[off:off+n])); off+=n
    assert len(groups)==10885 and len(nodes)==143 and off==26914==len(ids)
    assert list(map(len,groups))==sizes
    return groups,len(nodes)
def degree(gs): return Counter(v for g in gs for v in g)
def null(groups,seed,sweeps):
    rng=random.Random(seed); out=[set(g) for g in groups]
    slots=[(j,v) for j,g in enumerate(out) for v in sorted(g)]
    accepted=0
    for _ in range(sweeps*len(slots)):
        a,b=rng.randrange(len(slots)),rng.randrange(len(slots))
        j,u=slots[a]; k,v=slots[b]
        if j==k or u==v or v in out[j] or u in out[k]: continue
        out[j].remove(u); out[j].add(v); out[k].remove(v); out[k].add(u)
        slots[a]=(j,v); slots[b]=(k,u); accepted+=1
    assert list(map(len,out))==list(map(len,groups)) and degree(out)==degree(groups)
    retained=sum(len(a&b) for a,b in zip(out,groups))/len(slots)
    return out,accepted,retained
def strata(groups):
    by=defaultdict(set)
    for g in groups: by[len(g)].add(tuple(sorted(g)))
    return {n:sorted(v) for n,v in sorted(by.items())}
def match(gs,target,seed):
    # Draw without replacement within exact observed unique-roster size strata.
    # Marginal degrees are preserved in full null, NOT after unique-roster matching.
    by=strata(gs); rng=random.Random(seed); result=[]
    for n,count in sorted(target.items()):
        if len(by.get(n,[]))<count: raise ValueError(f'insufficient unique size {n}')
        result.extend(rng.sample(by[n],count))
    assert Counter(map(len,result))==target and len(set(result))==len(result)
    return result
def split(rosters,frac,seed):
    by=strata(rosters); rng=random.Random(seed); a=[]; b=[]
    for n,items in by.items():
        rng.shuffle(items); cut=max(1,int(len(items)*frac))
        a.extend(items[:cut]); b.extend(items[cut:])
    assert not set(a)&set(b) and len(a)+len(b)==len(rosters)
    return a,b
def matrix(rosters,D):
    a=np.zeros((len(rosters),D))
    for i,g in enumerate(rosters): a[i,list(g)]=1
    return a
def fit(rosters,D,k,seed):
    x=matrix(rosters,D); co=x.T@x; freq=co.diagonal().copy(); np.fill_diagonal(co,0)
    ppmi=np.maximum(np.log((co+1)*len(x)/(np.outer(freq,freq)+1)),0)
    ppmi[co<3]=0; np.fill_diagonal(ppmi,0)
    model=NMF(n_components=k,init='nndsvda',random_state=seed,max_iter=500,tol=1e-4)
    with warnings.catch_warnings(record=True) as caught:
        warnings.simplefilter('always',ConvergenceWarning)
        w=model.fit_transform(ppmi)
    assert np.isfinite(w).all()
    return w/(np.linalg.norm(w,axis=0)+1e-12),freq,int(model.n_iter_),any(isinstance(x.message,ConvergenceWarning) for x in caught)
def predict(rosters,D):
    a,b=split(rosters,.8,20261222); w,f,it,warning=fit(a,D,12,2026)
    wr=w/(np.linalg.norm(w,axis=1,keepdims=True)+1e-12); sim=wr@wr.T
    ranks=[]; base=[]; rr=np.random.default_rng(888)
    for g in b:
        if len(g)<2: continue
        target=int(rr.choice(g)); context=[x for x in g if x!=target]; cand=np.setdiff1d(np.arange(D),context)
        score=sim[context].mean(axis=0)
        def rank(s): return 1+np.sum(s[cand]>s[target])+0.5*(np.sum(s[cand]==s[target])-1)
        ranks.append(rank(score)); base.append(rank(f))
    x=np.array(ranks); y=np.array(base)
    assert len(x)>0
    return dict(train=len(a),test=len(b),eligible=len(x),mrr=float(np.mean(1/x)),degree_mrr=float(np.mean(1/y)),mrr_gain=float(np.mean(1/x-1/y)),top10=float(np.mean(x<=10)),degree_top10=float(np.mean(y<=10)),iterations=it,convergence_warning=warning)
def stability(rosters,D,k):
    a,b=split(rosters,.5,20261223)
    w,_,i,aw=fit(a,D,k,2026); v,_,j,bw=fit(b,D,k,2027)
    common=(w.max(axis=1)>0)&(v.max(axis=1)>0)
    wa=w[common]; va=v[common]; wa/=np.linalg.norm(wa,axis=0)+1e-12; va/=np.linalg.norm(va,axis=0)+1e-12
    similarity=wa.T@va
    x,y=linear_sum_assignment(-similarity)
    wm=(w>=.5*w.max(axis=1,keepdims=True)) & (w.max(axis=1,keepdims=True)>0)
    vm=(v>=.5*v.max(axis=1,keepdims=True)) & (v.max(axis=1,keepdims=True)>0)
    jac=[]
    for aidx,bidx in zip(x,y):
        left=wm[:,aidx]&common; right=vm[:,bidx]&common
        union=np.count_nonzero(left|right)
        jac.append(np.count_nonzero(left&right)/union if union else 0.)
    return dict(common_active=int(common.sum()),mean_cos=float(similarity[x,y].mean()),mean_jaccard=float(np.mean(jac)),left_iters=i,right_iters=j,convergence_warning=aw or bw)
def summarize(obs,rows,keys):
    out={}
    for k in keys:
        v=np.array([r[k] for r in rows]); a=obs[k]
        out[k]=dict(observed=a,null_avg=float(v.mean()),null_min=float(v.min()),null_max=float(v.max()),rank_p=(1+int(np.sum(v>=a)))/(1+len(v)))
    return out
def run(args):
    groups,D=load(args.input); target=Counter({s:len(g) for s,g in strata(groups).items()})
    real=match(groups,target,1234); start=time.monotonic()
    if args.arm=='C2':
        actual=predict(real,D); rows=[]
        for i in range(args.reps):
            seed=41000+i
            gs,accepted,retained=null(groups,seed,10); values=predict(match(gs,target,1234),D)
            assert all(values[x]==actual[x] for x in ('train','test','eligible'))
            rows.append(dict(seed=seed,accepted=accepted,retained=retained,**values))
        mixing=[]
        for sweep in (5,20):
            for i in range(min(5,args.reps)):
                seed=41000+i
                gs,accepted,retained=null(groups,seed,sweep)
                mixing.append(dict(sweep=sweep,seed=seed,accepted=accepted,retained=retained,**predict(match(gs,target,1234),D)))
        results=dict(actual=actual,nulls=rows,mixing=mixing,summary=summarize(actual,rows,['mrr_gain','mrr','top10']))
    else:
        ks=(8,12,16); actual={str(k):stability(real,D,k) for k in ks}; rows=[]
        for i in range(args.reps):
            seed=42000+i
            gs,accepted,retained=null(groups,seed,10); roster=match(gs,target,1234)
            rows.append(dict(seed=seed,accepted=accepted,retained=retained,results={str(k):stability(roster,D,k) for k in ks}))
        results=dict(actual=actual,nulls=rows,summary={str(k):summarize(actual[str(k)],[r['results'][str(k)] for r in rows],['mean_cos','mean_jaccard']) for k in ks})
    return dict(arm=args.arm,reps=args.reps,scope='anonymous aggregate; matched cardinality, not post-matching degree; no semantic/role identity; rank p exploratory',source_pins=PINS,events=len(groups),nodes=D,matched_rosters=len(real),size_counts=dict(target),seconds=time.monotonic()-start,python=sys.version,versions=dict(numpy=np.__version__,scipy=scipy.__version__,sklearn=sklearn.__version__),**results)
if __name__=='__main__':
    p=argparse.ArgumentParser(); p.add_argument('--input',type=Path,required=True); p.add_argument('--arm',choices=['C2','C3'],required=True); p.add_argument('--reps',type=int,required=True); a=p.parse_args()
    if not 1<=a.reps<=99: p.error('reps 1–99')
    print(json.dumps(run(a),sort_keys=True,separators=(',',':')))
