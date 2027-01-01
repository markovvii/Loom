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
import json,statistics
for k in range(24):
    modes=["stable","sweep","shifted","walk"]
    r.shuffle(modes)
    for m in modes:
        sides=["before","after"] if k%2==0 else ["after","before"]
        for side in sides+sides[::-1]:
            raw.append(run("grid","scene",side,m,4400))
        assert len({l['check'] for l in raw[-4:]})==1
    print(k+1,flush=True)
open("../logs/pairs.json","w").write(json.dumps(raw))
for mode in modes:
    for side in sides:
        runs=[x for x in raw if x['behavior']==mode and x['side']==side]
        print(mode,side,len(runs), [(key,statistics.median(x[key] for x in runs)) for key in ["p50","p95","p99","max","open","midpoint","tail","high"] if key in runs[0]])
