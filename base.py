import os,subprocess,re,statistics,json,random
cpu=min(os.sched_getaffinity(0))
os.sched_setaffinity(0,[cpu])
from pathlib import Path
import math
report=Path('../logs')
scenario=Path('../fixtures')
scenario.mkdir(exist_ok=True)
for page in ('sticky','grid','toggles','raised','plain'):
    name=scenario/(page+'.loom')
    subprocess.run(['../before', page,'scene','8','stable'],env={**os.environ,'LOOM_SOURCE':str(name)},check=True,stdout=subprocess.DEVNULL)
    if page=="grid":
        items=[dict(id=i,header=(i%151==0),title='January',photo='photo',hue=210,video=(i%11==1),duration='0:14') for i in range(1800)]
        mock=dict(state={'items':items},update={'picked':[1,3]})
    elif page=="toggles":
        mock=dict(state={'big':False},update={'big':True})
    else:
        mock={}
    if mock:
        name.with_suffix('.mock.json').write_text(json.dumps(mock))
def tool(side,key,*more):
    p=subprocess.run(['../'+side+'-cli/loomc',key,*map(str,more),'--json'],capture_output=True,text=True)
    if p.returncode:
        print(p.returncode,p.stdout[-800:],p.stderr[-800:])
        raise RuntimeError([side,key,more])
    return json.loads(p.stdout)
def med(seq):
    return round(statistics.median(seq),3)
page='grid'
for i in range(10):
    path=scenario/(page+'.loom')
    result=tool('before','profile',path)
    (report/('grid-profile-'+str(i)+'.json')).write_text(json.dumps(result,indent=2))
    assert result['phases'][2]['scrollDistance']>0
    file=report/('grid-bench-'+str(i)+'.json')
    tool('before','bench',path,'--runs','32','--output',file)
    screens=json.loads(file.read_text())['screens']
    samples=next(iter(screens.values()))[2:]
    assert min(z['scrollMs'] for z in samples)>0
    fields=['openMs','firstFrameMs','settleMs','updateMs','scrollMs','longestFrameMs']
    print([med(1000*s[k]/d for s in samples) for k,d in zip(fields,[1,1,45,30,60,1])])
