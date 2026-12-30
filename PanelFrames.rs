
#[cfg(test)]
mod checked_finite_passes {
    use super::*;
    use crate::desktop::window::set_test_time;
    use std::{hint::black_box, time::Instant};

    fn play(case: &str, side: u32, retained: bool, number: usize, turns: usize) -> [usize; 7] {
        let own = owner();
        let base = 8.0 * number as f64;
        let name = format!("frames:qa{number}:{case}");
        let pixels = [21, 56, 90, 255].repeat(4 * (side * side) as usize);
        let mut result = [0; 7];
        let mut key = [0u8; 128];
        let bytes = || STORE.with_borrow(|store| store.bytes());
        for tick in 0..248_usize {
            set_test_time(Some(base + tick.saturating_sub(2) as f64 / 60.));
            begin(own, true);
            let (picture, shown) = show(own, 1, &name, side, side);
            end(own);
            if retained && (2..242).contains(&tick) {
                ResidentLoop::new(own, 1).retain();
            }
            if tick >= 2 {
                let index = shown.index.expect("a frame on every tick");
                assert!(picture.id != 0);
                assert!(still::loom_image_derived_exists(STORE.with_borrow(|s| s.pixels(own,1).unwrap().0)));
                let expected = if tick >= 2 + turns * 120 {0} else {((tick - 2) / 2) % 60};
                let distance = index.abs_diff(expected);
                assert!(distance <= 1 || distance == 59, "skipped at {tick}: {index} vs {expected}");
                if tick >= 2 + turns * 120 {assert_eq!(index, 0);}
                result[0] += index;
                result[1] += shown.events.iter().filter(|v| matches!(v, loom_render::motion::MediaEvent::Ended {..})).count();
            }
            loop {
                let request = loom_frames_take_ask(key.as_mut_slice().into());
                match request.kind {
                    1 => loom_frames_opened(key[..request.key_length as usize].into(), side, side, 60, 30, true),
                    2 => {
                        result[2] += request.count as usize;
                        result[3] += 1;
                        let n = (request.count * side * side * 4) as usize;
                        assert!(loom_frames_deliver(request.request, side * 4, pixels[..n].into()));
                    },
                    0 => break,
                    _ => {}
                }
            }
            result[4] = result[4].max(bytes());
        }
        assert_eq!(result[1],1);
        result[5] = bytes();
        close(own);
        set_test_time(Some(base+7.));
        age();
        result[6] = bytes();
        assert_eq!(result[6], (side * side * 4) as usize);
        STORE.with_borrow_mut(|s| s.retain_pixels(|_| false));
        assert_eq!(bytes(), 0);
        result
    }

    #[test]
    fn picture_round_trip_cost() {
        let mut serial = 0;
        let mut next = || { serial += 1; serial };
        let passes = std::env::var("LOOM_COST_GROUP").unwrap().parse::<usize>().unwrap();
        for (case, side, retained, turns) in [
            ("Twice",30,false,2), ("Twice2X",60,false,2), ("Clipped",30,true,2), ("Clipped2X",60,true,2),
            ("Larger",96,false,2), ("Once",30,false,1), ("Once2X",60,false,1), ("Once96",96,false,1)
        ] {
            let name = format!("once:count={turns}:end=first:rate=30:tint");
            let warm = play(&name,side,retained,next(),turns);
            let start = Instant::now();
            let mut checksum = warm[0];
            for _ in 0..passes {
                let more = black_box(play(&name,side,retained,next(),turns));
                assert_eq!(&more[1..],&warm[1..]);
                checksum = checksum.wrapping_add(more[0]);
            }
            println!("PLAY {case} {} {warm:?} {checksum}", start.elapsed().as_nanos()/passes as u128/246);
        }
        set_test_time(None);
    }
}
