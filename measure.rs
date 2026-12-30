
#[cfg(test)]
#[test]
fn measure_interrupting_a_held_glide() {
    use std::hint::black_box;
    use gpui::{px, point};
    thread_local! { static FREE: Cell<u32> = const { Cell::new(0) }; }
    extern "C" fn step(_: f32, _: f32, _: f32, dy: f32) -> bool {
        FREE.set(FREE.get() + 1);
        dy != 0.
    }
    super::forget();
    super::STEP.set(Some(step));
    let change = Change { at: point(px(80.), px(80.)), dy: 5., source: Source::Glide, pending: false, last: Instant::now() };
    let n: u32 = 250000;
    for active in [false, true] {
        let start = Instant::now();
        for _ in 0..n {
            if active {
                MOMENTUM.set(super::Momentum::Moves(black_box(1.)));
                HELD.set(Some(black_box(change)));
            }
            finish();
            black_box(MOMENTUM.get());
        }
        let ns = start.elapsed().as_nanos();
        let delivered = FREE.take();
        assert_eq!(delivered, if active { n * 2 } else { 0 });
        println!("glide-timing {active} {n} {ns} {delivered}");
    }
    super::STEP.set(None);
    super::forget();
}
