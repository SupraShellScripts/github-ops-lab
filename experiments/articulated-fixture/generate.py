#!/usr/bin/env python3
"""Original generic articulated fixture. No external inputs. glTF 2.0 binary."""
import json, math, struct, hashlib, sys
from pathlib import Path

def create(path):
    data=bytearray();views=[];access=[]
    def add(vals,typ,component,fmt,arity,target=None,bounds=False):
        while len(data)%4:data.append(0)
        off=len(data); flat=[x for v in vals for x in v] if arity>1 else vals
        data.extend(struct.pack('<'+fmt*len(flat),*flat)); view={'buffer':0,'byteOffset':off,'byteLength':len(data)-off}
        if target:view['target']=target
        views.append(view);a={'bufferView':len(views)-1,'componentType':component,'count':len(vals),'type':typ}
        if bounds:a.update(min=[min(v[i] for v in vals) for i in range(arity)] if arity>1 else [min(vals)],max=[max(v[i] for v in vals) for i in range(arity)] if arity>1 else [max(vals)])
        access.append(a);return len(access)-1
    p=[(-.5,-.5,-.5),(.5,-.5,-.5),(.5,.5,-.5),(-.5,.5,-.5),(-.5,-.5,.5),(.5,-.5,.5),(.5,.5,.5),(-.5,.5,.5)]
    idx=[0,2,1,0,3,2,4,5,6,4,6,7,0,1,5,0,5,4,2,3,7,2,7,6,0,4,7,0,7,3,1,2,6,1,6,5]
    pos=add(p,'VEC3',5126,'f',3,34962,True);ind=add(idx,'SCALAR',5123,'H',1,34963)
    t=add([0.,1.,2.],'SCALAR',5126,'f',1,bounds=True)
    rot=add([(0.,0.,0.,1.),(0.,0.,math.sqrt(.5),math.sqrt(.5)),(0.,0.,0.,1.)],'VEC4',5126,'f',4)
    slide=add([(0.,0.,1.5),(1.25,0.,1.5),(0.,0.,1.5)],'VEC3',5126,'f',3)
    while len(data)%4:data.append(0)
    doc={'asset':{'version':'2.0','generator':'original generic fixture'},'scene':0,'scenes':[{'nodes':[0]}],
    'nodes':[{'name':'FixtureRoot','children':[1,3,4]},{'name':'HingePivot','children':[2]},{'name':'WingPanel','mesh':0,'translation':[1.,0.,0.],'scale':[2.,.25,.5]},{'name':'SlidePanel','mesh':1,'translation':[0.,0.,1.5],'scale':[.5,.5,.5]},{'name':'BaseBlock','mesh':2,'translation':[-.5,0.,0.],'scale':[1.,1.,1.]}],
    'materials':[{'name':n,'pbrMetallicRoughness':{'baseColorFactor':c,'metallicFactor':0,'roughnessFactor':.8}} for n,c in [('PanelBlue',[.12,.42,.8,1]),('PanelAmber',[.95,.5,.12,1]),('BaseGray',[.4,.45,.5,1])]],
    'meshes':[{'primitives':[{'attributes':{'POSITION':pos},'indices':ind,'material':i}]} for i in range(3)],'buffers':[{'byteLength':len(data)}],'bufferViews':views,'accessors':access,
    'animations':[{'name':'Cycle','samplers':[{'input':t,'output':rot,'interpolation':'LINEAR'},{'input':t,'output':slide,'interpolation':'LINEAR'}],'channels':[{'sampler':0,'target':{'node':1,'path':'rotation'}},{'sampler':1,'target':{'node':3,'path':'translation'}}]}]}
    j=json.dumps(doc,separators=(',',':'),sort_keys=True).encode();j+=b' '*(-len(j)%4)
    raw=struct.pack('<4sII',b'glTF',2,12+8+len(j)+8+len(data))+struct.pack('<I4s',len(j),b'JSON')+j+struct.pack('<I4s',len(data),b'BIN\0')+data
    path.write_bytes(raw);return hashlib.sha256(raw).hexdigest()
if __name__=='__main__':
    p=Path(sys.argv[1]);a=create(p);assert create(p)==a;print('FIXTURE_SHA256='+a)
