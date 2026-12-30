use loom_motion::{FrameAsk, FrameStore, FrameInfo, MediaEvent};
use std::collections::BTreeSet;

fn main() {
    for name in [
        "frames:a:once:count=2:end=first:rate=30:tint", "frames:a:loop:rate=30:tint",
        "frames:a:once:end=first:rate=30:tint", "frames:a:once:count=3:end=last:rate=30:tint",
        "frames:a:once:count=2:end=first:rate=30:from=10:to=39:tint",
    ] {
        for size in [30u32, 60] {
            let n = 60usize;
            let mut store = FrameStore::default();
            let mut history = [0; 4];
            let mut batches = [0; 4];
            let mut delivered = BTreeSet::new();
            let mut peak = 0;
            let mut ended = vec![];
            let mut seen: Vec<(i32,usize)> = vec![];
            for tick in -3i32..=378 {
                let t = f64::from(tick.max(0))/60.;
                store.begin(0, t, true, false);
                let result = store.show(0,1,name,size,size);
                store.end(0);
                if let Some(idx) = result.index {
                    if seen.last().is_none_or(|s| s.1 != idx) {seen.push((tick,idx));}
                }
                for e in result.events {
                    if let MediaEvent::Ended {..} = e {ended.push(tick);}
                }
                while let Some(ask) = store.take_ask() {
                    match ask {
                        FrameAsk::Open{key} => store.opened(&key,FrameInfo {width: size, height: size, frames:n, rate:30, tintable:true}),
                        FrameAsk::Frames{request,frame,first,count,step} => {
                            let span=if name.contains("from=10") {60} else {120};
                            let part=(tick.max(0) as usize/span).min(3);
                            history[part]+=count;
                            batches[part]+=1;
                            let row=frame.width as usize*4;
                            let pixels=(0..count).flat_map(|i| {
                                let idx=first + i*step;
                                delivered.insert(idx);
                                std::iter::repeat_n(idx as u8, row * frame.height as usize)
                            }).collect::<Vec<_>>();
                            assert!(store.deliver(request,row,&pixels));
                            peak = peak.max(store.bytes());
                        },
                        FrameAsk::Close{..} => {}
                    }
                }
            }
            println!("{name} {size} frames={history:?} unique={} batches={batches:?} peak={peak} rest={} ended={ended:?} changes={} last={:?}",delivered.len(),store.bytes(),seen.len(),seen.last());
            if name.starts_with("frames:a:once:count=2") && !name.contains("from") {
                assert_eq!(seen.len(),121);
                assert_eq!(ended,[240]);
                assert_eq!(seen.last(),Some(&(240,0)));
                assert_eq!(store.bytes(),size as usize*size as usize*4);
                assert!(seen.iter().enumerate().all(|(i,(_,frame))| *frame == i%60));
                if std::env::args().nth(1).as_deref()==Some("after") {
                    assert_eq!(history,[60,0,0,0]);
                    assert_eq!(batches,[15,0,0,0]);
                }
            }
            if size == 30 { println!("{seen:?}"); }
        }
    }
}
