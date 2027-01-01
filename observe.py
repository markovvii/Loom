from pathlib import Path
import subprocess as sp
path=Path("rust/render/window_shots/records.rs")
old=path.read_text()
it=old[old.index("#[test]\nfn grid_cells_sample_their_own_region"):old.index("#[test]\nfn a_shader_without_its_image_still_draws")]
head=it[:it.index("    for scale")]
assert head.count('MetalView(')==1 and head.count('LOOM_INSTANCE(')==1
# One additional temporary observer. No existing test or assertion is modified.
observation=head.replace("fn grid_cells_sample_their_own_region()", "fn observe_grid_records_and_verify_the_plain_bitmap()")+r'''
    let no_grid = |view: &str| view.replace("\"grid\": [2, 1], ", "").replace("instance.cellRect.z != 0.5", "instance.cellRect.z != 1.0");
    let plain = no_grid(source);
    let own_plain = no_grid(&custom);
    let control = r##"HStack(spacing: 0) {
        Rect().fill("#ff0000").frame(width: 4, height: 16)
        Rect().fill("#0000ff").frame(width: 4, height: 16)
        Rect().fill("#ff0000").frame(width: 4, height: 16)
        Rect().fill("#0000ff").frame(width: 4, height: 16)
    }"##;
    let mut matched = Vec::new();
    for scale in [1., 2.] {
        let grid = trusted(reference, scale, Trust::App);
        let full = trusted(control, scale, Trust::App);
        assert_ne!(grid, full);
        for (case, input, expected) in [
            ("atlas/2x1", source, &grid),
            ("tiles/2x1", custom.as_str(), &grid),
            ("atlas/plain", plain.as_str(), &full),
            ("tiles/plain", own_plain.as_str(), &full),
        ] {
            let pictures = Pictures::new().bitmap("pair", [2, 1], 1., |x, _| if x == 0 { [255, 0, 0, 255] } else { [0, 0, 255, 255] });
            pictures.show();
            let mut shown = Shown::trusted(input, [16.; 2], scale, 0., Trust::App);
            let actual = shown.shots(&[0., 0.1]);
            let snapshot = shown.page.snapshot().unwrap();
            let shaders = snapshot.display.drawing().map(|drawing| drawing.shaders.iter().map(|s| (s.name.to_string(), s.textures[0].is_some(), s.instances.as_ref().map(|a| a.len()))).collect::<Vec<_>>());
            let wrong = actual.picture.pixels().zip(expected.picture.pixels()).filter(|(p, q)| p != q).count();
            let sample = |s: &Shot| [1., 6., 9., 14.].map(|x| s.picture.get_pixel((x * scale) as u32, (8. * scale) as u32).0);
            eprintln!("OBSERVE {case} {scale}x shader/input0/records={shaders:?} actual={:?} expected={:?} wrong={wrong}/{}x{} max={}",sample(&actual), sample(expected),actual.picture.width(),actual.picture.height(),actual.differs(expected));
            if case.ends_with("/plain") { matched.push(&actual == expected); }
        }
    }
    assert_eq!(matched, vec![true; 4]);
}
'''
path.write_text(old+observation)
assert sp.check_output(["git","diff","--name-only","HEAD"],text=True).splitlines()==[str(path)]
sp.run(["git","diff","--check","HEAD"],check=True)
