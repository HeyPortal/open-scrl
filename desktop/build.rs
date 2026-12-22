use std::{env, fs, path::Path, process::Command};

fn watch(dir: &Path) {
    println!("cargo:rerun-if-changed={}", dir.display());
    for entry in fs::read_dir(dir).unwrap() {
        let path = entry.unwrap().path();
        if path.is_dir() {
            watch(&path);
        } else {
            println!("cargo:rerun-if-changed={}", path.display());
        }
    }
}

fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    if env::var("CARGO_CFG_TARGET_OS").unwrap() != "macos" {
        return;
    }
    let out = env::var("OUT_DIR").unwrap();
    for dir in [
        "native",
        "../macos/OpenSCRL/App",
        "../macos/OpenSCRL/Document",
        "../macos/OpenSCRL/Editor/Sidebar",
        "../macos/OpenSCRL/Export",
        "../macos/OpenSCRL/Model",
        "../macos/OpenSCRL/Rendering",
    ] {
        watch(Path::new(dir));
    }
    let arch = match env::var("CARGO_CFG_TARGET_ARCH").unwrap().as_str() {
        "aarch64" => "arm64".to_owned(),
        other => other.to_owned(),
    };
    let status = Command::new("bash")
        .args(["native/build.sh", &out, &arch])
        .status()
        .unwrap();
    assert!(status.success());
    let profile = Path::new(&out)
        .ancestors()
        .find(|p| p.ends_with("build"))
        .unwrap()
        .parent()
        .unwrap();
    let native = profile.join("native");
    fs::create_dir_all(&native).unwrap();
    for name in ["libStudioNative.dylib", "default.metallib"] {
        fs::copy(Path::new(&out).join(name), native.join(name)).unwrap();
    }
    // The renderer looks for its shaders beside the executable.
    fs::copy(
        Path::new(&out).join("default.metallib"),
        profile.join("default.metallib"),
    )
    .unwrap();
    println!("cargo:rustc-link-search=native={out}");
    println!("cargo:rustc-link-lib=dylib=StudioNative");
    // The app bundle, `cargo run`, and test binaries, which Cargo keeps four folders down.
    for path in ["../Frameworks", "native", "../native", "../../../../native"] {
        println!("cargo:rustc-link-arg=-Wl,-rpath,@executable_path/{path}");
    }
}
