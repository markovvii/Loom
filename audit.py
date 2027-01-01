from PIL import Image,ImageChops
from pathlib import Path
import collections, json, os, re, sys, hashlib
root=Path(os.environ["BEFORE"]).parent
folder=Path(os.environ["PIXELS"])
names='runtime display-mix linear-mix nested-mix tints scaled tiles masks rings clips turns paths gradients edges paint layers resources'.split()
targets={'scaled','layers','tints'}
scales=['1','1.5','2']
side=sys.argv[1]
assert side in ('before','after')
def read(src):
    with Image.open(src) as f:
        assert f.format=='PNG'
        return f.convert('RGBA')
def sha(data):
    return hashlib.sha256(data).hexdigest()
def compare(a,b):
    assert a.size==b.size
    diff=ImageChops.difference(a,b)
    delta=tuple(map(max,diff.getdata()))
    bad=[i for i,v in enumerate(delta) if v>2]
    box=None
    if bad:
        xs,ys=zip(*((i%a.width,i//a.width) for i in bad))
        box=[min(xs),min(ys),max(xs),max(ys)]
    return dict(changed=sum(v!=0 for v in delta),over2=len(bad),max=max(delta),box=box)
source=Path("rust/render/gpui_tests.rs").read_text()
cases=re.findall(r'^\s*\("([^"]+)",',source[source.index('fn captures('):].split('].into_iter()',1)[0],re.M)
assert cases==names and 'a.abs_diff(b) > 2' in source
result={}
untouched=0
for scale in scales:
    name='swift-'+scale+'.png'
    old=read(root/'original'/name)
    new=read(folder/name)
    w,h=int(96*float(scale)),int(72*float(scale))
    assert new.size==old.size==(w,h*len(names))
    for index,key in enumerate(names):
        rect=(0,h*index,w,h*(index+1))
        a,b=old.crop(rect),new.crop(rect)
        shot=key+'-'+scale+'.png'
        images={s:read(root/s/shot) for s in ('before','retained','after') if (root/s/shot).is_file()}
        assert images and (side=='before' or len(images)>=2),(shot,images.keys())
        actual=next(iter(images.values()))
        assert actual.size==(w,h)
        assert all(im.size==actual.size and im.tobytes()==actual.tobytes() for im in images.values()),shot
        if key in targets:
            assert b.tobytes()==actual.tobytes(),shot
        else:
            assert a.tobytes()==b.tobytes(),shot
            untouched+=w*h*4
        prior,post,patch=compare(a,actual),compare(b,actual),compare(a,b)
        assert post['over2']==(0 if key in targets else prior['over2'])
        result[key+' at '+scale+'x']=dict(before=prior,after=post,patch=patch,readers=list(images),original=sha(a.tobytes()),updated=sha(b.tobytes()),capture=sha(actual.tobytes()))
        if key in targets or prior['over2'] or post['over2']:
            print(shot,'changed',patch['changed'],'over2',prior['over2'],'->',post['over2'],'max',prior['max'],'box',prior['box'],'readers',list(images))
assert len(result)==51 and untouched==2806272,untouched
expect={key:r[side]['over2'] for key,r in result.items() if r[side]['over2']}
log=(root/(side+'.log')).read_text(errors='replace')
seen={k:int(n) for k,n in re.findall(r'([a-z-]+ at [12](?:\.5)?x): (\d+) pixels',log)}
assert expect==seen,(expect,seen)
print("Actual mismatches from unchanged test",seen)
print("Identical RGBA bytes outside requested rows",untouched)
print("Reader counts",collections.Counter(s for r in result.values() for s in r["readers"]))
(root/(side+'.json')).write_text(json.dumps(result,sort_keys=True,indent=2))
if side=="after":
    assert all(row["after"]["over2"]==0 or key.split()[0] in ('display-mix','linear-mix') for key,row in result.items())

