use std::env;
use std::path::{Path, PathBuf};
use std::process::Command;

fn main() {
    println!("cargo:rerun-if-changed=assets/maclink.rc");
    println!("cargo:rerun-if-changed=assets/uninstall.rc");
    println!("cargo:rerun-if-changed=assets/app.manifest");
    println!("cargo:rerun-if-changed=assets/MacLink.ico");

    if env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("windows") {
        return;
    }

    let manifest_dir = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap());
    let assets_dir = manifest_dir.join("assets");
    let out_dir = PathBuf::from(env::var("OUT_DIR").unwrap());
    let target_env = env::var("CARGO_CFG_TARGET_ENV").unwrap_or_default();

    compile_resource(
        &assets_dir,
        &out_dir,
        "maclink.rc",
        "MacLink",
        &target_env,
    );
    compile_resource(
        &assets_dir,
        &out_dir,
        "uninstall.rc",
        "uninstall",
        &target_env,
    );
}

fn compile_resource(assets_dir: &Path, out_dir: &Path, rc_file: &str, bin_name: &str, target_env: &str) {
    let rc_path = assets_dir.join(rc_file);
    if target_env == "gnu" {
        let obj = out_dir.join(format!("{bin_name}_res.o"));
        let windres = find_windres().unwrap_or_else(|| {
            panic!("windres not found for compiling {}", rc_path.display());
        });
        let status = Command::new(&windres)
            .arg("--include-dir")
            .arg(assets_dir)
            .arg("-i")
            .arg(&rc_path)
            .arg("-O")
            .arg("coff")
            .arg("-o")
            .arg(&obj)
            .status()
            .unwrap_or_else(|e| panic!("failed to run {windres}: {e}"));
        assert!(status.success(), "{windres} failed for {rc_file}");
        println!("cargo:rustc-link-arg-bin={bin_name}={}", obj.display());
    }
}

fn find_windres() -> Option<String> {
    for candidate in ["x86_64-w64-mingw32-windres", "windres"] {
        if Command::new(candidate)
            .arg("--version")
            .output()
            .map(|o| o.status.success())
            .unwrap_or(false)
        {
            return Some(candidate.to_string());
        }
    }
    None
}
