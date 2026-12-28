import json, os, re, statistics, subprocess, sys, shutil
from pathlib import Path
art = Path(os.environ["RUNNER_TEMP"]) / "work-measure"
art.mkdir(exist_ok=True)
stage = sys.argv[1]
suffix = ".exe" if os.name == "nt" else ""
saved = art/(stage + suffix)
file = Path("render/tests/spoilers.rs")
test = file.with_name("idle_measurement.rs")
tool = Path(__file__).parent
try:
    code = file.read_text().split("#[test]",1)[0] + (tool/"cost.rs").read_text() + (tool/"work.rs").read_text()
    with test.open("x", encoding="utf-8") as f: f.write(code)
    run = subprocess.run(["cargo","test","--release","--offline","--locked","-p","loom-render","--test",test.stem,"--no-run","--message-format=json-render-diagnostics"],text=True,stdout=subprocess.PIPE,check=True)
    exe, = [a["executable"] for a in map(json.loads,run.stdout.splitlines()) if a.get("executable") and a['target']['name']==test.stem]
    shutil.copy(exe,saved)
finally:
    test.unlink(missing_ok=True)
if stage=="before": sys.exit()
data={}
for index in range(25):
    for k in (["before","after"] if index%2==0 else ["after","before"]):
        out=subprocess.check_output([str(art/(k+suffix)),"--nocapture","--test-threads=1"],text=True)
        rows=re.findall(r"(work|cost) (\w+) (\d+) (\d+)",out)
        assert len(rows)==12,out[-680:]
        for mode, name, ns, frames in rows:
            data.setdefault((mode,name),{}).setdefault(k,[]).append((int(ns),int(frames)))
for key,pair in sorted(data.items()):
    a,b=pair["before"],pair["after"]
    n,m=zip(*a)
    u,v=zip(*b)
    assert len(set(m))==len(set(v))==1
    print("Release",*key,statistics.median(n),statistics.median(u),"paired delta",statistics.median(y-x for x,y in zip(n,u)),"ns. timers/frames",m[0],v[0])
    if key[0]=='work':
        if key[1] in ('below','markup'): assert m[0]==60000 and v[0]==2000
        elif key[1]=='switch': assert m[0]==60000 and v[0]==31000
        else: assert m[0]==v[0]
