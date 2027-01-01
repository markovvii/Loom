from pathlib import Path
p=Path("rust/scene-3d/src/document/shaders/fills.rs")
s=p.read_text()
a="let (packed, quads) = pack_instances(instances, atlas, texture);"
b=a+'''
        eprintln!("TABLE {} req:{} ready:{} sel:{} uv:{:?}",shader.name,shader.textures[0].is_some(),pictures.shown[0].is_some(),texture.is_some(),&packed[8..12]);'''
assert s.count(a)==1
p.write_text(s.replace(a,b))
p=Path('rust/render/desktop_scenes.rs')
s=p.read_text()
a='return Ok(Some(app_picture(assets, asked, image, turn)));'
assert s.count(a)==1
p.write_text(s.replace(a,'''eprintln!("ASSET {} {:?}",asked.id,image);
                    '''+a))
p=Path("rust/render/window_shots/records.rs")
s=p.read_text()
start=s.index('fn a_shader_without_its_image_still_draws')
a=s.index('    assert_eq!',start)
p.write_text(s[:a]+r'''
    for name in ["missing","pair","missing-pair","unknown:test-003"] {
        for grid in [true,false] {
            let input = source.replace("missing", name);
            let input = if grid { input } else { input.replace(", \"grid\": [2, 1]", "") };
            let mut shown = Shown::trusted(&input, [16.,16.], 1., 0., Trust::App);
            let out = shown.shots(&[0.,0.1]);
            let found=shot(&input);
            eprintln!("MISSING {name} {grid} {:?} with-pair:{:?}",out.picture.get_pixel(4,4),found.picture.get_pixel(4,4));
        }
    }
'''+s[a:])
