from pathlib import Path
from statistics import median
import subprocess
import math
import json
import sys
import hashlib
import os

root = Path(sys.argv[1])
sides = {"base":root/"base"/"LoomDesktop","head":root/"both"/"LoomDesktop"}
def invoke(side,*args):
    subprocess.run([str(sides[side]),*map(str,args)], check=True, timeout=180, cwd=root,env={**os.environ,"LD_LIBRARY_PATH":str(sides[side].parent)})
def png(path):
    return subprocess.check_output(["convert", str(path), "-depth", "8", "rgba:-"])
def capture():
    for name,color,w,h in [("emoji","#0084ff",40,40),("badge","#fe9233",31,18)]:
        subprocess.run(["convert","-size",f"{w}x{h}","xc:"+color, str(root/(name+".png"))],check=True)
    (root/"art.json").write_text(json.dumps({"happy":"emoji.png","badge":"badge.png"}))
    (root/"row.loom").write_text('''VStack {
    Text(spans: [["text": "Hi "], ["text": "*", "emoji": "happy"], ["text": " after"]]).font(size: 16)
    Text { Span("*").emoji("happy"); Span("#").image("badge") }.font(size: 16)
    Text { Span("*").emoji("happy"); Span("*").emoji("happy") }.font(size: 24)
}''')
    for theme in ["Day","Night"]:
        imgs = []
        for side in sides:
            image = root/(theme+"-"+side+".png")
            invoke(side,root/"row.loom","--size","320x180","--theme",theme,"--media",root/"art.json","--shot",image)
            imgs.append(png(image))
        print("Frame comparison",theme, len(imgs[0])//4, "pixels", [hashlib.sha256(v).hexdigest()[:16] for v in imgs],flush=True)
        assert imgs[0] and imgs[0] == imgs[1]
def measure(scene,order):
    sides["head"]=root/{"sticker-grid-fling":"stickers","chat-emoji-wall":"emoji","chat-fling-live":"both","media-grid-fling":"stickers"}[scene]/"LoomDesktop"
    table = {k:[] for k in sides}
    for side in sides:
        path = root/(side+"-warm.json")
        invoke(side, "--bench",scene,"--frames",240,"--json",path)
    for side in order:
        report = root/(side+".json")
        report.unlink(missing_ok=True)
        invoke(side, "--bench",scene,"--frames",240,"--json",report)
        data = json.loads(report.read_text())
        assert data["frames"]==len(data["frameMs"])==240
        settled=data.get("settled") or {}
        row=[data["processMs"]/data["frames"], sorted(data["frameMs"])[math.ceil(.95*data["frames"])-1],data["peakMegabytes"],settled.get("peakMegabytes",0),settled.get("grownMegabytes",0)]
        table[side].append(row)
        print("Report",scene,side,[round(v,5) for v in row],flush=True)
    for i,name in enumerate(["CPU_ms_frame","p95_ms","peak_MB","settled_MB","growth_MB"]):
        a,b=[median(r[i] for r in table[k]) for k in sides]
        print("Median",scene,name,round(a,5),round(b,5),round((b/a-1)*100,2) if a else "-",flush=True)
failed=[]
order=["base","head","head","base","head","base","base","head"]
for name,probe in [("shots",capture),("stickers",lambda:measure("sticker-grid-fling",order*2)),("emoji",lambda:measure("chat-emoji-wall",order*2)),("live",lambda:measure("chat-fling-live",order[::-1])),("photos",lambda:measure("media-grid-fling",order))]:
    try: probe()
    except Exception as e:
        print("Failure in",name,repr(e),flush=True)
        failed.append(name)
assert not failed, failed

