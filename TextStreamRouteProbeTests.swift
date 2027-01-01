
    func testReleaseMorph() throws {
        for (name, one, two, width, n) in [
            ("clock", "12:04", "12:05", 110, 150),
            ("sentence", "Hello wrold, see you at five", "Hello world, see you at six or a little after that", 220, 60),
            ("wrapped", "Мы встретились в Москве в июле. Сегодня очень тепло. До встречи завтра!",
             "Мы встретились в Минске осенью. Сегодня холодно. До встречи в пятницу!", 190, 36)
        ] {
            let root = try view(one, width: width)
            let l = try layer(root)
            let a = try XCTUnwrap(l.media?.shown?.side)
            root.runtime.set("t", .string(two))
            root.updateNow()
            let b = try XCTUnwrap(l.media?.shown?.side)
            let expected = try XCTUnwrap(l.morph)
            let atlas = try XCTUnwrap(expected.drawn?.atlas)
            l.endMorph()
            let data = try XCTUnwrap(pixels(l.layer))
            XCTAssertTrue(data.contains { $0 != 0 })
            print("SIGNATURE", name, expected.counts.moved, expected.counts.removed, expected.counts.inserted, expected.counts.lines,
                  expected.total.bitPattern, atlas.glyphs.count, data.count, SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
            for cached in [false, true] {
                var drawn: TextMorph.Drawn?
                for round in 0...6 {
                    var checksum = 0
                    let start = DispatchTime.now().uptimeNanoseconds
                    for i in 0 ..< n {
                        try autoreleasepool {
                            let old = i.isMultiple(of: 2) ? a : b
                            let new = i.isMultiple(of: 2) ? b : a
                            let result = TextMorph.make(from: old, to: new, shift: .zero, scale: 2, space: LoomRasterSpace.sRGB,
                                                        curve: nil, drawn: cached ? drawn : nil)
                            let morph = try XCTUnwrap(result)
                            checksum += morph.counts.moved + morph.counts.inserted + morph.counts.removed + (morph.container.sublayers?.count ?? 0)
                            drawn = cached ? morph.drawn : nil
                        }
                    }
                    let ns = DispatchTime.now().uptimeNanoseconds - start
                    XCTAssertGreaterThan(checksum, 0)
                    print("DURATION", name, cached ? "reuse" : "fresh", round, n, checksum, ns)
                    CATransaction.flush()
                }
            }
        }
    }
}
