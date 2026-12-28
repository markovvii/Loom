from pathlib import Path
import statistics,subprocess,sys,platform,json
print(platform.platform(), platform.processor())
names=["before"+sys.argv[1],"after"+sys.argv[1]]
for mode,n in [('steady',16384),('travel',16384),('idle',8192),('open',80),('trigger',48)]:
    rows=[]
    for i in range(13):
        row={}
        for name in (names if i%2==0 else names[::-1]):
            s=subprocess.check_output([str(Path(name).resolve()),"1000",mode,str(n)]).decode().split()
            assert s[:3]==['1000',mode,str(n)]
            row[name]=list(map(int,s[3:]))
        rows.append(row)
    Path('report',mode+'.json').write_text(json.dumps(rows, indent=1))
    print(mode, 'p50, p95, p99, max, wall/step (trigger wall includes setup)',
          [[statistics.median(r[name][i] for r in rows) for i in range(5)] for name in names])
