from pathlib import Path
import argparse, sys, os, struct, zlib, io, json, traceback, contextlib, hashlib

def png(width, height, rgba):
    def chunk(tag, data):
        return struct.pack('>I',len(data)) + tag + data + struct.pack('>I',zlib.crc32(tag+data))
    assert len(rgba)==4*width*height
    rows=b''.join(b'\0'+rgba[y*4*width:(y+1)*4*width] for y in range(height))
    return (b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',width,height,8,6,0,0,0))+
            chunk(b'IDAT',zlib.compress(rows,6))+chunk(b'IEND',b''))

class Capture:
    def __init__(self,source):
        self.source=source
        self.recorded=io.BytesIO()

    def read(self,n=-1):
        block=self.source.read(n)
        if self.recorded.tell() < 36*1024**2:
            self.recorded.write(block)
        return block

def frames(stream,results,scale,signature,side,folder,steps):
    import math
    cropped=[]
    data=stream.recorded
    data.seek(0)
    for step in range(min(steps,4)):
        if len(data.getbuffer())-data.tell()<20:break
        _, header=pixels.frame_header(data,side,step)
        w,h=pixels.dimensions(header,signature,step,scale,side)
        rgba=data.read(w*h*4)
        if len(rgba)<w*h*4:break
        x,y,cw,ch=frame_rect
        a,b=max(0,math.floor(x*scale)),max(0,math.floor(y*scale))
        c,d=min(w,math.ceil((x+cw)*scale)),min(h,math.ceil((y+ch)*scale))
        assert a<c and b<d
        clip=b''.join(rgba[(r*w+a)*4:(r*w+c)*4] for r in range(b,d))
        cropped.append(clip)
        (folder/f'{scale}x-{step}-{side}-preview.png').write_bytes(png(c-a,d-b,clip))
        digest=hashlib.sha256(rgba).hexdigest()
        results[side+str(step)] = dict(width=w,height=h,sha256=digest)
        (folder/f'{scale}x-{step}-{side}.png').write_bytes(png(w,h,rgba))

    return cropped

@contextlib.contextmanager
def save_examples(folder):
    standard=pixels.compare
    def capture(left,right,steps,scale,sizes,signature=b'LPX1',**options):
        a,b=Capture(left),Capture(right)
        result=standard(a,b,steps,scale,sizes,signature,**options)
        examples={}
        if signature==b'LPX1':
            aa=frames(a,examples,scale,signature,'swift',folder,steps)
            bb=frames(b,examples,scale,signature,'rust',folder,steps)
            assert len(aa)==len(bb) and len(aa)==min(steps,4)
            result['previewPixels']=[sum(p!=q for p,q in zip(memoryview(x).cast('I'),memoryview(y).cast('I'))) for x,y in zip(aa,bb)]
            examples['previewPixels']=result['previewPixels']
            if result.get("status")=="equal":
                for step in range(min(steps,4)):
                    assert examples.get("swift"+str(step))==examples.get("rust"+str(step))
            (folder/f'{scale}x.json').write_text(json.dumps(examples,indent=2))
        return result
    pixels.compare=capture
    try:yield
    finally:pixels.compare=standard

def compare(row, version):
    name=Path(row['page']).name.removesuffix('.loom')
    folder=out/name/version
    folder.mkdir(exist_ok=True,parents=True)
    with save_examples(folder):
        result=pixels.page(row,swift,tools/version,150,corpus,scales=scales,count_pixels=True)
    (folder/'comparison.json').write_text(json.dumps(result,ensure_ascii=False,indent=2))
    brief={}
    for scale in scales:
        val=result.get(str(scale),{})
        d=val.get('differences',[])
        brief[str(scale)]=dict(status=val.get('status'),frames=val.get('steps'),visible=val.get('nonuniformFrames'),
             changed=len(d),preview=val.get('previewPixels'),pixels=sum(f.get('pixels',0) for f in d),first=d[0] if d else None)
        if val.get('error'):brief[str(scale)]['error']=val['error'][:245]
    print(name,version,result['status'],json.dumps(brief,ensure_ascii=False)[:1340],flush=True)
    return result

if __name__=='__main__':
    parser=argparse.ArgumentParser()
    for arg in ('engine','corpus','tools','out'):parser.add_argument(arg,type=Path)
    parser.add_argument('--fractional',action='store_true')
    args=parser.parse_args()
    engine,corpus,tools,out=map(lambda p:p.resolve(),(args.engine,args.corpus,args.tools,args.out))
    sys.path.insert(0,str(engine/'rust/runtime-proof'))
    import pixels
    out.mkdir(exist_ok=True,parents=True)
    swift=tools/'loom-runtime-record'
    os.environ['LOOM_PROOF_LOCALE_HOST']=str(swift)
    rows=[json.loads(s) for s in (corpus/'results.jsonl').read_text().splitlines() if s]
    assert len(rows)>=2
    scales=(1,1.25,1.5,2) if args.fractional else (1,2)
    summary={}
    problems=[]
    rects=json.loads((corpus/'rects.json').read_text())
    (out/'rects.json').write_text(json.dumps(rects,indent=2))
    for row in rows:
        try:
            frame_rect=rects[Path(row['page']).name]
            report={version:compare(row,version) for version in ('before','mapped','after')}
            summary[row['page']]=report
            for scale in scales:
                a,m,b=[r.get(str(scale),{}) for r in report.values()]
                if any(v.get('status') not in ('different','equal') or not v.get('nonuniformFrames') or
                       not v.get('previewPixels') or v.get('steps')!=a.get('steps') for v in (a,m,b)):
                    problems.append((row['page'],scale))
        except Exception as e:
            traceback.print_exc()
            problems.append((row['page'],str(e)[:200]))
    (out/'results.json').write_text(json.dumps(summary,ensure_ascii=False,indent=2))
    if problems:sys.exit(f'Inspect these cases: {problems}')
