from pathlib import Path
import collections,hashlib,json,math,os,re,statistics as st,subprocess as sp
root=Path.cwd().parent
logs=root/"evidence"
methods={
    "testAMaskAndABorderShapeALayer":"PortableHostedLayerTests",
    "testShapesFillByTheirRuleAndStrokeTheirTrimmedPath":"PortableHostedLayerTests",
    "testAPlayedStrokeIsNotCutUnderAMask":"PortableLayerAnimationsTests",
    "testALayerIsDrawnThroughTheMovingMask":"PortableKeyframeMaskTests"
}
sha=lambda b:hashlib.sha256(b).hexdigest()
labels=["maskBorder","trimPath","animatedStroke","movingMask"]
def folder(phase):return root/("run-"+phase)/"Loom"
def methods_at(phase):
    result={}
    for method,suite in methods.items():
        src=(folder(phase)/"Tests/LoomUIPortableTests"/(suite+".swift")).read_bytes()
        body=re.search(rb'    func '+method.encode()+rb'\(\).*?\n    }',src,re.S)[0]
        result[method]=sha(body)
    return result
def binary(phase):
    files=list((folder(phase)/".build").glob("*/release/*.xctest"))
    assert len(files)==1,files
    exe=files[0].resolve()
    libs=sp.check_output(["ldd",exe],text=True)
    assert "not found" not in libs and "loom_bridge" not in libs
    return exe
def median_ns(row):return round(st.median(row),2)
def compare():
    phases=["before","after"]
    inputs=methods_at("before")
    assert methods_at("after")==inputs
    if folder("joint").exists():assert methods_at("joint")==inputs
    print("Identical test bodies",inputs)
    apps={p:binary(p) for p in phases}
    expected="LoomUIPortableTests.ShapeHotPathTests/testMeasureMasks"
    cpu=min(os.sched_getaffinity(0))
    os.sched_setaffinity(0,[cpu])
    results={p:{k:[] for k in labels} for p in phases}
    data={"cpu":cpu,"method_sha256":inputs,"sequence":[],"raw_ns":results}
    for i in range(10):
        for phase in (phases if i%2==0 else phases[::-1]):
            data["sequence"].append(phase)
            proc=sp.run([apps[phase],expected],cwd=folder(phase),stdout=sp.PIPE,stderr=sp.STDOUT,text=True,timeout=140)
            output=proc.stdout
            (logs/f"hot-{i}-{phase}.log").write_text(output)
            if proc.returncode:print(output[-2400:])
            assert proc.returncode==0 and "testMeasureMasks' passed" in output and "0 failures" in output,output[-600:]
            matches=re.findall(r"^SHAPE_NS (\w+) ([0-9,]+)$",output,re.M)
            assert [label for label,row in matches]==labels
            for label,row in matches:
                sample=[int(x) for x in row.split(",")]
                assert len(sample)==64 and min(sample)>0
                results[phase][label].append(sample)
            (logs/"timing.json").write_text(json.dumps(data))
    print("Each binary called 10 times with eight warmups and 64 timed calls per test per process. Statistics across process medians, in microseconds.")
    for label in labels:
        a,b=[[median_ns(row)/1000 for row in results[p][label]] for p in phases]
        for side,samples in zip(phases,[a,b]):
            q1,q2,q3=st.quantiles(samples,n=4,method="inclusive")
            print(label,side,"median",round(q2,3),"IQR",round(q1,3),round(q3,3))
        print(label,"median pair delta (%)",round(st.median(100*(y/x-1) for x,y in zip(a,b)),2))
compare()
