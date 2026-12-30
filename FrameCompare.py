import os, sys, json, statistics, subprocess
from pathlib import Path
bins = [str(Path(p).resolve()) for p in sys.argv[1:]]
assert len(bins) == 2
if hasattr(os, "sched_getaffinity"):
    os.sched_setaffinity(0, {min(os.sched_getaffinity(0))})
res = [[], []]
for phase in "ABBA" + "BAABABBA" * 3:
    index = int(phase == "B")
    env = dict(os.environ, LOOM_COST_GROUP="90")
    proc = subprocess.run([bins[index], "checked_finite_passes::picture_round_trip_cost", "--test-threads=1", "--nocapture"], env=env, text=True, capture_output=True)
    if proc.returncode:
        print(proc.stdout[-1500:], proc.stderr[-1500:])
        proc.check_returncode()
    data = {}
    for line in proc.stdout.splitlines():
        if "PLAY " not in line: continue
        kind, ns, rest = line.split('PLAY ',1)[1].split(' ', 2)
        values, checksum = rest.rsplit(' ', 1)
        data[kind] = [int(ns), json.loads(values), int(checksum)]
    assert len(data) == 8, proc.stdout[-2000:]
    res[index].append(data)
Path('../panels.json').write_text(json.dumps(res, indent=2))
for kind in res[0][0]:
    a, b = [[r[kind][0] for r in t[2:]] for t in res]
    f, g = [statistics.median(c) for c in (a, b)]
    q, w = [t[0][kind][1] for t in res]
    assert all(r[kind][1:] == t[0][kind][1:] for t in res for r in t)
    assert q[:2] == w[:2] and q[-2:] == w[-2:] and res[0][0][kind][2] == res[1][0][kind][2]
    if kind not in ['Twice', 'Twice2X']:
        assert q == w
    print(kind, f, g, round(100*(g-f)/f,1), min(a), max(a), min(b), max(b),q,w)
