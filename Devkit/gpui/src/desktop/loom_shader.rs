#[cfg(test)]
mod tests {
    use std::path::Path;

    #[test]
    fn generated_wgsl_validates() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../Tests/Fixtures/shader-language");
        let mut checked = 0;
        for entry in std::fs::read_dir(&dir).unwrap() {
            let path = entry.unwrap().path();
            if path.extension().and_then(|e| e.to_str()) != Some("wgsl") {
                continue;
            }
            let source = std::fs::read_to_string(&path).unwrap();
            let module = naga::front::wgsl::parse_str(&source)
                .unwrap_or_else(|error| panic!("{}: {}", path.display(), error.emit_to_string(&source)));
            naga::valid::Validator::new(naga::valid::ValidationFlags::all(), naga::valid::Capabilities::empty())
                .validate(&module)
                .unwrap_or_else(|error| panic!("{}: {}", path.display(), error.emit_to_string(&source)));
            assert!(module.entry_points.iter().any(|point| matches!(point.name.as_str(), "loom_fragment" | "loom_place")), "{}", path.display());
            checked += 1;
        }
        assert!(checked >= 15, "{checked}");
    }
}
