from pathlib import Path
import os,json,sys,subprocess,re,hashlib
source=r"""state trail = "events"
state picks = 0
on windowInput(kind, dx, dy, phase, precise, over, momentum) {
    if kind == "press" { trail = trail + " P" }
}
VStack(spacing: 0) {
    Text(trail).frame(width: 480, height: 40).id("events")
    Text("picks \(picks)").frame(width: 480, height: 40).id("taps")
    Rect().fill("#234368").frame(width: 480, height: 120).id("hit").onTap { picks = picks + 1 }
}.frame(width: 480, height: 200)
""".encode()
root=Path(os.environ["RUNNER_TEMP"])/"records"/"press"
root.mkdir(exist_ok=True)
phase,=sys.argv[1:]
assert phase in ("before","after")
app=Path("dist/LoomDesktop/LoomDesktop.exe").resolve(strict=True)
doc=root/"Press.loom"
if phase=="before":doc.write_bytes(source)
assert doc.read_bytes()==source
checks={}
env=dict(os.environ,TG_RUST_ONLY="0",TG_LOOM_SWIFT_OFF="0",TG_RUST_UI="1",TG_RUST_WHEEL="1",TG_RUST_UI_PAGES="1")
for case,steps in (("idle",[]),("one",["--tap","hit"]),("two",["--tap","hit","--wait","0.6","--tap","hit"])):
    folder=root/(phase+"-"+case)
    folder.mkdir()
    tree=folder/"tree.json"
    with (folder/"cli.log").open("wb") as stream:
        rc=subprocess.run([app,doc,"--size","480x200","--scale","1","--verbose","--wait","0.5",*steps,"--wait","0.4","--shot",folder/"window.png","--tree",tree],env=env,stdout=stream,stderr=subprocess.STDOUT,timeout=80).returncode
    nodes=json.loads(tree.read_bytes()) if tree.exists() else []
    values={n["id"]:n.get("text") for n in nodes if n.get("id") in ("events","taps")}
    count=steps.count("hit")
    checks[case]=dict(rc=rc,values=values,match=rc==0 and values.get("events")=="events"+" P"*count and values.get("taps")=="picks "+str(count))
print(phase,"press",checks,flush=True)
(root/(phase+".json")).write_text(json.dumps(checks,indent=2))
