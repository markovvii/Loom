    #[test]
    fn a_local_read_and_the_system_offer_share_the_image() {
        let h = Harness::new();
        assert!(h.board.write_files_and_png(Vec::new(), Some(b"first".as_slice().into())));
        h.settle();
        let Owner::App(snapshot) = locked(&h.board.state).owner.clone() else { panic!() };
        let offered = locked(&h.clipboard.state).offers.last().unwrap()[0].1.clone();
        assert!(std::ptr::eq(&snapshot.data[PNG][..], &offered[..]));

        assert!(h.board.set_data(Some(b"second".as_slice().into()), PNG));
        h.settle();
        assert_eq!(h.board.read_data(PNG).as_deref(), Some(b"second".as_slice()));
        assert_eq!(h.clipboard.text("image/png").as_deref(), Some("second"));

        h.clipboard.copy_elsewhere(vec![("image/png", b"theirs".to_vec())]);
        assert_eq!(h.board.read_data(PNG).as_deref(), Some(b"theirs".as_slice()));
        assert_eq!(locked(&h.clipboard.state).last_limit, 1 << 28);
        drop(snapshot);
        drop(h);
        assert_eq!(&offered[..], b"first");
    }

