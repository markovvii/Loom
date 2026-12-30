import json
import statistics
import subprocess
import sys
import os
from pathlib import Path
method = os.environ.get('MODE', 'live')
assert method in ('live', 'copy')
bins = [str(Path(v).resolve()) for v in sys.argv[1:]]
assert len(bins) == 2 and all(Path(exe).is_file() for exe in bins)
if hasattr(os, "sched_getaffinity"):
    os.sched_setaffinity(0, {min(os.sched_getaffinity(0))})
res = [[], []]
for phase in "ABBA" + "BAABABBA" * 4:
    k = int(phase == "B")
    out = subprocess.check_output([bins[k], "46" if method=="live" else "96", method], text=True).splitlines()
    data = {}
    for line in out:
        kind, ns, values = line.split(' ', 2)
        data[kind] = (int(ns), json.loads(values))
    assert len(data) == 9
    res[k].append(data)
Path('../'+method+'.json').write_text(json.dumps(res, indent=2))
for kind in res[0][0]:
    a, b = [[r[kind][0] for r in t[2:]] for t in res]
    f, g = [statistics.median(c) for c in (a, b)]
    q, w = [t[0][kind][1] for t in res]
    assert all(r[kind][1] == t[0][kind][1] for t in res for r in t)
    assert q[:2] == w[:2] and q[-2:] == w[-2:]
    if kind not in ['Twice', 'Twice2X']:
        assert q == w
    print(kind, f, g, round(100*(g-f)/f,1), min(a), max(a), min(b), max(b),q,w)
