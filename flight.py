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
def run(side):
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
    payload=png(2048,2047,16777216)
    given=ct.create_string_buffer(payload)
    assert lib.loom_pasteboard_write(blank,Bytes(ct.addressof(given),len(payload)))
    ct.memset(ct.addressof(given),0,len(payload))
    del given
    time.sleep(.05)
    original=state()
    assert original.can_read_image and not original.has_string
    owner=None
    mime='text/plain;charset=utf-8'
    marker=b'next-synthetic-owner'
    try:
        with (x11_recipient(len(payload)) if display=='x11' else wayland_recipient(os.getpid())) as finish:
            owner=peer_write(mime,marker)
            for _ in range(100):
                now=state()
                if now.change_count!=original.change_count and now.has_string and not now.can_read_image:break
                time.sleep(.01)
            else:raise AssertionError('No ownership change')
            assert read_peer(mime)==marker
            contents=[]
            found=Found(lambda data:contents.append(ct.string_at(data.data,data.length)))
            assert lib.loom_pasteboard_read(b'public.utf8-plain-text',True,found) and contents==[marker]
            print('Observed foreign marker from both receiver and host',display,side,flush=True)
            actual=finish()
            assert actual==payload,(len(actual),len(payload))
            print('PASS active transfer after foreign claim',display,side,len(actual),hashlib.sha256(actual).hexdigest(),flush=True)
    finally:
        if owner:stop(owner)
if len(sys.argv)==2:
    for side in ['before','after']:sp.run([sys.executable,'-u',__file__,display,side],check=True)
else:run(sys.argv[2])
