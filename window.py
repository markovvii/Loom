from pathlib import Path
import ctypes, hashlib, io, json, os, re, subprocess as sp, sys, time
from PIL import Image,ImageChops,ImageGrab
root=Path.cwd().parent
logs=root/"logs"
win=sys.platform=="win32"
app=root/"case/Loom/Devkit/desktop"
doc=Path.cwd()/"Devkit/desktop/fixtures/keyframes.mask-rect.loom"
title="Loom Shape Witness"
exe="LoomShapeSmoke"+(".exe" if win else "")
build=Path(sp.check_output(["swift","build","--show-bin-path","-c","release"],cwd=app,text=True).strip())
program=build/exe
assert program.is_file(),str(program)
out=dict(os=os.environ["RUNNER_OS"],tree=os.environ["AFTER"],document=hashlib.sha256(doc.read_bytes()).hexdigest(),
         program=hashlib.sha256(program.read_bytes()).hexdigest(),frames=[])
if win:
    from ctypes import wintypes as w
    user=ctypes.windll.user32
    user.SetProcessDPIAware()
    user.FindWindowW.restype=w.HWND
    user.FindWindowW.argtypes=(w.LPCWSTR,w.LPCWSTR)
    user.GetWindowThreadProcessId.argtypes=(w.HWND,ctypes.POINTER(w.DWORD))
    user.GetClientRect.argtypes=(w.HWND,ctypes.POINTER(w.RECT))
    user.ClientToScreen.argtypes=(w.HWND,ctypes.POINTER(w.POINT))
    user.IsWindowVisible.argtypes=(w.HWND,)
def capture():
    assert proc.poll() is None,"Window terminated early"
    if win:
        handle=user.FindWindowW(None,title)
        if not handle or not user.IsWindowVisible(handle):return
        pid=w.DWORD()
        assert user.GetWindowThreadProcessId(handle,ctypes.byref(pid)) and pid.value==proc.pid
        rect=w.RECT()
        origin=w.POINT()
        if not user.GetClientRect(handle,ctypes.byref(rect)) or not user.ClientToScreen(handle,ctypes.byref(origin)):return
        if not (340<=rect.right<=1600 and 220<=rect.bottom<=1200):return
        img=ImageGrab.grab(bbox=(origin.x,origin.y,origin.x+rect.right,origin.y+rect.bottom))
    else:
        handle=sp.run(["xdotool","search","--onlyvisible","--name","^"+title+"$"],capture_output=True,text=True).stdout.strip()
        if not handle:return
        assert handle.isdigit()
        snap=sp.run(["import","-window",handle,"-depth","8","png:-"],capture_output=True,timeout=4)
        if snap.returncode:return
        img=Image.open(io.BytesIO(snap.stdout))
    assert img.width<=1800 and img.height<=1300
    return img.convert("RGB")
def bounds(image,red=True):
    r,g,b=image.split()
    if red:
        mark=ImageChops.subtract(r,ImageChops.lighter(g,b)).point([255*int(v>140) for v in range(256)])
    else:
        mark=ImageChops.lighter(r,ImageChops.lighter(g,b)).point([255*int(v<114) for v in range(256)])
    box=mark.getbbox()
    if not box:return [0,0,0,0,0]
    x,y,x2,y2=box
    return [x,y,x2-x,y2-y,mark.histogram()[255]]
def frame(name,img,region=None):
    if img is None:return
    img.save(logs/(name+".png"))
    rec=dict(name=name,at=round(time.monotonic()-started,3),size=img.size,sha256=hashlib.sha256(img.tobytes()).hexdigest(),red=bounds(img))
    if region:rec["dark"]=bounds(img.crop(region),False)
    out["frames"].append(rec)
    print(rec)
    (logs/"visible.json").write_text(json.dumps(out,indent=2))
    return rec
def wait_frame(condition,seconds):
    deadline=time.monotonic()+seconds
    last=None
    while time.monotonic()<deadline:
        img=capture()
        if img:
            last=img
            if condition(bounds(img)):return img
        time.sleep(0.13)
    frame("timeout",last)
    raise RuntimeError("No matching picture in the visible window")
def command(cmd):
    proc.stdin.write((cmd+"\n").encode())
    proc.stdin.flush()
def run():
    initial=wait_frame(lambda b:b[-1]>100,50)
    frame("01-oval",initial)
    time.sleep(0.55)
    command("clear")
    whole=wait_frame(lambda b:b[2]>57 and abs(b[2]-b[3])<=4 and b[-1]>3200,10)
    time.sleep(0.3)
    whole=capture() or whole
    x,y,w,h,area=bounds(whole)
    sx,sy=w/80,h/80
    assert 0.7<sx<4 and abs(sx-sy)<0.06
    region=(round(x-172*sx),y,round(x-88*sx),round(y+84*sy))
    assert 0<=region[0]<region[2]<=whole.width and 0<=region[1]<region[3]<=whole.height
    square=frame("02-cleared",whole,region)
    command("play")
    start=time.monotonic()
    trail=[]
    for i,delay in enumerate([0.05,0.2,0.45,0.8,1.1,1.5,2,2.6,3.3,4,4.55],3):
        time.sleep(max(0,start+delay-time.monotonic()))
        shot=capture()
        if shot:trail.append(frame(f"{i:02}-track",shot,region))
    command("clear")
    restored=wait_frame(lambda b:abs(b[-1]-area)<max(30,area*0.02),8)
    time.sleep(0.35)
    final=frame("14-cleared",capture() or restored,region)
    def oval(box,shift):
        left,top,width,height,n=box
        return abs((left-x)/sx-20-shift)<=3 and abs((top-y)/sy-30)<=3 and abs(width/sx-40)<=3 and abs(height/sy-20)<=3 and 520<n/sx/sy<720
    assert oval(bounds(initial),0),"Wrong initial shape"
    assert sum(oval(r["red"],60) for r in trail)>=4,"Moving the live mask lost its outline"
    assert abs(area/sx/sy-6400)<80 and square["red"]==final["red"]
    assert abs(square["dark"][-1]/sx/sy-4096)<180 and square["dark"]==final["dark"],"The unmasked fixture did not return"
    dark=[r["dark"] for r in trail if 100<r["dark"][-1]/sx/sy<2300]
    assert len(dark)>=3 and max(b[0] for b in dark)-min(b[0] for b in dark)>8*sx,"No movement in the keyframe mask"
    assert len({tuple(b) for b in dark})>=3,"No changing extent"
    out.update(checked=True,scale=[sx,sy],region=region)
    (logs/"visible.json").write_text(json.dumps(out,indent=2))
    print("Both shape masks and the original keyframe track changed in the client window.")
started=time.monotonic()
with (logs/"visible.log").open("wb") as stream:
    proc=sp.Popen([program,doc],cwd=app,stdin=sp.PIPE,stdout=stream,stderr=sp.STDOUT)
    try: run()
    finally:
        if proc.poll() is None:
            try:command("stop");proc.wait(3)
            except (BrokenPipeError,sp.TimeoutExpired):
                proc.kill()
                proc.wait(5)
        print((logs/"visible.log").read_text(errors="replace")[-1700:])
