from pathlib import Path
import subprocess as sp, os, sys, json, shutil, statistics as stats, re
base = Path.cwd()
art = Path(os.environ["RUNNER_TEMP"]) / "results"
checks = base.parent / "checks"
where = base / "Devkit/gpui"
src = where / "src/desktop/window/step_tests.rs"
before = src.read_bytes()
outdir = art.parent / "compare"
outdir.mkdir(exist_ok=True)
def apply(name, reverse=False):
    sp.run(["git","apply","--reverse" if reverse else "--whitespace=error",str(checks/name)],check=True)
def build(label, patch):
    apply(patch)
    sp.run(["git","diff","--check"], check=True)
    a=where/"src/desktop/access.rs"
    extra, probes=(checks/"monitor.rs").read_bytes().split(b"// --- step_tests.rs ---")
    original=[a.read_bytes(),src.read_bytes()]
    a.write_bytes(original[0]+b"\n"+extra)
    src.write_bytes(original[1]+b"\n"+probes)
    print("Release", label, flush=True)
    p = sp.run(["cargo","test","--release","--locked","--lib","--features","capture,runtime-render","--message-format=json-render-diagnostics","--no-run"],cwd=where,stdout=sp.PIPE)
    p.check_returncode()
    exe = [Path(row["executable"]) for row in map(json.loads,p.stdout.splitlines()) if row.get("executable")]
    assert len(exe)==1,exe
    dest=outdir/(label+exe[0].suffix)
    shutil.copy2(exe[0],dest)
    a.write_bytes(original[0])
    src.write_bytes(original[1])
    apply(patch,True)
    assert src.read_bytes()==before
    sp.run(["git","diff","--exit-code"], check=True)
    return dest
def test(exe,topic,dest,limit=260):
    with dest.open("wb") as file:
        try:
            rc=sp.run([exe,topic,"--nocapture","--test-threads=1"],stderr=sp.STDOUT,stdout=file,cwd=where,timeout=limit).returncode
        except sp.TimeoutExpired:
            rc=110
    s=dest.read_text(errors="replace")
    print(dest.name,rc,s[-1100:].strip(),flush=True)
    return rc,s
if sys.argv[1]=="build":
    for label,pat in [("before","timer-guards.patch"),("after","guarded.patch")]:
        exe=build(label,pat)
        rc,s=test(exe,"an_arc_turns_between_descriptions",art/(label+"-arc.log"))
        if label=="before" and rc==0:print("NO STOCK REGRESSION",flush=True)
elif sys.argv[1]=="measure":
    scores={}
    for i in range(7):
        for label in (["before","after"] if i%2==0 else ["after","before"]):
            exe=outdir/(label+(".exe" if os.name=="nt" else ""))
            rc,s=test(exe,"measure_arc_with_an_accessible_window",art/(label+"-"+str(i)+".log"))
            if rc:sys.exit(rc)
            for k, body in re.findall(r"MEASURE (\w+) (.*)",s):
                v=dict(x.split("=",1) for x in body.strip().split())
                scores.setdefault(k,{}).setdefault(label,[]).append(v)
    (art/"timings.json").write_text(json.dumps(scores,indent=2))
    assert len(scores)==4
    for case,data in scores.items():
        for label,r in data.items():
            assert len(r)==7
            print(case,label,r[0],"median",stats.median(int(row["ns"]) for row in r),flush=True)
        for key in ["picture","painted","descriptions","changed"]:
            assert len({v[key] for r in data.values() for v in r})==1,(case,key)
elif sys.argv[1]=="suites":
    failures={}
    for label in ["before","after"]:
        exe=outdir/(label+(".exe" if os.name=="nt" else ""))
        for tag in ["desktop::window::step_tests::","desktop::access::","wake_and_link_timers_are_cancelled_on_replace_and_forget","an_arc_keeps_the_spoken_buttons","an_arc_does_not_postpone","a_moving_screen_is_described_ten_times_a_second","every_step_is_staged_while_a_screen_reader_listens"]:
            rc,s=test(exe,tag,art/(label+"-"+tag.replace(":","")+".log"),650)
            assert "test result:" in s and "running 0 tests" not in s
            failures[(label,tag)]=set(re.findall(r"^    (desktop::[^\s]+)\s*$",s,re.M))
            print(label,tag,sorted(failures[(label,tag)]))
    for label,tag in failures:
        if label=="after":assert not failures[(label,tag)]-failures[("before",tag)]
    check="an_arc_turns_between_descriptions"
    assert "test result: FAILED" in (art/"before-arc.log").read_text(errors="replace")
    assert "1 passed; 0 failed" in (art/"after-arc.log").read_text(errors="replace")

    for label in ["before","after"]:
        assert not failures[(label,"an_arc_keeps_the_spoken_buttons")]
        assert not failures[(label,"wake_and_link_timers_are_cancelled_on_replace_and_forget")]
    assert not failures[("after","an_arc_does_not_postpone")]
