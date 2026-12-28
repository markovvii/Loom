    #[test]
    fn drag_dispatch_time() {
        use Input::{Int, List, Null, Bool};
        let run = std::env::var("TIMING_LABEL").unwrap_or_default();
        for (scenario, held, extra) in [("hover",false,0), ("drag",true,0), ("long",true,32768)] {
            let code = format!("state word = \"alpha beta{}\"\nTextField(\"Word\", text: $word).frame(width: 200, height: 50)", "a".repeat(extra));
            let id = open(&code);
            if held { press_word(id) }
            let packet = |x| {
                let surface = [200, 100, 1, 1, 1, 0, 1, 1].map(Int);
                let motion = [Int(6), Int(x), Int(25), Int(3)];
                let hover = [Int(2),Int(x),Int(25),Null,Bool(false)];
                let cursor = [Int(20),Int(x),Int(25),Bool(true)];
                let drag_events = [List(&motion)];
                let hover_events = [List(&hover), List(&cursor)];
                let events: &[Input<'_>] = if held { &drag_events } else { &hover_events };
                let wire = [List(&surface), List(&[]), List(&[Int(0);3]), List(events)];
                [b"LPI1",&written(&wire)[..]].concat()
            };
            let pair = [packet(20),packet(30)];
            let n = 2048usize;
            let mut proof = 0usize;
            let mut batches = Vec::new();
            for batch in 0..10 {
                let start = std::time::Instant::now();
                for i in 0..n {
                    let ans = dispatch(id, Some(std::hint::black_box(&pair[i&1])));
                    assert_eq!(ans.state, crate::DONE);
                    let size = find::<Vec<u8>>(ans.id).unwrap().len();
                    if batch != 0 { proof += size; }
                    assert!(crate::free(ans.id));
                }
                let elapsed = start.elapsed().as_nanos() as usize / n;
                if batch != 0 { batches.push(elapsed) }
            }
            batches.sort_unstable();
            println!("XDND-NS {run} {scenario} {} {proof}", batches[4]);
            assert!(crate::free(id));
        }
    }
