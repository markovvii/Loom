from pathlib import Path
import sys,os,signal,subprocess as sp,hashlib,time
from contextlib import contextmanager
@contextmanager
def x11_recipient(size):
    sys.path.append('/usr/lib/python3/dist-packages')
    from Xlib import X,display
    conn=display.Display()
    requestor=conn.screen().root.create_window(0,0,1,1,0,0,X.InputOnly,X.CopyFromParent,event_mask=X.PropertyChangeMask)
    prop=conn.intern_atom('LOOM_QA_RECEIPT')
    target=conn.intern_atom('image/png')
    incr=conn.intern_atom('INCR')
    def expired(*_):raise TimeoutError('No selection event')
    old=signal.signal(signal.SIGALRM,expired)
    signal.alarm(12)
    try:
        requestor.convert_selection(conn.intern_atom('CLIPBOARD'),target,prop,X.CurrentTime)
        conn.flush()
        while True:
            event=conn.next_event()
            if event.type==X.SelectionNotify:
                assert event.property==prop
                break
        head=requestor.get_full_property(prop,X.AnyPropertyType)
        assert head and head.property_type==incr and head.format==32 and head.value[0]==size
        print('X11 recipient holds the INCR announcement, no chunk requested yet',int(head.value[0]),flush=True)
        def finish():
            chunks=[]
            while True:
                requestor.delete_property(prop)
                conn.flush()
                while True:
                    event=conn.next_event()
                    if event.type==X.PropertyNotify and event.atom==prop and event.state==X.PropertyNewValue:break
                part=requestor.get_full_property(prop,X.AnyPropertyType)
                assert part and part.property_type==target and part.format==8
                if len(part.value)==0:break
                chunks.append(bytes(part.value))
            print('INCR chunks after owner change',len(chunks),flush=True)
            return b''.join(chunks)
        yield finish
    finally:
        signal.alarm(0)
        signal.signal(signal.SIGALRM,old)
        requestor.destroy()
        conn.close()
@contextmanager
def wayland_recipient(pid):
    def active():
        for path in (Path('/proc')/str(pid)/'task').glob('*/comm'):
            try:
                if path.read_text().strip()=='loom-copy':return True
            except FileNotFoundError:pass
        return False
    p=sp.Popen(['wl-paste','--no-newline','--type','image/png'],stdout=sp.PIPE,stderr=sp.PIPE)
    try:
        import select
        assert select.select([p.stdout],[],[],4)[0]
        first=p.stdout.read(4096)
        assert len(first)==4096 and p.poll() is None and active()
        print('Wayland recipient took the first 4096 bytes, loom-copy sender still active',flush=True)
        def finish():
            assert p.poll() is None and active(), 'The Wayland send must still be outstanding after the change'
            print('Wayland sender is still live with a new owner',flush=True)
            tail=p.stdout.read()
            assert p.wait(4)==0,p.stderr.read()
            return first+tail
        yield finish
    finally:
        if p.poll() is None:p.kill();p.wait()
