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
for k in range(10):
    cases=[(page,route,mode) for page in ['sticky','plain','grid','double','raised','separate','shared','mixed','toggles'] for route in ['scene','flat'] for mode in ['stable','sweep','idle']]
    r.shuffle(cases)
    for i,(page,route,mode) in enumerate(cases):
        data=[run(page,route,side,mode,2200) for side in (('before','after') if (k+i)%2==0 else ('after','before'))]
        assert data[0]['check']==data[1]['check'], (page,route,mode)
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

