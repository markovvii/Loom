import os,subprocess,sys,statistics,random,json,platform,resource
from pathlib import Path
cpu=min(os.sched_getaffinity(0))
os.sched_setaffinity(0,{cpu})
print("Measurements on logical processor",cpu)
print(platform.platform(),platform.processor())
labels=['before','inline','wait']
def run(name,mode,n,count):
    base=resource.getrusage(resource.RUSAGE_CHILDREN)
    line=subprocess.check_output([str(Path(name).resolve()),str(count),mode,str(n)]).decode()
    end=resource.getrusage(resource.RUSAGE_CHILDREN)
    data=line.strip().split()
    assert data[:3]==[str(count),mode,str(n)]
    return list(map(int,data[3:])) + [round(1e6*(getattr(end,"ru_"+k)-getattr(base,"ru_"+k))) if k.endswith("time") else getattr(end,"ru_"+k)-getattr(base,"ru_"+k) for k in ['utime','stime','minflt','nivcsw','nvcsw']]
random.seed(1707)
med=statistics.median
os.environ.pop('GLIBC_TUNABLES',None)
def sample(count, mode, n, rounds=12):
    rows=[]
    for i in range(rounds//2):
        order=labels.copy()
        random.shuffle(order)
        for group in [order,order[::-1]]:
            rows.append({label:run(label,mode,n,count) for label in group})
    tag="normal" if not os.environ.get('GLIBC_TUNABLES') else "diagnostic"
    key=f'{tag}-{mode}-{count}'
    Path('report',key+'.json').write_text(json.dumps(rows,indent=1))
    print(key,'median, p95, max, user, sys, faults, ivcsw',[[med(r[l][i] for r in rows) for i in [0,1,3,5,6,7,8]] for l in labels])
    for l in labels[1:]:
        ratios=[(r[l][0]/r["before"][0]-1)*100 for r in rows]
        print(key,l,"paired % min median max and faster pairs",*[round(x,3) for x in (min(ratios),med(ratios),max(ratios))],sum(v<0 for v in ratios))
for mode,n in [('show',224),('state',128),('open',224),('steady',12288),('inner',12288),('rebuild',224),('release',224)]:
    sample(1000,mode,n,16)
for count in [200,960,1040,2000]:
    for mode,n in [('state',96),('open',96)]:
        sample(count,mode,n,8)
os.environ['GLIBC_TUNABLES']='glibc.malloc.tcache_count=0'
for mode,n in [('state',128),('open',128)]:
    sample(1000,mode,n,8)
