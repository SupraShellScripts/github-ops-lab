"""Public synthetic Git pack corpus; Python is a development oracle only."""
import hashlib,json,os,pathlib,subprocess,tempfile

def run(cwd,*args,data=None):
    p=subprocess.run(['git',*args],cwd=cwd,input=data,stdout=subprocess.PIPE,stderr=subprocess.PIPE,check=True,env={**os.environ,'GIT_CONFIG_NOSYSTEM':'1','GIT_CONFIG_GLOBAL':os.devnull,'GIT_TERMINAL_PROMPT':'0','LC_ALL':'C','TZ':'UTC','GIT_AUTHOR_NAME':'Fixture','GIT_AUTHOR_EMAIL':'fixture@example.invalid','GIT_COMMITTER_NAME':'Fixture','GIT_COMMITTER_EMAIL':'fixture@example.invalid','GIT_AUTHOR_DATE':'2001-01-01T00:00:00Z','GIT_COMMITTER_DATE':'2001-01-01T00:00:00Z'})
    return p.stdout

def seed(label,n):
    return hashlib.shake_256(label.encode('ascii')).digest(n)

def sha(b): return hashlib.sha256(b).hexdigest()

def experiment(root,size,kind,output):
    source=root/'source';source.mkdir();run(source,'init','--object-format=sha1','-b','main','-q')
    for version in range(4):
        for i in range(4):
            tag=f'{size}-{kind}-{i}'
            if kind=='repeated':
                b=bytearray((seed(tag,256)*(size//256+1))[:size])
            else: b=bytearray(seed(tag,size))
            for k in range(1,version+1):
                offset=(size//8)*k+i*97
                b[offset:offset+size//100]=seed(tag+f'-edit-{k}',size//100)
            (source/f'blob-{i}.bin').write_bytes(b)
        run(source,'add','--','blob-0.bin','blob-1.bin','blob-2.bin','blob-3.bin');run(source,'-c','commit.gpgsign=false','commit','-qm',f'Version {version}')
    head=run(source,'rev-parse','HEAD').decode().strip()
    expected=sorted(line.split()[0] for line in run(source,'rev-list','--objects','HEAD').decode().splitlines())
    rows=[]
    for mode,window in [('full',0),('delta',20)]:
        args=('pack-objects','--stdout','--revs','--threads=1','--compression=6',f'--window={window}','--depth=20')
        pack=run(source,*args,data=(head+'\n').encode()); replay=run(source,*args,data=(head+'\n').encode())
        assert pack==replay
        dest=root/mode;dest.mkdir();run(dest,'init','--bare','--object-format=sha1','-q');run(dest,'index-pack','--strict','--stdin',data=pack);run(dest,'update-ref','refs/heads/main',head);run(dest,'symbolic-ref','HEAD','refs/heads/main');run(dest,'fsck','--strict','--full','--no-reflogs')
        actual=sorted(line.split()[0] for line in run(dest,'cat-file','--batch-all-objects','--batch-check=%(objectname)').decode().splitlines());assert actual==expected
        idx=next((dest/'objects'/'pack').glob('*.idx'))
        lines=run(dest,'verify-pack','-v',str(idx)).decode().splitlines();objects=[line.split() for line in lines if line.split() and len(line.split()[0])==40];deltas=sum(len(o)==7 for o in objects);assert len(objects)==len(expected);assert (deltas==0 if mode=='full' else deltas>0)
        name=f'{size}-{kind}-{mode}.pack'
        if output is not None:
            (output/name).write_bytes(pack)
            (output/(name+'.objects.txt')).write_bytes(('\n'.join(actual)+'\n').encode('ascii'))
            assert sha((output/name).read_bytes())==sha(pack)
        rows.append(dict(size_bytes=size,shape=kind,mode=mode,pack_bytes=len(pack),sha256=sha(pack),objects=len(actual),delta_objects=deltas,object_set_sha256=sha(('\n'.join(actual)+'\n').encode()),head=head,repeat_byte_identical=True,fsck_pass=True,file=name))
    assert rows[0]['object_set_sha256']==rows[1]['object_set_sha256']
    return rows

def main():
    rows=[]
    output=None
    if os.environ.get('PACK_FIXTURE_OUTPUT'):
        output=pathlib.Path(os.environ['PACK_FIXTURE_OUTPUT']).resolve()
        output.mkdir(parents=True,exist_ok=False)
    with tempfile.TemporaryDirectory(prefix='fixed-pack-') as tmp:
        for size in (131072,1048576):
            for kind in ('repeated','high_entropy'):
                root=pathlib.Path(tmp)/f'{size}-{kind}';root.mkdir();rows.extend(experiment(root,size,kind,output))
    receipt=json.dumps({'git':subprocess.check_output(['git','--version'],text=True).strip(),'cells':rows},indent=2)
    if output is not None:
        (output/'receipt.json').write_bytes((receipt+'\n').encode('utf-8'))
    print(receipt)
if __name__=='__main__':main()
