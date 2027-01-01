#[test]
fn the_edges_of_a_grid_match_a_fresh_draw_as_rows_enter_and_leave() {
    let bytes = hex_bytes(include_str!("../../../tests/fixtures/grouped-tiles.txt"));
    for density in [1.0, 1.25, 1.5, 2.0] {
        let (mut kept, mut fresh) = (Shown::open(&bytes, false), Shown::open(&bytes, true));
        let steps = [0., 52., 1., -1., 1., -1., 0., 0., 0., 42., -1., 0.1, 0.9, 41., -85., -42.];
        for (tick, dy) in steps.into_iter().enumerate() {
            for shown in [&mut kept, &mut fresh] {
                shown.size = Size { width: 312., height: if tick == 6 { 160. } else { 200. } };
                shown.grid = Grid { factor: 1.0, backing: density };
                if tick == 7 || tick == 8 {
                    let id = if tick == 7 { 6 } else { -1 };
                    shown.session.step(&[Event::Handler("select", &[Input::Int(id)])]).unwrap();
                }
                if dy != 0. { shown.wheel(dy); }
                shown.draw(tick as f64);
            }
            assert_scenes_match(&kept.scene, &fresh.scene, &format!("grid {density} at {tick}"));
            println!("grid {density} {tick} {} / {}", kept.scene.kept_commands(), kept.scene.commands.len());
        }
    }
}
