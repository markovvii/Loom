import os,subprocess,re,statistics,json,random
cpu=min(os.sched_getaffinity(0))
os.sched_setaffinity(0,[cpu])
r=random.Random(72)
raw=[]
def run(page, route, side, behavior, count):
    line = subprocess.check_output(['../'+side, page,route,str(count),behavior],text=True)
    stats=dict((k,int(v)) for k,v in re.findall(r'([a-z0-9]+)=(\d+)',line))
    return dict(page=page,route=route,side=side,behavior=behavior,**stats)
for side in ['before','after']:
    run('grid','scene',side,'stable',1200)
for k in range(18):
    cases=[(page,route,mode) for page in ['sticky','plain','grid','double','raised','separate','shared','mixed','toggles'] for route in ['scene','flat'] for mode in ['stable','sweep','idle']]
    r.shuffle(cases)
    for i,(page,route,mode) in enumerate(cases):
        data=[run(page,route,side,mode,2200) for side in (('before','after') if (k+i)%2==0 else ('after','before'))]
        assert data[0]['check']==data[1]['check'] and data[0].get('revisions')==data[1].get('revisions'), (page,route,mode)
        raw+=data
    print('Round',k+1)
    open('../logs/times.json','w').write(json.dumps(raw))
print('page route mode  before: open p50 p95 max  after: open p50 p95 max  % faster p50')
for page,route,mode in sorted(cases):
    both=[]
    for side in ['before','after']:
        runs=[s for s in raw if (s['page'],s['route'],s['behavior'],s['side'])==(page,route,mode,side)]
        both.append([round(statistics.median(d[key] for d in runs)) for key in ['open','p50','p95','max']])
    print(page,route,mode,*both, round((1-both[1][1]/both[0][1])*100,2))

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
bench={}
for i in range(16):
    for side in (('before','after') if i%2==0 else ('after','before')):
        file=report/(side+'-bench-'+str(i)+'.json')
        tool(side,'bench',*[scenario/(p+'.loom') for p in ('sticky','grid','toggles','raised','plain')],'--runs','32','--output',file)
        screens=json.loads(file.read_text())['screens']
        assert len(screens)==5 and all(len(r)==32 for r in screens.values()),list(screens)
        for k,runs in screens.items():
            assert min(z['scrollMs'] for z in runs)>0
            bench.setdefault((k,side),[]).extend(runs[2:])
for page in sorted({k for k,side in bench}):
    print('bench',page,'open first settle update scroll longest: us/frame then peak memory increase in MB')
    for side in ['before','after']:
        samples=bench[page,side]
        fields=['openMs','firstFrameMs','settleMs','updateMs','scrollMs','longestFrameMs']
        vals=[med(1000*s[k]/d for s in samples) for k,d in zip(fields,[1,1,45,30,60,1])]
        print(side,vals,max(r['megabytes'] or 0 for r in samples))
    candidates=dict(before=[],after=[])
    for i in range(48):
        for side in (('before','after') if i%2==0 else ('after','before')):
            result=tool(side,'profile',scenario/(page+'.loom'))
            if i==0: (report/(side+'-profile-'+page+'.json')).write_text(json.dumps(result,indent=2))
            samples=result['phases']
            assert samples[2]['scrollDistance']>0
            candidates[side].append(samples)
    for before,after in zip(candidates['before'],candidates['after']):
        for a,b in zip(before,after):
            for k in ['name','scrollDistance','renderPasses','evaluations','elements','leaves']:
                assert a.get(k)==b.get(k),(page,k,a.get(k),b.get(k))
    print('profile',page,'open update scroll: us/frame')
    for side,results in candidates.items():
        print(side,[med(1000*s[i]['milliseconds']/d for s in results) for i,d in enumerate([1,1,8])])
    (report/('phases-'+page+'.json')).write_text(json.dumps(candidates))
print('Isolated CLI benchmark processes, pinned as above')
isolated=[]
for page in ('grid','sticky','plain'):
    for runs in (1,8):
        for i in range(32):
            for side in (('before','after') if (i%2==0) else ('after','before')):
                mem=report/'peak.txt'
                data=report/'one.json'
                args=['/usr/bin/time','-f','%M %R %F %w %c','-o',str(mem),'../'+side+'-cli/loomc','bench',str(scenario/(page+'.loom')),'--runs',str(runs),'--json','--output',str(data)]
                subprocess.run(args,stdout=subprocess.DEVNULL,check=True)
                maximum,minor,major,voluntary,involuntary=map(int,mem.read_text().split())
                observed=json.loads(data.read_text())['screens'][page]
                assert len(observed)==runs
                isolated.append(dict(side=side, page=page, runs=runs, batch=i, maxRSS_KiB=maximum, minor=minor, major=major, voluntary=voluntary,involuntary=involuntary, observations=observed))
        for side in ['before','after']:
            cases=[s for s in isolated if s['side']==side and s['page']==page and s['runs']==runs]
            peaks=[s['maxRSS_KiB'] for s in cases]
            s=[v for case in cases for v in case['observations']]
            print(page,runs,side,'peak RSS KiB min median max',min(peaks),med(peaks),max(peaks),'median reported MiB', med(v['megabytes'] for v in s),'median us open/scroll',med(1000*v['openMs'] for v in s),med(1000*v['scrollMs']/60 for v in s))
        (report/'isolated.json').write_text(json.dumps(isolated))

