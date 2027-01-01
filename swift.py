from pathlib import Path
import collections, json, os, re, subprocess as sp, sys, time
root=Path.cwd().parent
logs=root/"logs"
desktop=os.environ["SUITE"]=="desktop"
windows=os.environ["RUNNER_OS"]=="Windows"
if desktop:
    classes=["LayerStageTests","SlotFadeStageTests","ImageMaskTests","RustHostedGradientSpaceTests","HostImageTests"]
    target="LoomDesktopTests"
    package=root/"case/Loom/Devkit/desktop"
    live=["testAFilmLiesUnderThePageAndIsCutByTheCornersOfItsPlayer","testAMaskedLayerIsDrawnAsOnePictureOfWhatTheMaskLeaves","testALayerThatDrawsInPiecesIsMixedAsOnePicture","testAShapeCutsAPage"]
else:
    classes=["PortableHostedLayerTests","PortableLayerRasterTests","PortableLayerAnimationsTests","PortableViewPictureTests","WindowRedrawTests"]
    classes+=["PortableKeyframeMaskTests","KeyframeMirrorSamplingTests","KeyframeMirrorRegistryTests"]
    target="LoomUIPortableTests"
    package=root/"case/Loom"
    live=["testAPathAndAMaskMoveWithPlayedBounds","testAMaskAndABorderShapeALayer","testAMaskedLayerIsNotDrawnAgainWhenItScrollsOrSomethingElseMoves"]
event=re.compile(r"Test Case '([^']+)' (started|passed|failed|skipped)\b")
plan={}
for suite in classes:
    source=(package/"Tests"/target/(suite+".swift")).read_text(encoding="utf-8")
    ordered=re.findall(r"^\s*func\s+(test\w+)\s*\(\s*\)",source,re.M)
    assert ordered and len(ordered)==len(set(ordered)),suite
    plan[suite]=ordered
assert all(any(method in plan[c] for c in classes) for method in live)
assert sum(map(len,plan.values()))==184
(logs/"planned.json").write_text(json.dumps(plan,indent=2))
records=[]
def test(group,name=None):
    cmd=[os.environ["SHELL_BINARY"],"windows/test.sh"] if desktop and windows else ["swift","test"]
    selector=group+("/"+name if name else "")
    cmd+=["-c","release","--skip-build","--filter",selector]
    if windows and not desktop:cmd+=["-Xlinker","/STACK:8388608"]
    tag=group+("-"+name if name else "")
    path=logs/(tag+".log")
    start=time.monotonic()
    with path.open("wb") as stream:
        try: rc=sp.run(cmd,cwd=package,stdout=stream,stderr=sp.STDOUT,timeout=390 if not name else 70).returncode
        except sp.TimeoutExpired: rc=124
    lines=path.read_text(encoding="utf-8",errors="replace")
    observed=[(item.rsplit(".",1)[-1],kind) for item,kind in event.findall(lines)]
    expected=plan[group] if name is None else [name]
    passed=[method for method,kind in observed if kind=="passed"]
    started=[method for method,kind in observed if kind=="started"]
    good=not rc and sorted(passed)==sorted(started)==sorted(expected) and len(observed)==2*len(expected)
    print(tag,"exit",rc,"passed",len(passed),"of",len(expected),round(time.monotonic()-start,2),"seconds")
    if not good:
        print("Missing or failed",sorted(set(expected)-set(passed))[:7])
        hits=[line[:300] for line in lines.splitlines() if re.search(r'error:| failed | skipped |Fatal error|unexpected signal|Assertion failed|exited with',line,re.I)]
        print(*(hits[:8] or [s[:300] for s in lines.splitlines()[-7:]]),sep="\n")
    records.append(dict(name=tag,exit=rc,clean=good,events=observed))
    (logs/"executed.json").write_text(json.dumps(records,indent=1))
    return set(expected)-set(started)
def run():
    follow=[]
    for group in classes:
        missing=test(group)
        if missing and len(missing)<len(plan[group]):follow.extend((group,name) for name in sorted(missing))
    for group,name in follow:test(group,name)
run()
ok=[f"{item['name'].split('-')[0]}.{method}" for item in records for method,status in item["events"] if status=="passed"]
print("Matching successful live layer assertions",*[k for k in ok if k.rsplit(".",1)[-1] in live or k.startswith("SlotFadeStageTests.")],sep="\n")
print("Total individual passes",len(ok),"of",sum(map(len,plan.values())))
assert set(live)<=set(k.rsplit(".",1)[-1] for k in ok)
assert all(item["clean"] for item in records)
