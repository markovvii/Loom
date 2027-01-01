import zlib,struct
from exercise import chunk,copy_command,paste_command
import os,sys,time,ctypes as ct,subprocess as sp,hashlib
from exercise import display,root,png,read_peer,peer_write,stop
from transfer import x11_recipient,wayland_recipient
class Bytes(ct.Structure):
    _fields_=[('data',ct.c_void_p),('length',ct.c_size_t)]
class State(ct.Structure):
    _fields_=[('change_count',ct.c_int64),('available',ct.c_int64),('has_string',ct.c_bool),('can_read_image',ct.c_bool)]
Offer=ct.CFUNCTYPE(None)
Schedule=ct.CFUNCTYPE(None,Offer)
Found=ct.CFUNCTYPE(None,Bytes)
def run(side,size):
    lib=ct.CDLL(str(root/'libs'/side/'libloom_gpui.so'))
    lib.loom_pasteboard_connect.argtypes=[Schedule]
    lib.loom_pasteboard_connect.restype=ct.c_bool
    lib.loom_pasteboard_write.argtypes=[Bytes,Bytes]
    lib.loom_pasteboard_write.restype=ct.c_bool
    lib.loom_pasteboard_query.argtypes=[Bytes,ct.c_void_p]
    lib.loom_pasteboard_query.restype=State
    lib.loom_pasteboard_read.argtypes=[ct.c_char_p,ct.c_bool,Found]
    lib.loom_pasteboard_read.restype=ct.c_bool
    schedule=Schedule(lambda offer: offer())
    assert lib.loom_pasteboard_connect(schedule)
    zero=ct.create_string_buffer(1)
    blank=Bytes(ct.addressof(zero),0)
    state=lambda:lib.loom_pasteboard_query(blank,None)
    owner=sp.Popen(copy_command('image/png'),stdin=sp.PIPE,stdout=sp.DEVNULL,stderr=sp.DEVNULL)
    try:
        sent=hashlib.sha256()
        length=0
        def put(b):
            nonlocal length
            sent.update(b)
            length+=len(b)
            owner.stdin.write(b)
        w,h=8192,8188
        put(b'\x89PNG\r\n\x1a\n')
        put(chunk(b'IHDR',struct.pack('>IIBBBBB',w,h,8,6,0,0,0)))
        row=b'\0'+bytes(v for x in range(w) for v in (x%256,181,42,255))
        z=zlib.compressobj(0)
        for start in range(0,h,32):
            block=z.compress(row*min(32,h-start))
            if block:put(chunk(b'IDAT',block))
        put(chunk(b'IDAT',z.flush()))
        remain=size-length-24
        assert 0<remain<2**20
        put(chunk(b'npAD',bytes(remain)))
        put(chunk(b'IEND',b''))
        owner.stdin.close()
        assert length==size
        expected=sent.hexdigest()
        for _ in range(1000):
            if state().can_read_image:break
            assert owner.poll() is None
            time.sleep(.01)
        assert state().can_read_image
        current=state().change_count
        check=hashlib.sha256()
        count=0
        with sp.Popen(paste_command('image/png'),stdout=sp.PIPE,stderr=sp.PIPE) as witness:
            while True:
                block=witness.stdout.read(1024**2)
                if not block:break
                check.update(block)
                count+=len(block)
            assert witness.wait(3)==0 and count==size and check.hexdigest()==expected,(count,size)
        print('independent reader verified',display,side,size,expected,flush=True)
        got=[]
        def consume(item):
            view=(ct.c_ubyte*item.length).from_address(item.data)
            got.append((item.length,hashlib.sha256(view).hexdigest()))
        callback=Found(consume)
        started=time.monotonic()
        answer=lib.loom_pasteboard_read(b'public.png',False,callback)
        duration=time.monotonic()-started
        unchanged=state().change_count==current and state().can_read_image
        print('Host read',display,side,size,answer,'count',len(got),'took',round(duration,3),'owner stable',unchanged,flush=True)
        assert unchanged and duration<29
        if size==2**28:
            assert answer and got==[(size,expected)]
        else:
            assert size==2**28+1 and not answer and not got
        print('PASS inbound boundary',display,side,size,flush=True)
    finally:stop(owner)
if len(sys.argv)==2:
    status=0
    for side in ['before','after']:
        for size in [2**28,2**28+1]:
            result=sp.run([sys.executable,'-u',__file__,display,side,str(size)],timeout=110)
            status|=int(result.returncode!=0)
    sys.exit(status)
else:run(sys.argv[2],int(sys.argv[3]))
