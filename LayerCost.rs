#![forbid(unsafe_code)]

use loom_motion::{FrameAsk, FrameInfo, FrameStore, MediaEvent};
use std::hint::black_box;
use std::sync::Arc;
use std::time::Instant;
use tlottie::{CPURenderer, Composition};

const MOVIE: &[u8] = br#"{"v": "5.5.2", "fr": 30, "ip": 0, "op": 60, "w": 512, "h": 512, "layers": [{"ty": 4, "ind": 3, "ip": 0, "op": 60, "st": 0, "sr": 1, "ks": {"o": {"a": 0, "k": 100}, "r": {"a": 1, "k": [{"t": 0, "s": [0], "e": [360], "o": {"x": [0.33], "y": [0.33]}, "i": {"x": [0.67], "y": [0.67]}}, {"t": 60, "s": [360]}]}, "p": {"a": 0, "k": [256, 256, 0]}, "a": {"a": 0, "k": [0, 0, 0]}, "s": {"a": 0, "k": [100, 100, 100]}}, "shapes": [{"ty": "el", "p": {"a": 0, "k": [-40, -35]}, "s": {"a": 0, "k": [72, 72]}}, {"ty": "fl", "c": {"a": 0, "k": [1, 1, 1, 1]}, "o": {"a": 0, "k": 100}}]}, {"ty": 4, "ind": 2, "ip": 0, "op": 60, "st": 0, "sr": 1, "ks": {"o": {"a": 0, "k": 100}, "r": {"a": 1, "k": [{"t": 0, "s": [0], "e": [360], "o": {"x": [0.33], "y": [0.33]}, "i": {"x": [0.67], "y": [0.67]}}, {"t": 60, "s": [360]}]}, "p": {"a": 0, "k": [256, 256, 0]}, "a": {"a": 0, "k": [0, 0, 0]}, "s": {"a": 0, "k": [100, 100, 100]}}, "shapes": [{"ty": "el", "p": {"a": 0, "k": [0, 0]}, "s": {"a": 0, "k": [250, 250]}}, {"ty": "fl", "c": {"a": 0, "k": [0.12, 0.71, 0.94, 1]}, "o": {"a": 0, "k": 100}}]}, {"ty": 4, "ind": 1, "ip": 0, "op": 60, "st": 0, "sr": 1, "ks": {"o": {"a": 0, "k": 100}, "r": {"a": 1, "k": [{"t": 0, "s": [0], "e": [360], "o": {"x": [0.33], "y": [0.33]}, "i": {"x": [0.67], "y": [0.67]}}, {"t": 60, "s": [360]}]}, "p": {"a": 0, "k": [256, 256, 0]}, "a": {"a": 0, "k": [0, 0, 0]}, "s": {"a": 0, "k": [100, 100, 100]}}, "shapes": [{"ty": "el", "p": {"a": 0, "k": [0, -184]}, "s": {"a": 0, "k": [112, 112]}}, {"ty": "fl", "c": {"a": 0, "k": [1, 0.49, 0.21, 1]}, "o": {"a": 0, "k": 100}}]}]}"#;
const TICKS: usize = 246;
const TWICE: &str = "frames:a:once:count=2:end=first:rate=30:tint";

fn draw(renderer: &mut CPURenderer, side: u32, first: usize, count: usize, step: usize) -> Vec<[u8; 4]> {
    let area = (side * side) as usize;
    let mut batch = Vec::with_capacity(area * count);
    for i in 0..count {
        let mut pixels = vec![0u32; area];
        let index = (first + i * step) as f32;
        assert!(renderer.render(index, &mut pixels, side, side, Default::default()).is_ok());
        batch.extend(pixels.into_iter().map(u32::to_le_bytes));
    }
    batch
}

struct Movie {
    source: Arc<Composition>,
    info: FrameInfo,
    side: u32,
    reference: Vec<[u8; 4]>,
}

impl Movie {
    fn new(source: &Arc<Composition>, side: u32) -> Self {
        let info = FrameInfo {
            width: source.width,
            height: source.height,
            frames: source.frame_count() as usize,
            rate: source.frame_rate as u32,
            tintable: false,
        };
        assert_eq!((info.width, info.height, info.frames, info.rate), (512, 512, 60, 30));
        let mut renderer = CPURenderer::from_shared(Arc::clone(source));
        let reference = draw(&mut renderer, side, 0, info.frames, 1);
        let area = (side * side) as usize;
        assert_ne!(&reference[..area], &reference[30 * area..31 * area]);
        Self { source: Arc::clone(source), info, side, reference }
    }

    fn play<const VERIFY: bool>(&self, name: &str, viewers: u64, keep: bool, live: bool) -> [usize; 7] {
        let mut renderer = live.then(|| CPURenderer::from_shared(Arc::clone(&self.source)));
        let mut store: FrameStore = FrameStore::default();
        let row = self.side as usize * 4;
        let size = row * self.side as usize;
        let reference = self.reference.as_flattened();
        let mut data = [0; 7];
        for tick in 0..TICKS + 2 {
            store.begin(0, tick.saturating_sub(2) as f64 / 60., true, false);
            for id in 0..viewers {
                let shown = store.show(0, id, name, self.side, self.side);
                let picture = black_box(store.pixels(0, id));
                if VERIFY {
                    assert_eq!(shown.index.is_some(), tick >= 2);
                    if let Some(at) = shown.index {
                        let pixels = picture.unwrap();
                        assert_eq!(pixels.row_bytes, row);
                        assert!(pixels.bytes == reference[at * size..(at + 1) * size], "{name} tick {tick}, frame {at}");
                    }
                }
                data[0] += shown.index.unwrap_or(0);
                data[1] += shown.events.iter().filter(|e| matches!(e, MediaEvent::Ended { .. })).count();
            }
            store.end(0);
            if keep && (2..242).contains(&tick) {
                assert!(store.retain_clip(0, 0));
            }
            while let Some(ask) = store.take_ask() {
                match ask {
                    FrameAsk::Open { key } => store.opened(&key, self.info),
                    FrameAsk::Frames { request, first, count, step, .. } => {
                        let rendered;
                        let pixels = if let Some(player) = &mut renderer {
                            rendered = draw(player, self.side, first, count, step);
                            rendered.as_flattened()
                        } else {
                            assert_eq!(step, 1);
                            &reference[first * size..(first + count) * size]
                        };
                        let retained = store.retained_request(request);
                        assert!(store.deliver(request, row, pixels));
                        if let Some((owner, id)) = retained {
                            assert!(store.retain_clip(owner, id));
                        }
                        data[2] += count;
                        data[3] += 1;
                    }
                    FrameAsk::Close { .. } => {}
                }
            }
            data[4] = data[4].max(store.bytes());
        }
        data[5] = store.bytes();
        store.close(0);
        data[6] = store.bytes();
        data
    }
}

fn main() {
    let passes = std::env::args().nth(1).map(|s| s.parse::<usize>().unwrap()).unwrap_or(8);
    assert!(passes > 0);
    let live = match std::env::args().nth(2).as_deref() {
        None | Some("live") => true,
        Some("copy") => false,
        _ => panic!("RealMovie [passes] [live|copy]"),
    };
    let source = Arc::new(Composition::parse(MOVIE, &Default::default()).ok().expect("invalid movie"));
    for (kind, name, side, viewers, keep) in [
        ("Twice", TWICE, 30, 1, false),
        ("Twice2X", TWICE, 60, 1, false),
        ("Clipped", TWICE, 30, 1, true),
        ("Clipped2X", TWICE, 60, 1, true),
        ("Larger", TWICE, 96, 1, false),
        ("Still", "frames:a:still", 30, 1, false),
        ("Once", "frames:a:once:end=first", 30, 1, false),
        ("Loop", "frames:a:loop:rate=30", 30, 1, false),
        ("Shared", "frames:a:loop:rate=30", 24, 16, false),
    ] {
        let movie = Movie::new(&source, side);
        let expected = movie.play::<true>(name, viewers, keep, false);
        assert_eq!(movie.play::<true>(name, viewers, keep, true), expected);
        let start = Instant::now();
        for _ in 0..passes {
            let actual = movie.play::<false>(black_box(name), viewers, keep, live);
            assert_eq!(black_box(actual), expected);
        }
        let ns = start.elapsed().as_nanos() / passes as u128 / TICKS as u128;
        println!("{kind} {ns} {expected:?}");
    }
}
