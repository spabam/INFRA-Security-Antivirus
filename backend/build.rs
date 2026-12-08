// Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com
// Embeds the product and backend versions from INFRA-AV/VERSION. The program
// reports the release of its version.json at run time (src/version.rs); the
// compiled version is only its fallback. The container image builds with
// VANTAGE_VERSION_PLACEHOLDER=1 and without VERSION: it compiles the
// placeholder 0.0.0-image, so a release that changes no source does not compile
// the backend again, and the version layer of containers/Dockerfile installs
// version.json.
use std::{collections::BTreeMap, env, fs, path::PathBuf};

const PLACEHOLDER: &str = "0.0.0-image";

fn main() {
    println!("cargo:rerun-if-env-changed=VANTAGE_VERSION_PLACEHOLDER");
    if env::var_os("VANTAGE_VERSION_PLACEHOLDER").is_some_and(|value| value == "1") {
        write(&format!(
            "pub const VERSION: &str = {PLACEHOLDER:?};\npub const BACKEND_VERSION: &str = {PLACEHOLDER:?};\n"
        ));
        return;
    }
    println!("cargo:rerun-if-changed=../VERSION");
    let source = fs::read_to_string("../VERSION")
        .expect("INFRA-AV/VERSION is required in the source bundle");
    let rows: BTreeMap<_, _> = source
        .lines()
        .filter(|line| !line.trim().is_empty() && !line.trim().starts_with('#'))
        .map(|line| {
            let fields: Vec<_> = line.split_whitespace().collect();
            assert_eq!(fields.len(), 2, "invalid VERSION row");
            (fields[0], fields[1])
        })
        .collect();
    let version = |name| {
        let value = rows
            .get(name)
            .expect("required VERSION component is missing");
        let parts: Vec<_> = value.split('.').collect();
        assert!(
            parts.len() == 3
                && parts[0] == "10"
                && parts[1].parse::<u64>().is_ok()
                && parts[2].len() == 12
                && parts[2].bytes().all(|b| b.is_ascii_digit()),
            "invalid product version"
        );
        *value
    };
    write(&format!(
        "pub const VERSION: &str = {:?};\npub const BACKEND_VERSION: &str = {:?};\n",
        version("infra-av"),
        version("backend")
    ));
}

fn write(output: &str) {
    fs::write(
        PathBuf::from(env::var_os("OUT_DIR").unwrap()).join("product-version.rs"),
        output,
    )
    .unwrap();
}
