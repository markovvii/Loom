use loom_motion::{FrameAsk, FrameInfo, FrameStore};
fn trial(kind:&str, second:bool, size:u32, name:&str)->Vec<(usize,Option<usize>,usize)> {
    let mut store=FrameStore::default();
    let mut lost=vec![];
    let mut counts=[0usize;3];
    for tick in -2i32..=64 {
        let n=tick.max(0) as usize;
        let time=n as f64/32.;
        store.begin(0,time,true,false);
        let x=store.show(0,1,name,size,size);
        let expected=if n>=32 && second {0} else if n==64 && name.contains("end=last") {31} else {n%32};
        if tick>=0 && x.index!=Some(expected) {lost.push((n,x.index,expected));}
        if n>=30 && second {
            let y=store.show(0,2,name,size,size);
            if n>31 {
                let exp=(n-32)%32;
                if y.index!=Some(exp) {lost.push((100+n,y.index,exp));}
            }
        }
        store.end(0);
        if tick<0 || n%2==1 {
            while let Some(ask) = store.take_ask() {
                match ask {
                    FrameAsk::Open{key} => store.opened(&key,FrameInfo {width:size,height:size,frames:32,rate:32,tintable:false}),
                    FrameAsk::Frames{request,count,..} => {
                        let row=size as usize *4;
                        counts[n/32]+=count;
                        assert!(store.deliver(request, row, &vec![0;row*size as usize*count]));
                    },
                    _=>{}
                }
            }
        }
    }
    println!("{kind} {size} {counts:?} lost={:?}", &lost[..lost.len().min(4)]);
    lost
}
fn main(){
    for size in [30,96] {
        trial("first",false,size,"frames:a:once:count=2:end=first");
        trial("last",false,size,"frames:a:once:count=2:end=last");
        trial("shared",true,size,"frames:a:once:end=first");
    }
}
