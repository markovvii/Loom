import random,os,subprocess as sp,statistics,hashlib,time,sys,struct,zlib,json,tempfile,shutil,signal,math,re
from pathlib import Path
from contextlib import contextmanager
root=Path.cwd()
display=sys.argv[1]
assert display in ('x11','wayland')
assert bool(os.getenv('DISPLAY'))==(display=='x11')
assert bool(os.getenv('WAYLAND_DISPLAY'))==(display=='wayland')
logs=root/'logs'/display
logs.mkdir(exist_ok=True,parents=True)
tmp=Path(os.environ['RUNNER_TEMP'])/('samples-'+display)
tmp.mkdir(exist_ok=True)
binary=Path(os.environ.get('BOARD_BIN','/bin/false')).resolve()
peerprefix=['xclip','-selection','clipboard'] if display=='x11' else []
def copy_command(mime):
    return peerprefix+['-in','-quiet','-target',mime] if display=='x11' else ['wl-copy','--foreground','--type',mime]
def paste_command(mime):
    return peerprefix+['-out','-target',mime] if display=='x11' else ['wl-paste','--no-newline','--type',mime]
def read_peer(mime):
    return sp.check_output(paste_command(mime),stderr=sp.PIPE,timeout=4)
def peer_write(mime,data):
    p=sp.Popen(copy_command(mime),stdin=sp.PIPE,stdout=sp.DEVNULL,stderr=sp.DEVNULL)
    p.stdin.write(data)
    p.stdin.close()
    return p
def stop(p):
    if p.poll() is None:
        p.terminate()
        try:p.wait(2)
        except sp.TimeoutExpired:p.kill();p.wait()
def preflight():
    checks=[('text/plain;charset=utf-8','Привет 👋\nend'.encode()),('text/uri-list',b'file:///tmp/b%20name.txt\r\n'),('image/png',bytes(range(256))*19531)]
    for mime,data in checks:
        peer=peer_write(mime,data)
        try:
            for i in range(50):
                try:
                    if read_peer(mime)==data:break
                except sp.CalledProcessError:pass
                if peer.poll() is not None:raise AssertionError((mime,peer.returncode))
                time.sleep(.025)
            else:raise AssertionError('Cannot exchange '+mime)
            print('verified',display,mime,len(data),flush=True)
        finally:stop(peer)
def chunk(kind,payload):
    return struct.pack('>I',len(payload))+kind+payload+struct.pack('>I',zlib.crc32(kind+payload))
def png(width,height,size):
    scanline=b'\0'+bytes(v for x in range(width) for v in (x%256,181,42,255))
    raw=scanline*height
    blob=zlib.compress(raw,0)
    ihdr=chunk(b'IHDR',struct.pack('>IIBBBBB',width,height,8,6,0,0,0))
    header=b'\x89PNG\r\n\x1a\n'+ihdr
    body=chunk(b'IDAT',blob)+chunk(b'IEND',b'')
    length=size-len(header)-len(body)-12
    assert 0<=length<=16384 and zlib.decompress(blob)==raw
    result=header+chunk(b'npAD',bytes(length))+body
    assert len(result)==size
    return result
def fixtures():
    pixels=bytearray(random.Random(117).randbytes(2048*2048*4))
    pixels[3::4]=bytes([255])*(2048*2048)
    (tmp/'prepared').write_bytes(pixels)
    print('input prepared rgba',len(pixels),hashlib.sha256(pixels).hexdigest())
    for name,payload in [('empty',b''),('text','Hello from Telegram 👋 — selection'.encode()),('5MB',png(1024,1220,5_000_000)),('16MiB',png(2048,2047,16*1024**2))]:
        (tmp/name).write_bytes(payload)
        print('input',name,len(payload),hashlib.sha256(payload).hexdigest())
def environment(side,**kwargs):
    lib=(root/'libs'/side).resolve()
    return dict(os.environ,LD_LIBRARY_PATH=':'.join([str(lib),str(binary.parent),os.getenv('LD_LIBRARY_PATH','')]),**kwargs)
def case(side,which,filename,**kwargs):
    @contextmanager
    def managed():
        with filename.open('wb') as log:
            child=sp.Popen([str(binary),'LinuxPortalTests.'+which],env=environment(side,**kwargs),stdout=log,stderr=sp.STDOUT)
            try:
                yield child
                result=child.wait(timeout=45)
                content=filename.read_text(errors='replace')
                if result or which.split('/')[-1]+"' passed" not in content or 'skipped' in content.lower():
                    raise RuntimeError((which,result,content[-1250:]))
            finally:stop(child)
    return managed()
def wait_file(path,p,wait=30):
    end=time.monotonic()+wait
    while time.monotonic()<end:
        if path.exists() and path.stat().st_size>0:return path.read_text()
        if p.poll() is not None:raise RuntimeError(('ended before '+path.name,p.returncode))
        time.sleep(.002)
    raise RuntimeError('timed out waiting for '+path.name)
def integration(side):
    name='ClipboardTests/testAnotherProgramReturnsWhatWasCopied'
    directory=tmp/('exchange-'+side)
    directory.mkdir()
    others=[]
    try:
        with case(side,name,logs/(side+'-exchange.log'),LOOM_CLIPBOARD_SMOKE=str(directory)) as p:
            for i,expected in enumerate(['text/plain;charset=utf-8','text/uri-list','image/png','image/png','empty'],1):
                mime=wait_file(directory/str(i),p).strip()
                assert mime==expected,(i,mime)
                if mime=='empty':mime='text/plain;charset=utf-8';data=b'empty'
                else:
                    for attempt in range(14):
                        try:data=read_peer(mime);break
                        except sp.CalledProcessError:
                            if attempt==13:raise
                            time.sleep(.01)
                    if i==1:assert data=='Привет 👋\nend'.encode(),data[:64]
                    if i==2:assert data.count(b'file:///')==3 and b'b%20name.txt' in data,data[:240]
                    if i==3:assert data==(bytes((i*31)&255 for i in range(256))*19532)[:5000000],len(data)
                    if i==4:assert data.startswith(b'\x89PNG\r\n\x1a\n'),data[:20]
                print('peer',display,side,i,mime,len(data),hashlib.sha256(data).hexdigest()[:16],flush=True)
                others.append(peer_write(mime,data))
    finally:
        for peer in others:stop(peer)
    print('PASS exchange',display,side)
def memory(pid,side):
    base=Path('/proc')/str(pid)
    maps=(base/'maps').read_text()
    actual={line.split()[-1] for line in maps.splitlines() if 'libloom_gpui.so' in line}
    wanted=str((root/'libs'/side/'libloom_gpui.so').resolve())
    assert actual=={wanted},(actual,wanted)
    rollup=(base/'smaps_rollup').read_text()
    status=(base/'status').read_text()
    return {name:int(re.search('^'+name+r':\s+(\d+) kB',source,re.M)[1]) for source,names in ((rollup,('Rss','Private_Dirty','Anonymous')),(status,('VmHWM','VmRSS'))) for name in names}
def replacement(side):
    from transfer import x11_recipient,wayland_recipient
    label='transfer-'+side
    folder=tmp/label
    folder.mkdir()
    data=(tmp/'16MiB').read_bytes()
    marker='new-synthetic-owner'
    mime='text/plain;charset=utf-8'
    peer=None
    try:
        with case(side,'LinuxBoardMeasurements/testOwnedPaste',logs/(label+'.log'),BOARD_SESSION=str(folder),BOARD_CASE='16MiB',BOARD_INPUT=str(tmp/'16MiB'),BOARD_SWITCH=marker) as p:
            pid=int(wait_file(folder/'start',p))
            (folder/'start.seen').touch()
            assert int(wait_file(folder/'copied',p))==pid
            memory(pid,side)
            with (x11_recipient(len(data)) if display=='x11' else wayland_recipient(pid)) as finish:
                peer=peer_write(mime,marker.encode())
                for i in range(50):
                    try:
                        if read_peer(mime)==marker.encode():break
                    except sp.CalledProcessError:pass
                    time.sleep(.01)
                else:raise AssertionError('New selection not visible')
                (folder/'copied.seen').touch()
                assert int(wait_file(folder/'foreign',p))==pid
                print('new selection visible to another process and original host',display,side,flush=True)
                payload=finish()
                assert payload==data,(len(payload),len(data))
                (folder/'foreign.seen').touch()
        print('PASS active transfer across a new owner',display,side,len(payload),hashlib.sha256(payload).hexdigest(),flush=True)
    finally:
        if peer:stop(peer)
def experiment(side,size,batch):
    label=f'{batch}-{side}-{size}'
    folder=tmp/label
    folder.mkdir()
    mem={}
    with case(side,'LinuxBoardMeasurements/testOwnedPaste',logs/(label+'.log'),BOARD_SESSION=str(folder),BOARD_CASE=size,BOARD_INPUT=str(tmp/size)) as p:
        for stage in ('start','copied','pasted','done'):
            pid=int(wait_file(folder/stage,p))
            mem[stage]=memory(pid,side)
            (folder/(stage+'.seen')).touch()
    times=json.loads((folder/'samples.json').read_text())
    assert set(times)=={'copy','ingest','offer','probes','payload','paste'}
    assert all(len(t)==(61 if size in ('empty','text') else 31) for t in times.values())
    length=int((folder/'bytes').read_text())
    if size=='prepared':assert 2**23<length<20*2**20
    else:assert length==(tmp/size).stat().st_size
    record=dict(nbytes=length,batch=batch,side=side,size=size,display=display,mem=mem,ns=times)
    (logs/(label+'.json')).write_text(json.dumps(record))
    print(display,label,'paste_us',round(statistics.median(times['paste'])/1000,2),'copy_us',round(statistics.median(times['copy'])/1000,2),'RSS_kB',mem['copied']['Rss']-mem['start']['Rss'],'HWM_kB',mem['copied']['VmHWM'],flush=True)
def main():
    if len(sys.argv)>2 and sys.argv[2]=='preflight':
        fixtures();preflight();return
    assert binary.is_file() and binary.name!='false'
    fixtures()
    errors=[]
    for side in ['before','after']:
        try:integration(side)
        except Exception as e:
            errors.append(str(e));print('INTEGRATION FAILED',display,side,repr(e),flush=True)
            print((logs/(side+'-exchange.log')).read_text(errors='replace')[-1050:])
    for side in ['before','after']:
        try:replacement(side)
        except Exception as e:
            errors.append(str(e));print('TRANSFER FAILED',display,side,repr(e),flush=True)
            print((logs/('transfer-'+side+'.log')).read_text(errors='replace')[-1050:])
    sizes=['5MB','16MiB','prepared','text','empty']
    for batch in range(4):
        for size in sizes[batch:]+sizes[:batch]:
            for side in (['before','after'] if batch in (0,3) else ['after','before']):
                try:experiment(side,size,batch)
                except Exception:
                    print((logs/f'{batch}-{side}-{size}.log').read_text(errors='replace')[-1600:])
                    raise
    if errors:raise AssertionError(errors)
if __name__=='__main__':main()
