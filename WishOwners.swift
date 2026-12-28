#if os(Linux) || os(Windows)
extension RustHostedPageTests {
    func testQAFieldWishOwners() throws {
        for callback in [false, true] {
            for keys in [false, true] {
                for before in [false, true] {
                    Screen.rustKeys = keys
                    let page = """
                    state a = "old"
                    state b = "two"
                    state taps = 0
                    VStack(spacing: 0) {
                        TextField("First", text: $a).frame(width: 240, height: 30).id("alpha")\(callback ? ".onTap { taps = taps + 1 }" : "")
                        TextField("Second", text: $b).frame(width: 240, height: 30).id("beta")
                    }
                    """
                    let window = TestRenderWindow(), screen = try open(page, size)
                    window.screen = screen
                    let tag = "callback=\(callback) keys=\(keys) before=\(before)"
                    if before { window.perform { screen.wantFocus("alpha", selectAll: true) } }
                    _ = try captureData(size, frame: { scale in window.perform { screen.frame(self.size, scale: scale, time: 0) } },
                      step: { step in
                        window.perform {
                            print("field-wish \(tag) step=\(step) drawing=\(screen.drawsRustPage) owns=\(Screen.rustTypist === screen) edit=\(screen.editing) a=\(screen.runtime.value(of: "a")?.text ?? "") b=\(screen.runtime.value(of: "b")?.text ?? "")")
                            if step == 0 && !before { screen.wantFocus("alpha", selectAll: true) }
                            if step == 2 {
                                XCTAssertTrue(screen.editing, tag)
                                if !before || callback || !keys {
                                    XCTAssertEqual(Screen.rustTypist === screen, keys && !callback, tag)
                                    XCTAssertEqual(screen.drawsRustPage, keys && !callback, tag)
                                }
                                screen.edit(0, session: 0, range: nil, text: "z", selected: nil)
                            }
                            if step == 4 {
                                XCTAssertEqual(screen.runtime.value(of: "a")?.text, "z", tag)
                                screen.wantFocus("beta", selectAll: true)
                            }
                            if step == 6 { screen.edit(0, session: 0, range: nil, text: "r", selected: nil) }
                            if step == 8 {
                                XCTAssertEqual(screen.runtime.value(of: "a")?.text, "z", tag)
                                XCTAssertEqual(screen.runtime.value(of: "b")?.text, "r", tag)
                                screen.unfocus()
                            }
                            return step < 9
                        }
                    })
                }
            }
        }
    }
}
#endif
