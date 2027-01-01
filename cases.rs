
    #[test]
    fn exact_list_of_shader_commands_for_9047() {
        use std::{io::Write, fs::File};
        let mut f = File::create(std::env::var("LOOM_WRITE_COMMANDS").unwrap()).unwrap();
        let mut total=0;
        let mut keep = |s: &SceneShader, fill: bool| {
            for scale in [1., 1.25, 1.5, 2., 3.] {
                let output = list(s, fill, [107.5, 34.], scale).unwrap();
                let words = metal::words(output.commands());
                f.write_all(&(words.len() as u64).to_le_bytes()).unwrap();
                for w in words {f.write_all(&w.to_le_bytes()).unwrap();}
                f.write_all(&(output.bytes().len() as u64).to_le_bytes()).unwrap();
                f.write_all(output.bytes()).unwrap();
                total+=1;
            }
        };
        let mut s=scene("blob");
        for i in 0..=8 {
            for scale in [0.25, 0.5, 1.] {
                for radius in [0., 0.001, 3.5, 49.5, 180.] {
                    s.passes=(0..i).map(|p| {
                        if p%2==1 { step(Some("bevel"), None, scale) } else {
                            let mut b=soft(radius,scale);b.flags=7;b.within=[2.,4.,53.,32.];step(None,Some(b),scale)
                        }
                    }).collect();
                    s.arguments[0]=[radius, -0.5, scale, i as f32];
                    s.blurs=vec![];
                    keep(&s, true);
                    keep(&s, false);
                    s.blurs=vec![soft(radius,scale)];
                    keep(&s, true);
                }
            }
        }
        let mut scatter=scene("scatter");
        scatter.starts = vec![50.,25.,2.,0.];
        keep(&scatter,false);
        for n in [0,1,2,7,128,512,1024,16_384] {
            let mut s=scene("quad");
            s.instances=Some((0..n).map(|i|ShaderInstance{
                values:[i as f32,13.,8.,9.,1.4,-129.,i as f32 / 15.,0.,1.,2.,3.],
                key:None, cell:i as u16, glyph:None
            }).collect::<Vec<_>>().into());
            keep(&s,true);
            s.passes=vec![step(None,Some(soft(3.,1.)),1.)];
            keep(&s,true);
        }
        assert_eq!(total,2110);
        println!("verified {total} draw lists");
    }
