use loom_motion::{FrameAsk, FrameStore, FrameInfo, MediaEvent};
use std::hint::black_box;
use std::time::Instant;

fn run(name:&str, side:u32, viewers:usize, keep:bool, ticks:usize) -> [usize;7] {
    let mut store=FrameStore::default();
    let row=side as usize*4;
    let size=row*side as usize;
    let pixels=vec![42u8;size*4];
    let mut data=[0usize;7];
    for tick in 0..ticks+2 {
        store.begin(0, tick.saturating_sub(2) as f64/60., true, false);
        for id in 0..viewers {
            let shown=store.show(0,id as u64,name,side,side);
            if let Some(at)=shown.index {
                data[0]+=at;
                for e in shown.events {
                    if matches!(e,MediaEvent::Ended{..}) {data[1]+=1;}
                }
            }
        }
        store.end(0);
        if keep && tick>=2 && tick<242 { let _=store.retain_clip(0,0); }
        while let Some(ask)=store.take_ask() {
            match ask {
                FrameAsk::Open{key}=>store.opened(&key,FrameInfo {width:side,height:side,frames:60,rate:30,tintable:false}),
                FrameAsk::Frames{request,count,..}=>{
                    let retained=keep && store.retained_request(request).is_some();
                    assert!(store.deliver(request,row,&pixels[..size*count]));
                    data[2]+=count;
                    data[3]+=1;
                    if retained { let _=store.retain_clip(0,0); }
                }
                FrameAsk::Close{..}=>{}
            }
        }
        data[4]=data[4].max(store.bytes());
    }
    data[5]=store.bytes();
    store.close(0);
    data[6]=store.bytes();
    data
}
fn main() {
    let passes=std::env::args().nth(1).map(|s|s.parse::<usize>().unwrap()).unwrap_or(8);
    let once="frames:a:once:count=2:end=first:rate=30:tint";
    for (kind,name,side,copies,keep,ticks) in [
        ("Twice",once,30,1,false,246),
        ("Twice2X",once,60,1,false,246),
        ("Clipped",once,30,1,true,246),
        ("Larger",once,96,1,false,246),
        ("Still","frames:a:still",30,1,false,246),
        ("Once","frames:a:once:end=first",30,1,false,246),
        ("Loop","frames:a:loop:rate=30",30,1,false,246),
        ("Shared","frames:a:loop:rate=30",24,16,false,246),
    ] {
        let data=run(name,side,copies,keep,ticks);
        let start=Instant::now();
        for _ in 0..passes {
            let more=black_box(run(black_box(name),side,copies,keep,ticks));
            assert_eq!(more,data);
        }
        println!("{kind} {} {:?}",start.elapsed().as_nanos()/passes as u128/ticks as u128,data);
    }
}
