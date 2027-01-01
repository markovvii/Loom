use loom_compiler::{Options, libraries::Libraries};
fn document(source: &str) -> Vec<u8> {
    loom_compiler::compile(source, &Options {
        trust: loom_compiler::Trust::App, prelude: None, libraries: &Libraries::standard(),
        resolver: None, source_id: None, lints: false, pixels: false,
    }).unwrap().document.encoded().unwrap()
}


fn main() {
    for b in document(include_str!("../../qa/tile.md")) { print!("{b:02x}"); }
    println!();
}
