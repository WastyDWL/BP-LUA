use std::{
    env, fs,
    path::{Path, PathBuf},
    process::Command,
};
fn walk(base: &Path, current: &Path, group: &str, out: &mut String) {
    let mut entries: Vec<_> = fs::read_dir(current)
        .unwrap()
        .map(|x| x.unwrap().path())
        .collect();
    entries.sort();
    for p in entries {
        if p.is_dir() {
            walk(base, &p, group, out);
        } else {
            let rel = p
                .strip_prefix(base)
                .unwrap()
                .to_string_lossy()
                .replace('\\', "/");
            assert!(
                rel == "dinput.dll"
                    || rel.starts_with("plugins/bp-lua/")
                    || rel == "plugins/bp-lua.asi"
                    || rel == "plugins/bp-lua-sandbox.exe"
                    || rel == "plugins/sandbox_ui.lua",
                "Unexpected payload: {}",
                rel
            );
            assert!(!rel.contains("..") && !rel.contains("/save/") && !rel.ends_with(".log"));
            out.push_str(&format!(
                "Entry {{ group: {:?}, path: {:?}, data: include_bytes!({:?}) }},\n",
                group,
                rel,
                p.canonicalize().unwrap().to_string_lossy()
            ));
            println!("cargo:rerun-if-changed={}", p.display());
        }
    }
}
fn main() {
    let root = PathBuf::from(env::var_os("CARGO_MANIFEST_DIR").unwrap());
    let payload = env::var_os("BP_SETUP_PAYLOAD")
        .map(PathBuf::from)
        .unwrap_or(root.join("payload"));
    println!("cargo:rerun-if-env-changed=BP_SETUP_PAYLOAD");
    let mut contents = String::from("pub static FILES: &[Entry] = &[\n");
    for group in [
        "core",
        "gta_hud",
        "modern_ui",
        "gunplay",
        "ragdoll",
        "carjack",
        "car_thief",
    ] {
        let p = payload.join(group);
        assert!(
            p.is_dir(),
            "Missing payload {}. Run tools/prepare_setup_payload.py first.",
            p.display()
        );
        walk(&p, &p, group, &mut contents);
    }
    contents.push_str("];\n");
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    fs::write(out.join("payload.rs"), contents).unwrap();
    println!("cargo:rerun-if-changed=assets/setup.rc");
    println!("cargo:rerun-if-changed=assets/setup.manifest");
    println!("cargo:rerun-if-changed=assets/bp-lua.ico");
    if env::var("TARGET").unwrap().ends_with("windows-msvc") {
        let res = out.join("setup.res");
        let result = Command::new("rc.exe")
            .current_dir(root.join("assets"))
            .arg("/nologo")
            .arg("/fo")
            .arg(&res)
            .arg("setup.rc")
            .status()
            .expect("Run from the MSVC x86 tools command prompt");
        assert!(result.success());
        println!("cargo:rustc-link-arg-bins={}", res.display());
    }
}
