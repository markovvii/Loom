fn main() {
    println!("cargo:rerun-if-changed=src");
    if std::env::var("CARGO_CFG_TARGET_OS").is_ok_and(|os| os == "linux") {
        println!("cargo:rustc-link-lib=m");
    }
    for name in ["paths", "effects"] {
        println!("cargo:rustc-check-cfg=cfg(has_{name})");
        if std::path::Path::new(&format!("src/{name}.rs")).exists() {
            println!("cargo:rustc-cfg=has_{name}");
        }
    }
}
