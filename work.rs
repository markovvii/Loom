
#[test]
fn one_change_per_second() {
    for (name, body) in [
        ("plain", r#"Text("Hello").lineLimit(lines)"#),
        ("unlimited", HIDDEN),
        ("first", r#"Text(spans: [["text": "Hi"], ["text": "secret", "spoiler": true]]).lineLimit(lines)"#),
        ("below", r#"Text(spans: [["text": "Hi\n\n"], ["text": "secret", "spoiler": true]]).lineLimit(lines)"#),
        ("switch", r#"Text(spans: [["text": "Hi\n"], ["text": "secret", "spoiler": true]]).lineLimit(lines)"#),
        ("markup", r#"Text("Hello\n\n||second||").markdown("rich").lineLimit(lines)"#),
    ] {
        let header = "state lines = 1\non turn() { lines = 3 - lines }\n";
        let bytes = compiled(&format!("{header}{body}"));
        let mut session = Session::open(decode(&bytes, DecodeProfile::Bundled).unwrap(), Trust::App).unwrap();
        let mut page = PageLayout::default();
        let mut scene = Scene::default();
        page.show(&mut session, &mut Letters, SIZE).unwrap();
        let mut present = |index: i32| {
            session.step(&[Event::Handler("turn", &[])]).unwrap();
            let mut time = 5. + index as f64;
            let end = time + 1. - 1e-6;
            for frames in 1..=30 {
                page.show(&mut session, &mut Letters, SIZE).unwrap();
                page.scene_at(Stage::at(time), SIZE, Grid::default(), &mut scene);
                assert!(scene.is_complete());
                let Some(next) = std::hint::black_box(&scene).wake else { return frames };
                assert_eq!(next, DUST.unwrap());
                time += next;
                if time >= end { return frames; }
            }
            unreachable!()
        };
        for index in 0..200 { present(index); }
        let count = 2000;
        let begin = std::time::Instant::now();
        let frames = (200..200 + count).map(present).sum::<i32>();
        let elapsed = begin.elapsed().as_nanos() / count as u128;
        println!("work {name} {elapsed} {frames}");
    }
}
