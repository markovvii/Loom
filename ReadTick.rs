    #[test]
    fn a_reader_reads_the_same_button_again_after_a_tick() {
        use Input::{Bool, Int, List, Null, Text};
        let id = hosted(r#"
            state tick = 0
            state count = 0
            VStack(spacing: 0) {
                for control in ["Volume"] key control {
                    Rect().frame(width: 100, height: 20).accessibility(control, role: "button").onTap { count += 1 }
                }
                Text("\(tick)")
                Text("\(count)")
            }
        "#);
        let revisions = || crate::with_page_snapshot(id, |s| (s.revision, s.session.revision())).unwrap();
        let draw = |now| requested(id, &[Text("render"), List(&[Int(200), Int(100), Input::Double(now), Int(1), Int(1), Int(0), Null, Int(1)]), List(&[])]);
        draw(0.);
        let rows = told(id, false).unwrap();
        let (revision, session) = revisions();
        assert_eq!(rows[0][12], format!("{:?}", Text("Volume")));
        let identity = rows[0][0].strip_prefix("Int(").unwrap().strip_suffix(')').unwrap().parse().unwrap();
        let data = written(&[Int(identity), Bool(false), Int(0), Null, Text(""), Int(0), Int(0), Int(200), Int(100), Int(1)]);
        let packet = [b"LPI1", data.as_slice()].concat();
        let press = || accessibility_action(id, revision, 0, 14, Some(&packet));

        requested(id, &[Text("send"), Int(1), List(&[Int(0), Int(0), Int(1)])]);
        let pending = revisions();
        draw(1.);
        let (current, changed) = revisions();
        println!("Initial {revision}/{session}, sent {pending:?}, drawn {current}/{changed}, tick={}", slot(id,0));
        assert_ne!(revision, current);
        assert_ne!(session, changed);
        let first = press();
        let after_first = slot(id, 1);
        let now = told(id, false).unwrap();
        assert_eq!(now[0], rows[0]);
        assert_ne!(now[1][12], rows[1][12]);
        let second = accessibility_action(id, revisions().0, 0, 14, Some(&packet));
        let count = slot(id, 1);
        println!("After neighboring update, same button: held {} / {} count {}, refreshed {} / {} count {}", first.state, first.reason, after_first, second.state, second.reason, count);
        for answer in [&first, &second] {
            if answer.state == crate::DONE { assert!(crate::free(answer.id)); }
        }
        assert!(crate::free(id));
        assert_eq!(first.state, crate::REFUSED);
        assert_eq!(first.reason, super::super::Reason::Stale as u32);
        assert_eq!(after_first, "0");
        assert_eq!(second.state, crate::DONE);
        assert_eq!(count, "1");
    }
