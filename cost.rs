
#[test]
fn turn_and_present_sample() {
    let count = 5000;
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
            page.show(&mut session, &mut Letters, SIZE).unwrap();
            page.scene_at(Stage::at(5. + index as f64 / 60.), SIZE, Grid::default(), &mut scene);
            assert!(scene.is_complete());
            std::hint::black_box(&scene);
            i32::from(scene.wake.is_some())
        };
        for index in 0..800 { present(index); }
        let begin = std::time::Instant::now();
        let times = (800..800 + count).map(present).sum::<i32>();
        let elapsed = begin.elapsed().as_nanos() / count as u128;
        println!("cost {name} {elapsed} {times}");
    }
}
