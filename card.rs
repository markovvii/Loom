
#[test]
fn show_the_eight_regions_of_a_sheet() {
    fn pixel(x: u32, y: u32) -> [u8; 4] {
        let n = (4*(y/32) + x/32) as i32;
        let [r,g,b] = [[38,166,224],[73,96,208],[242,148,46],[42,180,156],
                       [224,71,130],[148,83,213],[56,167,84],[230,83,67]][n as usize];
        let (u,v) = ((x%32) as i32, (y%32) as i32);
        if (2*u-31).pow(2)+(2*v-31).pow(2)>26*26 { return [240,244,249,255] }
        let dots = [(16,16),(12,16),(20,16),(12,12),(20,20),(12,20),(20,12),(16,12),(16,20)];
        let arrangement: &[usize] = match n {
            0 => &[0], 1 => &[1,2], 2 => &[3,0,4], 3 => &[3,4,5,6],
            4 => &[0,3,4,5,6], 5 => &[1,2,3,4,5,6], 6 => &[0,1,2,3,4,5,6], _ => &[1,2,3,4,5,6,7,8]
        };
        if arrangement.iter().any(|&i| (u-dots[i].0).pow(2)+(v-dots[i].1).pow(2)<=2) {
            return [255;4];
        }
        [r,g,b,255]
    }
    let out = std::path::PathBuf::from(std::env::var("LOOM_RENDER_OUT").unwrap());
    std::fs::create_dir_all(&out).unwrap();
    let pictures = Pictures::new().bitmap("sheet", [128,64], 1., pixel);
    pictures.show();
    let code = r#"shader tiles """
        LOOM_INSTANCE(tiles) {
            return inputs.sample0(instance.cellUV) * half(instance.opacity);
        }
        """
    "#;
    for order in [[0,1,2,3,4,5,6,7], [5,3,9,7,10,6,4,0]] {
        let name=if order[0]==0 {"all"} else {"mixed"};
        let rows=order.iter().enumerate().map(|(i,j)|format!(
             r#"["x": {}, "y": {}, "width": 48, "height": 48, "cell": {j}]"#, 24+i%4*48, 24+i/4*48
        )).collect::<Vec<_>>().join(", ");
        let shape=format!(r#"MetalView("atlas", instances: [{rows}],
            textures: [["asset": "sheet", "grid": [4,2], "filter": "nearest"]]).frame(width: 192, height: 96)"#);
        for scale in [1., 1.5, 2.] {
            for (base,source) in [("atlas",shape.clone()), ("tiles",format!("{code}\n{}",shape.replace("atlas","tiles"))),("whole",shape.replace("\"grid\": [4,2], ",""))] {
                let shot=Shown::trusted(&source,[192.,96.],scale,0.,Trust::App).shots(&[0.,0.1]);
                let p=shot.picture;
                p.save(out.join(format!("{base}-{name}-{scale}.png"))).unwrap();
                let side=(48.*scale) as u32;
                assert_eq!(p.dimensions(),(side*4,side*2));
                let mut wrong=0;
                for (i,&j) in order.iter().enumerate() {
                    let x=i as u32%4*side; let y=i as u32/4*side;
                    let want=pixel(j%4*32+16,(j/4%2)*32+8);
                    let got=p.get_pixel(x+side/2,y+side/4).0;
                    if want!=got { wrong+=1; }
                }
                eprintln!("Sheet {base} {name} {scale}x wrong cells {wrong}");
                if std::env::var("CHECK_CELLS").is_ok() && base!="whole" { assert_eq!(wrong,0); }
            }
        }
    }
}
