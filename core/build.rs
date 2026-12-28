use std::path::PathBuf;

fn main() {
    let home = std::env::var("HOME").unwrap();
    let inc = PathBuf::from(&home).join(".local/include");
    let lib = PathBuf::from(&home).join(".local/lib");

    cc::Build::new()
        .file("csrc/shim.c")
        .include(&inc)
        .flag("-arch")
        .flag("arm64")
        .flag("-mmacosx-version-min=12.0")
        .compile("ebshim");

    println!("cargo:rustc-link-search=native={}", lib.display());
    println!("cargo:rustc-link-lib=static=eb");
    println!("cargo:rustc-link-lib=z");
    println!("cargo:rustc-link-lib=iconv");
    println!("cargo:rustc-link-lib=resolv");
    println!("cargo:rerun-if-changed=csrc/shim.c");
}
