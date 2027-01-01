use loom_compiler::{Options, Trust, libraries::Libraries};
fn main() {
    let source = r#"
state rows = range(40)
state pieces = range(2)
state selected = -1
on select(id) { selected = id }
ScrollView {
    VStack(spacing: 0) {
        for row in rows key row {
            if row >= 0 {
                if row < 40 {
                    ZStack {
                        Rect().fill(row == selected ? "red" : "accent")
                        for piece in pieces key piece {
                            if piece == 0 { @CHILD@ }
                            else { Rect().fill(.blue).frame(width: 5, height: 5) }
                        }
                        if row == selected { Rect().fill(.blue).frame(width: 26, height: 7) }
                    }.frame(width: 258, height: 42)
                }
            }
        }
    }
}.fillWidth().fillHeight()
"#;
    let cases = [
        ("long", r#"Text("row \(row) abcdefghijklmnopqrstuvwxyz abcdefghijklmnopqrstuvwxyz")"#),
        ("mask", r##"Rect().gradient(colors: [.red, .blue], angle: 60).frame(width: 220, height: 32).mask { Rect().fill("#ffffff").frame(width: 174, height: 24) }"##),
        ("turn", r#"HStack { Text("child \(row) turns") }.rotation(row == selected ? -22 : 17)"#),
        ("motion", r#"HStack { Text("child \(row) moves") }.rotation(20).keyframes(rotation: [0, 90], duration: 0.5, repeat: true, autoreverse: true)"#),
    ];
    let folder = std::path::PathBuf::from(std::env::var("QA_CASES").unwrap());
    for (name, child) in cases {
        let doc = source.replace("@CHILD@",child);
        let compile = loom_compiler::compile(&doc, &Options {
            trust: Trust::App, prelude: None, libraries: &Libraries::standard(),
            resolver: None, source_id: None, lints: false, pixels: false,
        }).unwrap().document.encoded().unwrap();
        println!("fixture {name} {} bytes",compile.len());
        std::fs::write(folder.join(name),compile).unwrap();
    }
}
