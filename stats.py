from pathlib import Path
import math,statistics,json,sys
from collections import defaultdict
path=Path('logs')
by=defaultdict(list)
for f in sorted(path.glob('*/*.json')):
    r=json.loads(f.read_text())
    by[r['display'],r['size'],r['side']].append(r)
def median(values):return statistics.median(list(values))
def p95(values):
    seq=sorted(values)
    return seq[math.ceil(0.95*len(seq))-1]
def row(display,size,side):
    data=by[display,size,side]
    assert len(data)==4 and sorted(r['batch'] for r in data)==list(range(4))
    out={}
    for phase in ['ingest','offer','copy','probes','payload','paste']:
        ns=[v/1000 for r in data for v in r['ns'][phase]]
        out[phase]=[round(median(ns),3),round(p95(ns),3)]
        out[phase+'_process_medians']=[round(median(r['ns'][phase])/1000,3) for r in data]
    for stage in ['start','copied','pasted','done']:
        for kind in ['Rss','Private_Dirty','VmHWM','Anonymous']:
            vals=[r['mem'][stage][kind] for r in data]
            change=[val-r['mem']['start'][kind] for val,r in zip(vals,data)]
            out[stage+'_'+kind]=median(vals)
            out[stage+'_'+kind+'_gain']=median(change)
            out[stage+'_'+kind+'_changes']=change
    lengths={r['nbytes'] for r in data}
    assert len(lengths)==1
    out['bytes']=lengths.pop()
    out['n']=len(ns)
    return out
lines=['# Linux Release, own clipboard', '', 'All durations show median / nearest-rank p95 in microseconds. Memory in KiB. Four fresh processes per build and case.']
out={}
for d in ['x11','wayland']:
    if (d,'16MiB','after') not in by:continue
    for s in ['5MB','16MiB','prepared','text','empty']:
        if any(len(by.get((d,s,v),[]))!=4 for v in ['before','after']):continue
        name=d+' '+s
        a,b=[row(d,s,v) for v in ['before','after']]
        assert a['bytes']==b['bytes']
        out[name]=dict(before=a,after=b)
        lines+=['','## '+name+' ('+str(a['bytes'])+' bytes)','',f"| Measure ({a['n']} per build) | Before | After | Median change |",'|---|---:|---:|---:|']
        for k in ['ingest','offer','copy','probes','payload','paste']:
            if s=='text' and k in ('probes','payload'):continue
            first,last=a[k][0],b[k][0]
            ratio=f"{(last/first-1)*100:+.1f}%" if first>0 else ''
            lines.append(f"| {k} | {first:.3f} / {a[k][1]:.3f} | {last:.3f} / {b[k][1]:.3f} | {ratio} |")
        for k in ['start_Rss','copied_Rss','copied_Rss_gain','copied_Private_Dirty_gain','copied_VmHWM','copied_VmHWM_gain','pasted_VmHWM','pasted_VmHWM_gain','done_VmHWM']:
            lines.append(f"| {k} | {a[k]:g} | {b[k]:g} | {b[k]-a[k]:+g} |")
        lines+=['',f"Per-process paste medians {a['paste_process_medians']} → {b['paste_process_medians']}",'',f"RSS gains {a['copied_Rss_changes']} → {b['copied_Rss_changes']}",'']
report='\n'.join(lines)
print(report)
(path/'summary.md').write_text(report)
(path/'summary.json').write_text(json.dumps(out,indent=2))
assert len(out)==10,sorted(out)
