import os,subprocess,sys,statistics,random,json,platform
from pathlib import Path
if hasattr(os,'sched_getaffinity'):
    cpu=min(os.sched_getaffinity(0))
    os.sched_setaffinity(0,{cpu})
    print("Measurements on logical processor",cpu)
print(platform.platform(),platform.processor())
labels=['before','after']
def sample(name,mode,n):
    line=subprocess.check_output([str(Path("both"+sys.argv[1]).resolve()),'1000',mode,str(n)], env=dict(os.environ,LOOM_FLOW=name)).decode()
    data=line.strip().split()
    assert data[:3]==['1000',mode,str(n)]
    return list(map(int,data[3:]))
random.seed(1719)
for mode,n in [('show',512),('state',192),('open',256),('steady',12288),('inner',12288),('land',192),('deliver',192),('trigger',192)]:
    rows=[]
    for i in range(20):
        s=random.randrange(2)
        for j in [s,1-s]:
            rows.append({label:sample(label,mode,n) for label in labels[::1 if j else -1]})
    Path('report',mode+'.json').write_text(json.dumps(rows,indent=1))
    print(mode, 'median, p95, p99, max, mean before / after',[[statistics.median(r[l][i] for r in rows) for i in range(5)] for l in labels])
    ratio=sorted((r["after"][0]/r["before"][0]-1)*100 for r in rows)
    print(mode,'paired median %, 13th to 28th sorted pair, faster pairs',round(statistics.median(ratio),3),[round(x,3) for x in [ratio[12],ratio[27]]],sum(v<0 for v in ratio))
