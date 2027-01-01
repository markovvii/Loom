#[test]
fn the_edges_of_a_grid_match_a_fresh_draw_as_rows_enter_and_leave() {
    let bytes = hex_bytes(include_str!("../../../tests/fixtures/moving-rows.txt"));
    for density in [1.0, 1.25, 1.5, 2.0] {
        let (mut kept, mut fresh) = (Shown::open(&bytes, false), Shown::open(&bytes, true));
        for (tick, dy) in [0., 172., 1., -1., 1., -1., 42., -1., 0.1, 0.9, 41., -85., -42.].into_iter().enumerate() {
            for shown in [&mut kept, &mut fresh] {
                let page = &mut shown.page;
                let size = Size { width: 312., height: 200. };
                if tick != 0 {
                    let scroll = (0..shown.session.instances().len()).map(|i| page.element(i).unwrap())
                        .find(|&e| page.layout.n(e).kind == Kind::Scroll).unwrap();
                    page.follow_scroll(scroll, dy);
                }
                page.show(&mut shown.session, &mut FractionalLines, size).unwrap();
                page.scene_at(Stage::at(tick as f64), size, Grid { factor: 1.0, backing: density }, &mut shown.scene);
                assert!(shown.scene.is_complete());
            }
            println!("density {density} tick {tick} cmds {} ({}) rows {} visits {}", kept.scene.commands.len(), kept.scene.kept_commands(),kept.scene.replayed_rows, kept.scene.visited.len());
            assert_scenes_match(&kept.scene, &fresh.scene, &format!("grid {density} at {tick}"));
        }
    }
}
