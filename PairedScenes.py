import json, statistics, sys, os, subprocess
from pathlib import Path
out=Path(os.environ["RUNNER_TEMP"])/"proof"
scenarios=("still-spinner","voice-playback","chatlist-animated-rows")
case=["before","after"]
seq=(case+case[::-1])*2+case
failed=[]
def run(name, no, side):
    tag=f"{name}-{no}-{side}"
    folder=out.parent/f"desktop-{side}"
    stamp=out/f"{tag}.json"
    fallback=out/f"{tag}.tsv"
    fallback.touch()
    env=dict(os.environ, LD_LIBRARY_PATH=str(folder)+":"+os.environ.get("LD_LIBRARY_PATH",""),
         TG_RUST_ONLY="0",TG_RUST_UI_PAGES="1",TG_LOOM_SWIFT_OFF="0",TG_RUST_UI="1",
         LOOM_BENCH="1",TG_RUST_UI_FALLBACK=str(fallback),SWIFT_DETERMINISTIC_HASHING="1")
    log=out/f"{tag}.log"
    cmd=[folder/"LoomDesktop","--bench",name,"--frames","240","--json",stamp]
    try:
        with log.open("wb") as stream:
            result=subprocess.run(cmd,stdin=subprocess.DEVNULL,stdout=stream,
                 stderr=subprocess.STDOUT,env=env,timeout=160)
        if result.returncode:
            raise RuntimeError(result.returncode)
        data=json.loads(stamp.read_text())
        assert data["frames"]==240 and data["scenario"]==name
        print(tag,{k:data.get(k) for k in ("painted","processMs","wallMs","megaInstructions","peakMegabytes")}, "fallback",fallback.read_text()[:100],flush=True)
        return data
    except Exception as e:
        print(tag,"failed",repr(e),log.read_text(errors="replace")[-860:],flush=True)
        failed.append(tag)
        return None
def summarize(rows):
    costs=("painted","processMs","wallMs","megaInstructions","peakMegabytes")
    result={}
    for s,grp in rows.items():
        valid=[x for key in ("before","after") for x in grp[key]]
        if valid and len(valid)==10:
            vals={k:{side:statistics.median(d[k] for d in grp[side]) for side in case} for k in costs if all(isinstance(d.get(k),(float,int)) for d in valid)}
            result[s]=vals
            print(s,vals,flush=True)
    (out/"bench.json").write_text(json.dumps({"median":result,"failures":failed},indent=2))
    if failed or len(result)!=len(scenarios):sys.exit(1)
collected={key:{side:[] for side in case} for key in scenarios}
for no,side in enumerate(seq):
    for name in scenarios[no%3:]+scenarios[:no%3]:
        if no>=2 and not all(collected[name].values()):continue
        row=run(name,no,side)
        if row:collected[name][side].append(row)
summarize(collected)
