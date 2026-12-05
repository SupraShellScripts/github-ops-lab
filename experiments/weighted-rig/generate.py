#!/usr/bin/env python3
"""Public-original two-link weighted skin, with independent analytic vertex oracle."""
import json,math,struct,hashlib,sys
from pathlib import Path
out=Path(sys.argv[1]);out.mkdir(parents=True,exist_ok=True)
data=bytearray();views=[];access=[]
def add(vals,typ,component,fmt,arity,target=None,bounds=False):
    while len(data)%4:data.append(0)
    off=len(data);flat=[x for v in vals for x in v] if arity>1 else vals
    data.extend(struct.pack('<'+fmt*len(flat),*flat))
    v={'buffer':0,'byteOffset':off,'byteLength':len(data)-off}
    if target:v['target']=target
    views.append(v);a={'bufferView':len(views)-1,'componentType':component,'count':len(vals),'type':typ}
    if bounds:a.update(min=[min(v[i] for v in vals) for i in range(arity)] if arity>1 else [min(vals)],max=[max(v[i] for v in vals) for i in range(arity)] if arity>1 else [max(vals)])
    access.append(a);return len(access)-1
p=[(x,y,z) for y in (0.,1.,2.) for x,z in ((-.13,-.10),(.13,-.10),(.13,.10),(-.13,.10))]
idx=[0,1,2,0,2,3,8,10,9,8,11,10]
for k in (0,4):
    for i in range(4):
        a=k+i;b=k+(i+1)%4;idx.extend([a,b,b+4,a,b+4,a+4])
j=[(0,1,0,0)]*12
w=[(1.,0.,0.,0.)]*4+[(.5,.5,0.,0.)]*4+[(0.,1.,0.,0.)]*4
pos=add(p,'VEC3',5126,'f',3,34962,True);ind=add(idx,'SCALAR',5123,'H',1,34963)
joints=add(j,'VEC4',5123,'H',4,34962);weights=add(w,'VEC4',5126,'f',4,34962)
def inverse_bind(y):
    return [1,0,0,0,0,1,0,0,0,0,1,0,0,-y,0,1]
ibm=add([inverse_bind(0),inverse_bind(1)],'MAT4',5126,'f',16)
t=add([0.,1.,2.],'SCALAR',5126,'f',1,bounds=True)
def q(a):return (0.,0.,math.sin(a/2),math.cos(a/2))
a=add([q(0),q(math.pi/6),q(0)],'VEC4',5126,'f',4)
b=add([q(0),q(-math.pi/3),q(0)],'VEC4',5126,'f',4)
doc={'asset':{'version':'2.0','generator':'original generic two-link weighted fixture'},'scene':0,'scenes':[{'nodes':[0]}],
 'nodes':[{'name':'FixtureRoot','children':[1,3]},{'name':'RootJoint','children':[2]},{'name':'TipJoint','translation':[0,1,0]},{'name':'WeightedSurface','mesh':0,'skin':0}],
 'skins':[{'name':'TwoLinkSkin','joints':[1,2],'skeleton':1,'inverseBindMatrices':ibm}],
 'meshes':[{'name':'WeightedMesh','primitives':[{'attributes':{'POSITION':pos,'JOINTS_0':joints,'WEIGHTS_0':weights},'indices':ind,'material':0}]}],
 'materials':[{'name':'Blue','pbrMetallicRoughness':{'baseColorFactor':[.2,.55,.85,1],'roughnessFactor':.8,'metallicFactor':0}}],
 'animations':[{'name':'BendCycle','samplers':[{'input':t,'output':a,'interpolation':'LINEAR'},{'input':t,'output':b,'interpolation':'LINEAR'}],'channels':[{'sampler':0,'target':{'node':1,'path':'rotation'}},{'sampler':1,'target':{'node':2,'path':'rotation'}}]}],
 'buffers':[{'byteLength':len(data)}],'bufferViews':views,'accessors':access}
def glb(d,path):
    js=json.dumps(d,sort_keys=True,separators=(',',':')).encode();js+=b' '*(-len(js)%4)
    raw=struct.pack('<4sII',b'glTF',2,12+8+len(js)+8+len(data))+struct.pack('<I4s',len(js),b'JSON')+js+struct.pack('<I4s',len(data),b'BIN\0')+data
    path.write_bytes(raw);return hashlib.sha256(raw).hexdigest()
digest=glb(doc,out/'fixture.glb')
def rz(p,t):
    x,y,z=p;return (x*math.cos(t)-y*math.sin(t),x*math.sin(t)+y*math.cos(t),z)
rows=[]
for u in (0,.25,.5,.75,1):
    f=1-abs(2*u-1);r=f*math.pi/6;s=-f*math.pi/6
    anchor=rz((0,1,0),r);v=[]
    for pt,wt in zip(p,w):
        v0=rz(pt,r);v1=tuple(x+y for x,y in zip(anchor,rz((pt[0],pt[1]-1,pt[2]),s)))
        v.append([wt[0]*x+wt[1]*y for x,y in zip(v0,v1)])
    rows.append(dict(u=u,vertices=v,tip_anchor=anchor))
(out/'oracle.json').write_text(json.dumps(dict(fixture_sha256=digest,bind_vertices=p,weights=w,poses=rows),sort_keys=True,indent=2)+'\n')
print(digest)
