#[test]
fn qa_replay_of_a_scrolling_list() {
    let _guard = exclusive();
    let mut seed = 0x2545_f491_u32;
    let mut next = move |most: u32| {
        seed ^= seed << 13;
        seed ^= seed >> 17;
        seed ^= seed << 5;
        seed % most
    };
    let case = std::env::var("LOOM_QA_LIST").unwrap();
    let out = std::path::PathBuf::from(std::env::var_os("RUNNER_TEMP").unwrap()).join("list-pixels");
    std::fs::create_dir_all(&out).unwrap();
    let source = |rows: &[(usize, f32, f32, u32)], offset: f32| -> Vec<Part> {
        let mut parts = list(rows, offset);
        match case.as_str() {
            "letters" => parts.retain(|p| !matches!(p, Part::Block(..))),
            "blocks" => parts.retain(|p| !matches!(p, Part::Text(..))),
            "no-emoji" => parts.retain(|p| !matches!(p, Part::Text(4, ..))),
            "solid" => for p in &mut parts { if let Part::Text(_, _, a, _) = p { *a = 1.; } },
            "whole-pixels" => for p in &mut parts { if let Part::Text(_, pt, _, _) = p { pt[1] = pt[1].round(); } },
            _ => {}
        }
        parts
    };
    for scale in [1., 1.25, 1.5, 2.] {
        let row = |next: &mut dyn FnMut(u32) -> u32| (next(WORDS.len() as u32) as usize, 8. + next(40) as f32 / 8., [1., 1., 1., 0.6][next(4) as usize], [0, 0, 0xff4040ff][next(3) as usize]);
        let mut rows: Vec<_> = (0..16).map(|_| row(&mut next)).collect();
        let mut down = -8.;
        PARTS.set(source(&rows, down));
        let mut stand = Stand::new(Content::Parts, scale);
        let (mut shown, prepared) = (Vec::new(), text::prepared_lines());
        for step in 0..60 {
            down += [0.25, 0.5, 1., 3.5, 7.1, -0.25, -1., -4., -6.7][next(9) as usize];
            if down < -20. {
                rows.remove(0);
                rows.push(row(&mut next));
                down += ROW;
            } else if down > 0. {
                rows.pop();
                rows.insert(0, row(&mut next));
                down -= ROW;
            }
            if step % 9 == 0 {
                let at = next(16) as usize;
                rows[at] = row(&mut next);
            }
            let parts = source(&rows, down);
            stand.change(&parts);
            shown.push((parts, stand.pixels()));
        }
        let lines = text::prepared_lines() - prepared;
        let mut bad = 0;
        let mut seen = 0;
        let mut delta = 0;
        let mut highest = 0;
        for (i,(parts, retained)) in shown.iter().enumerate() {
            PARTS.set(parts.clone());
            let frame = STAGED.get();
            stand.repaint();
            assert!(STAGED.get() > frame, "The redraw did not rebuild the page");
            let fresh = stand.pixels();
            let count = fresh.chunks_exact(4).zip(retained.chunks_exact(4)).filter(|(a,b)| a!=b).count();
            if i > 0 && fresh != shown[i-1].1 { seen += 1; }
            if count > 0 {
                bad += 1;
                delta += count;
                let biggest = fresh.iter().zip(retained).map(|(a, b)| a.abs_diff(*b)).max().unwrap();
                highest = highest.max(biggest);
                if bad < 3 { println!("QA-REPLAY {scale} step={i} count={count} max={biggest}"); }
            }
        }
        println!("QA-WARM {case} scale={scale} frames={} changed={seen} errors={bad} pixels={delta} max={highest}",shown.len());
        assert!(seen >= 45);
        drop(stand);
        let mut errors = 0;
        let mut differences = 0;
        for (step, (parts, pixels)) in shown.into_iter().enumerate() {
            let other = whole(&parts, scale);
            assert_eq!(pixels.len(), other.len());
            if pixels == other { continue; }
            let w = (120. * scale).round() as usize;
            let h = pixels.len() / 4 / w;
            let mut first = usize::MAX;
            let mut bounds = [w, h, 0, 0];
            let mut count = 0;
            let mut max = 0;
            for (at, (a, b)) in pixels.chunks_exact(4).zip(other.chunks_exact(4)).enumerate() {
                if a == b { continue; }
                first = first.min(at);
                count += 1;
                bounds = [bounds[0].min(at % w), bounds[1].min(at / w), bounds[2].max(at % w), bounds[3].max(at / w)];
                for (a, b) in a.iter().zip(b) { max = max.max(a.abs_diff(*b)); }
            }
            if errors < 4 {
                let again = whole(&parts, scale);
                let base = first * 4;
                println!("QA-DELTA {case} scale={scale} step={step} size={w}x{h} count={count} max={max} bounds={bounds:?} first={:?} ref={:?} stable={}", &pixels[base..base+4], &other[base..base+4], again == other);
                if errors == 0 && case == "stock" {
                    let meta: Vec<_> = parts.iter().filter_map(|p| if let Part::Text(word, point, opacity, ink) = p { Some((*word, *point, *opacity, *ink)) } else { None }).collect();
                    println!("QA-LINES {scale} {step} {meta:?}");
                    for (n, data) in [("shift", &pixels), ("whole", &other)] {
                        std::fs::write(out.join(format!("{case}-{scale}-{step}-{w}-{h}-{n}.rgba")), data).unwrap();
                    }
                }
            }
            errors += 1;
            differences += count;
        }
        println!("QA-SUM {case} scale={scale} errors={errors} differences={differences} prepared={lines}");
        
    }
}
