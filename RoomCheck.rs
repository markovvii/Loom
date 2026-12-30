use loom_motion::{FrameAsk, FrameInfo, FrameStore};
fn main() {
    for spare in [4000, 4063, 4064] {
        let mut store: FrameStore=FrameStore::default();
        for tick in 0..=23 {
            let time=tick as f64/30.;
            store.begin(0, time, true, false);
            if tick < 3 {
                store.show(0, 99, "frames:b:loop",spare,spare);
            } else {
                store.show(0, 1, "frames:a:once:count=2",60,60);
                if tick >= 20 { store.show(0, 2, "frames:a:once",62,62); }
            }
            store.end(0);
            if tick == 23 {
                let b=store.bytes();
                println!("{spare} held={b} another={}",store.retain_clip(0,2));
                break;
            }
            while let Some(ask)=store.take_ask() {
                match ask {
                    FrameAsk::Open{key}=> { store.opened(&key,FrameInfo {width:8,height:8,frames:60,rate:30,tintable:false}); },
                    FrameAsk::Frames{request,frame,count,..}=>{
                        let row=frame.width as usize*4;
                        assert!(store.deliver(request, row, &vec![0;row*frame.height as usize*count]));
                    },
                    FrameAsk::Close{..}=>{}
                }
            }
        }
    }
}
