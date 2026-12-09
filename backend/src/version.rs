// Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com
//! The release this program reports: `--version`, `/api/health`,
//! `/api/capabilities` and the health action.
//!
//! The release is read at run time from a version manifest (`version.json`):
//! `$INFRA_AV_VERSION_FILE`, by default `/usr/local/share/infra-av/version.json`,
//! which the version layer of containers/Dockerfile installs on every build. So
//! the image does not compile the release in, and a release that changes no
//! source reuses it (scripts/vantage-image.sh) instead of compiling the backend
//! again.
//!
//! Only when the file does not exist does the program report the version
//! build.rs compiled in: the release of VERSION for host builds, the
//! placeholder `0.0.0-image` for the image build (`VANTAGE_VERSION_PLACEHOLDER=1`,
//! which does not read VERSION).

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::LazyLock;

use serde::Deserialize;

mod compiled {
    include!(concat!(env!("OUT_DIR"), "/product-version.rs"));
}

pub const DEFAULT_FILE: &str = "/usr/local/share/infra-av/version.json";
pub const FILE_VARIABLE: &str = "INFRA_AV_VERSION_FILE";

/// The product version and the backend component.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Release {
    pub version: String,
    pub backend: String,
}

#[derive(Deserialize)]
struct Manifest {
    version: String,
    #[serde(default)]
    components: BTreeMap<String, String>,
}

fn valid(value: &str) -> bool {
    !value.is_empty()
        && value
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || ".-+".contains(c))
}

impl Release {
    /// The version build.rs compiled in.
    pub fn compiled() -> Release {
        Release {
            version: compiled::VERSION.to_string(),
            backend: compiled::BACKEND_VERSION.to_string(),
        }
    }

    /// A `version.json` manifest (`{"version": ..., "components": {"backend": ...}}`).
    pub fn parse(text: &str) -> Result<Release, String> {
        let manifest: Manifest = serde_json::from_str(text)
            .map_err(|error| format!("not a version manifest: {error}"))?;
        let backend = manifest
            .components
            .get("backend")
            .cloned()
            .unwrap_or_else(|| manifest.version.clone());
        for value in [&manifest.version, &backend] {
            if !valid(value) {
                return Err(format!("invalid version {value:?}"));
            }
        }
        Ok(Release {
            version: manifest.version,
            backend,
        })
    }

    /// The release of `file`; the compiled one only when the file does not exist.
    /// A file that exists but cannot be read is reported and also falls back.
    pub fn load(file: &Path) -> Release {
        match std::fs::read_to_string(file) {
            Ok(text) => Release::parse(&text).unwrap_or_else(|error| {
                eprintln!(
                    "infra-av-backend: {}: {error}; reporting the compiled version",
                    file.display()
                );
                Release::compiled()
            }),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Release::compiled(),
            Err(error) => {
                eprintln!(
                    "infra-av-backend: cannot read {}: {error}; reporting the compiled version",
                    file.display()
                );
                Release::compiled()
            }
        }
    }
}

/// `$INFRA_AV_VERSION_FILE`, or the file the image installs.
pub fn file() -> PathBuf {
    std::env::var_os(FILE_VARIABLE)
        .filter(|value| !value.is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(DEFAULT_FILE))
}

static CURRENT: LazyLock<Release> = LazyLock::new(|| Release::load(&file()));

/// The product version (`infra-av` component).
pub fn version() -> &'static str {
    &CURRENT.version
}

pub fn backend_version() -> &'static str {
    &CURRENT.backend
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temporary(name: &str) -> PathBuf {
        let folder =
            // nosemgrep: rust.lang.security.temp-dir -- test fixture folder with a unique name under the system temp dir, not a security decision
            std::env::temp_dir().join(format!("infra-av-version-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&folder);
        std::fs::create_dir_all(&folder).unwrap();
        folder
    }

    #[test]
    fn the_release_is_read_from_the_version_file() {
        let folder = temporary("read");
        let file = folder.join("version.json");
        std::fs::write(
            &file,
            r#"{"format": 1, "product": "INFRA-AV", "version": "10.12.203001010000",
                "components": {"infra-av": "10.12.203001010000", "backend": "10.6.203001010000"}}"#,
        )
        .unwrap();
        assert_eq!(
            Release::load(&file),
            Release {
                version: "10.12.203001010000".into(),
                backend: "10.6.203001010000".into()
            }
        );
        let _ = std::fs::remove_dir_all(folder);
    }

    #[test]
    fn a_missing_file_reports_the_compiled_version() {
        let folder = temporary("missing");
        assert_eq!(Release::load(&folder.join("version.json")), Release::compiled());
        assert!(!Release::compiled().version.is_empty());
        let _ = std::fs::remove_dir_all(folder);
    }

    #[test]
    fn an_invalid_file_falls_back_to_the_compiled_version() {
        let folder = temporary("invalid");
        let file = folder.join("version.json");
        std::fs::write(&file, "{").unwrap();
        assert_eq!(Release::load(&file), Release::compiled());
        std::fs::write(&file, r#"{"version": "10.1 ; x"}"#).unwrap();
        assert_eq!(Release::load(&file), Release::compiled());
        let _ = std::fs::remove_dir_all(folder);
    }

    #[test]
    fn a_manifest_without_components_reports_the_version_for_the_backend() {
        let release = Release::parse(r#"{"version": "10.3.203001010000"}"#).unwrap();
        assert_eq!(release.backend, "10.3.203001010000");
    }

    #[test]
    fn the_default_file_is_the_one_the_image_installs() {
        let dockerfile = include_str!("../../containers/Dockerfile");
        assert!(dockerfile.contains(&format!("version.json {DEFAULT_FILE}")));
    }
}
