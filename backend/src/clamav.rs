// Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com
use std::fs::{self, File, OpenOptions};
use std::io::ErrorKind;
use std::os::fd::AsRawFd;
use std::os::unix::fs::{DirBuilderExt, FileTypeExt, OpenOptionsExt};
use std::os::unix::process::CommandExt;
use std::path::{Component, Path, PathBuf};
use std::process::Command;

use anyhow::{Context, Result, bail};
use regex::Regex;

use crate::config::AppConfig;
use crate::models::{ClamAvOptions, ScanSummary, ScanType};

#[derive(Debug)]
pub struct CommandSpec {
    pub program: String,
    pub args: Vec<String>,
    pub preview: String,
    pub log_path: PathBuf,
    output_dirs: Vec<(usize, File)>,
    target: PinnedTarget,
}

/// The validated scan target, pinned before the scanner starts. The scanner
/// runs inside the pinned folder and is given only `.` (a folder target) or
/// the entry name (a file or device), so swapping a path component for a
/// symlink after validation cannot redirect it, or its remove/move, elsewhere.
#[derive(Debug)]
struct PinnedTarget {
    index: usize,
    directory: File,
    name: Option<String>,
    path: PathBuf,
}

impl CommandSpec {
    pub fn command(&self) -> Command {
        let mut args = self.args.clone();
        let mut descriptors = Vec::new();
        for (index, directory) in &self.output_dirs {
            let fd = directory.as_raw_fd();
            let (option, _) = args[*index].split_once('=').expect("directory option");
            args[*index] = format!("{option}=/proc/self/fd/{fd}");
            descriptors.push(fd);
        }
        args[self.target.index] = self.target.name.clone().unwrap_or_else(|| ".".to_string());
        let target_fd = self.target.directory.as_raw_fd();
        let mut command = Command::new(&self.program);
        command.args(args);
        // Only the scanner child inherits these pinned directories. fcntl and
        // fchdir are async-signal-safe between fork and exec.
        // nosemgrep: rust.lang.security.unsafe-usage -- reviewed libc FFI call (getpwnam_r, pre_exec fcntl, flock, kill) with valid owned arguments
        unsafe {
            command.pre_exec(move || {
                for fd in &descriptors {
                    if libc::fcntl(*fd, libc::F_SETFD, 0) == -1 {
                        return Err(std::io::Error::last_os_error());
                    }
                }
                if libc::fchdir(target_fd) == -1 {
                    return Err(std::io::Error::last_os_error());
                }
                Ok(())
            });
        }
        command
    }

    /// A scanner output line with the pinned relative target (`./x`, or
    /// `./name` for a file or device) shown as the validated absolute path again.
    pub fn display_line(&self, line: &str) -> String {
        match &self.target.name {
            None => {
                if let Some(rest) = line.strip_prefix("./") {
                    return format!("{}", self.target.path.join(rest).display());
                }
                if let Some(rest) = line.strip_prefix(".:") {
                    return format!("{}:{rest}", self.target.path.display());
                }
            }
            Some(name) => {
                if let Some(rest) = line.strip_prefix(name.as_str())
                    && (rest.starts_with(':') || rest.starts_with(" ("))
                {
                    return format!("{}{rest}", self.target.path.display());
                }
            }
        }
        line.to_string()
    }
}

fn pin_target(index: usize, target: &Path, scan_type: ScanType) -> Result<PinnedTarget> {
    let (directory, name) = if scan_type == ScanType::Directory {
        (open_directory(target, false)?, None)
    } else {
        let parent = target.parent().context("scan target has no parent folder")?;
        let name = target
            .file_name()
            .and_then(|name| name.to_str())
            .context("scan target name is not valid UTF-8")?;
        // "./" keeps a name such as "-x" from being read as an option.
        (open_directory(parent, false)?, Some(format!("./{name}")))
    };
    Ok(PinnedTarget {
        index,
        directory,
        name,
        path: target.to_path_buf(),
    })
}

/// Non-admin accounts scan read-only, and only inside their own home folder.
fn validate_member_scope(scope: Option<&Path>, target: &Path, scan_type: ScanType, options: &ClamAvOptions) -> Result<()> {
    let Some(home) = scope else {
        return Ok(());
    };
    if options.remove || !options.move_path.trim().is_empty() || !options.copy.trim().is_empty() {
        bail!("you do not have permission to remove, move or copy files: an administrator runs those scans");
    }
    if scan_type == ScanType::Device {
        bail!("you do not have permission to scan devices: an administrator runs device scans");
    }
    if !target.starts_with(home) {
        bail!(
            "you do not have permission to scan {}: you can scan inside your home folder {}",
            target.display(),
            home.display()
        );
    }
    Ok(())
}

pub fn build_command(
    config: &AppConfig,
    request_id: &str,
    username: &str,
    target: &str,
    scan_type: ScanType,
    options: &ClamAvOptions,
    scope: Option<&Path>,
) -> Result<CommandSpec> {
    validate_option_combinations(options)?;

    let validated_target = validate_target(config, target, scan_type)?;
    validate_member_scope(scope, &validated_target, scan_type, options)?;
    let move_dir = validate_optional_write_path(config, options.move_path.as_str())?;
    let copy_dir = validate_optional_write_path(config, options.copy.as_str())?;
    validate_scan_mutation(
        &config.read_only_scan_roots,
        &validated_target,
        scan_type,
        options,
        [move_dir.as_deref(), copy_dir.as_deref()],
    )?;
    let database_dir = validate_optional_database_path(config, options.database.as_str())?;
    let temp_dir = validate_temp_dir(config, options.tempdir.as_str())?;

    if Path::new(username).file_name() != Some(std::ffi::OsStr::new(username)) {
        bail!("invalid account name for scanner logs");
    }
    let log_dir = config.log_dir.join(username);
    fs::create_dir_all(&log_dir)
        .with_context(|| format!("failed to create {}", log_dir.display()))?;
    let log_path = log_dir.join(format!("{request_id}.clamscan.log"));

    let mut args = vec![format!("--log={}", log_path.display())];
    let mut output_dirs = Vec::new();

    if options.recursive && scan_type == ScanType::Directory {
        args.push("--recursive".to_string());
    }
    if options.infected {
        args.push("--infected".to_string());
    }
    if options.remove {
        args.push("--remove=yes".to_string());
    }
    if let Some(path) = move_dir {
        output_dirs.push((args.len(), open_directory(&path, true)?));
        args.push(format!("--move={}", path.display()));
    }
    if let Some(path) = copy_dir {
        output_dirs.push((args.len(), open_directory(&path, true)?));
        args.push(format!("--copy={}", path.display()));
    }

    push_if_non_empty(&mut args, "--exclude-dir", &options.exclude_dir);
    push_if_non_empty(&mut args, "--exclude", &options.exclude);
    push_if_non_empty(&mut args, "--include-dir", &options.include_dir);
    push_if_non_empty(&mut args, "--include", &options.include);

    args.push(format!("--max-filesize={}", options.max_file_size));
    args.push(format!("--max-scansize={}", options.max_scan_size));
    args.push(format!("--max-recursion={}", options.max_recursion));
    args.push(format!("--max-files={}", options.max_files));

    if !options.cross_fs {
        args.push("--cross-fs=no".to_string());
    }
    args.push(format!(
        "--follow-dir-symlinks={}",
        if options.follow_dir_symlinks { 1 } else { 0 }
    ));
    // A file or device target is passed by name inside its pinned folder:
    // never follow it should it become a symlink after validation.
    args.push(format!(
        "--follow-file-symlinks={}",
        if options.follow_file_symlinks && scan_type == ScanType::Directory { 1 } else { 0 }
    ));

    push_boolean_disable(&mut args, "--scan-pe", options.scan_pe);
    push_boolean_disable(&mut args, "--scan-elf", options.scan_elf);
    push_boolean_disable(&mut args, "--scan-ole2", options.scan_ole2);
    push_boolean_disable(&mut args, "--scan-pdf", options.scan_pdf);
    push_boolean_disable(&mut args, "--scan-swf", options.scan_swf);
    push_boolean_disable(&mut args, "--scan-hwp3", options.scan_hwp3);
    push_boolean_disable(&mut args, "--scan-xmldocs", options.scan_xml_docs);
    push_boolean_disable(&mut args, "--scan-mail", options.scan_mail);
    push_boolean_disable(&mut args, "--scan-html", options.scan_html);
    push_boolean_disable(&mut args, "--scan-archive", options.scan_archive);

    if !options.heuristic_alerts {
        args.push("--heuristic-alerts=no".to_string());
    }
    if options.detect_pua {
        args.push("--detect-pua=yes".to_string());
        push_if_non_empty(&mut args, "--exclude-pua", &options.exclude_pua);
        push_if_non_empty(&mut args, "--include-pua", &options.include_pua);
    }
    if options.detect_structured {
        args.push("--detect-structured=yes".to_string());
        args.push(format!(
            "--structured-ssn-count={}",
            options.structured_ssn_count
        ));
        args.push(format!(
            "--structured-cc-count={}",
            options.structured_cc_count
        ));
    }

    if options.alert_broken_executables {
        args.push("--alert-broken=yes".to_string());
    }
    if options.alert_encrypted {
        args.push("--alert-encrypted=yes".to_string());
    }
    if options.alert_encrypted_archive {
        args.push("--alert-encrypted-archive=yes".to_string());
    }
    if options.alert_encrypted_doc {
        args.push("--alert-encrypted-doc=yes".to_string());
    }
    if options.alert_macros {
        args.push("--alert-macros=yes".to_string());
    }
    if options.alert_phishing_ssl_mismatch {
        args.push("--alert-phishing-ssl=yes".to_string());
    }
    if options.alert_phishing_cloak {
        args.push("--alert-phishing-cloak=yes".to_string());
    }
    if options.alert_partition_intersection {
        args.push("--alert-partition-intersection=yes".to_string());
    }

    if let Some(path) = database_dir {
        args.push(format!("--database={}", path.display()));
    }
    if options.official_db_only {
        args.push("--official-db-only=yes".to_string());
    }
    if !options.bytecode {
        args.push("--bytecode=no".to_string());
    } else {
        args.push(format!("--bytecode-timeout={}", options.bytecode_timeout));
    }

    if options.verbose {
        args.push("--verbose".to_string());
    }
    if options.debug {
        args.push("--debug".to_string());
    }
    if options.quiet {
        args.push("--quiet".to_string());
    }
    if options.bell {
        args.push("--bell".to_string());
    }
    if options.no_summary {
        args.push("--no-summary".to_string());
    }
    if options.stdout {
        args.push("--stdout".to_string());
    }

    if !options.normalize {
        args.push("--normalize=no".to_string());
    }
    output_dirs.push((args.len(), open_directory(&temp_dir, true)?));
    args.push(format!("--tempdir={}", temp_dir.display()));
    if options.leave_temps {
        args.push("--leave-temps=yes".to_string());
    }

    let target = pin_target(args.len(), &validated_target, scan_type)?;
    args.push(validated_target.display().to_string());

    Ok(CommandSpec {
        program: config.clamscan_bin.clone(),
        preview: render_preview(&config.clamscan_bin, &args),
        args,
        log_path,
        output_dirs,
        target,
    })
}

pub fn probe_command(program: &str, version_flag: &str) -> (bool, String) {
    match Command::new(program).arg(version_flag).output() {
        Ok(output) => {
            let text = String::from_utf8_lossy(&output.stdout).trim().to_string();
            (output.status.success(), text)
        }
        Err(error) => (false, error.to_string()),
    }
}

pub fn parse_summary(lines: &[String], exit_code: i32) -> Option<ScanSummary> {
    let mut summary = ScanSummary {
        files_scanned: None,
        infected_files: None,
        directories_scanned: None,
        data_scanned: None,
        data_read: None,
        duration: None,
        start_date: None,
        end_date: None,
        clean: false,
    };

    let mut found_summary = false;

    for line in lines {
        if let Some((_, value)) = split_summary_line(line, "Scanned directories:") {
            summary.directories_scanned = value.parse().ok();
            found_summary = true;
        } else if let Some((_, value)) = split_summary_line(line, "Scanned files:") {
            summary.files_scanned = value.parse().ok();
            found_summary = true;
        } else if let Some((_, value)) = split_summary_line(line, "Infected files:") {
            summary.infected_files = value.parse().ok();
            found_summary = true;
        } else if let Some((_, value)) = split_summary_line(line, "Data scanned:") {
            summary.data_scanned = Some(value.to_string());
            found_summary = true;
        } else if let Some((_, value)) = split_summary_line(line, "Data read:") {
            summary.data_read = Some(value.to_string());
            found_summary = true;
        } else if let Some((_, value)) = split_summary_line(line, "Time:") {
            summary.duration = Some(value.to_string());
            found_summary = true;
        } else if let Some((_, value)) = split_summary_line(line, "Start Date:") {
            summary.start_date = Some(value.to_string());
            found_summary = true;
        } else if let Some((_, value)) = split_summary_line(line, "End Date:") {
            summary.end_date = Some(value.to_string());
            found_summary = true;
        }
    }

    summary.clean = exit_code == 0 && summary.infected_files == Some(0);
    found_summary.then_some(summary)
}

fn split_summary_line<'a>(line: &'a str, prefix: &'a str) -> Option<(&'a str, &'a str)> {
    line.strip_prefix(prefix)
        .map(|value| (prefix, value.trim()))
}

fn validate_option_combinations(options: &ClamAvOptions) -> Result<()> {
    let destructive_modes = usize::from(options.remove)
        + usize::from(!options.move_path.trim().is_empty())
        + usize::from(!options.copy.trim().is_empty());
    if destructive_modes > 1 {
        bail!("remove, move and copy are mutually exclusive");
    }

    let numeric_value = Regex::new(r"^[0-9]+[KMGTP]?$").expect("valid regex");
    for value in [
        options.max_file_size.as_str(),
        options.max_scan_size.as_str(),
        options.max_recursion.as_str(),
        options.max_files.as_str(),
        options.bytecode_timeout.as_str(),
        options.structured_ssn_count.as_str(),
        options.structured_cc_count.as_str(),
    ] {
        if !numeric_value.is_match(value) {
            bail!("invalid numeric value: {}", value);
        }
    }

    Ok(())
}

fn validate_scan_mutation(
    protected: &[PathBuf],
    target: &Path,
    scan_type: ScanType,
    options: &ClamAvOptions,
    destinations: [Option<&Path>; 2],
) -> Result<()> {
    let changes_source = options.remove || !options.move_path.trim().is_empty();
    let recursive = scan_type == ScanType::Directory && options.recursive;
    for root in protected {
        if destinations.iter().flatten().any(|path| path.starts_with(root)) {
            bail!("ClamAV output destination is in a read-only scan root");
        }
        if changes_source
            && (target.starts_with(root)
                || (recursive && root.starts_with(target))
                || (scan_type == ScanType::Directory
                    && (options.follow_dir_symlinks || options.follow_file_symlinks)))
        {
            bail!("Remove and quarantine moves cannot modify read-only scan roots");
        }
    }
    Ok(())
}

fn validate_target(config: &AppConfig, target: &str, scan_type: ScanType) -> Result<PathBuf> {
    let raw_path = PathBuf::from(target);
    if !raw_path.is_absolute() {
        bail!("target must be an absolute path");
    }

    let resolved = fs::canonicalize(&raw_path)
        .with_context(|| format!("failed to resolve {}", raw_path.display()))?;
    if raw_path != resolved
        && config
            .read_only_scan_roots
            .iter()
            .any(|root| raw_path.starts_with(root) || resolved.starts_with(root))
    {
        bail!("Scan targets in read-only storage require a direct path");
    }

    let metadata = fs::metadata(&resolved)
        .with_context(|| format!("failed to stat target {}", raw_path.display()))?;

    match scan_type {
        ScanType::File if !metadata.is_file() => bail!("target is not a file"),
        ScanType::Directory if !metadata.is_dir() => bail!("target is not a directory"),
        ScanType::Device => {
            if !config.allow_device_scans {
                bail!("device scans are disabled");
            }
            if !metadata.file_type().is_block_device() {
                bail!("target is not a block device");
            }
        }
        _ => {}
    }

    if scan_type != ScanType::Device
        && !config
            .allowed_scan_roots
            .iter()
            .any(|root| resolved.starts_with(root))
    {
        bail!(
            "target {} is outside the allowed scan roots",
            resolved.display()
        );
    }

    Ok(resolved)
}

/// Resolve the deepest existing ancestor before appending missing components.
/// A dangling symlink exists but cannot be resolved, so it fails closed.
fn resolve_path(path: &Path) -> Option<PathBuf> {
    if !path.is_absolute() || path.components().any(|part| part == Component::ParentDir) {
        return None;
    }
    for ancestor in path.ancestors() {
        match fs::symlink_metadata(ancestor) {
            Ok(_) => {
                let mut resolved = fs::canonicalize(ancestor).ok()?;
                if ancestor != path {
                    resolved.push(path.strip_prefix(ancestor).ok()?);
                }
                return Some(resolved);
            }
            Err(error) if error.kind() == ErrorKind::NotFound => continue,
            Err(_) => return None,
        }
    }
    None
}

fn within_roots(path: &Path, roots: &[PathBuf]) -> Option<PathBuf> {
    let resolved = resolve_path(path)?;
    roots.iter().filter_map(|root| resolve_path(root))
        .any(|root| resolved.starts_with(root)).then_some(resolved)
}

/// Open or create the checked absolute directory relative to pinned parents.
/// Each open rejects a symlink introduced after path validation.
pub(crate) fn open_directory(path: &Path, create: bool) -> Result<File> {
    let open = |path: &Path| OpenOptions::new().read(true)
        .custom_flags(libc::O_PATH | libc::O_DIRECTORY | libc::O_NOFOLLOW).open(path);
    let mut parent = open(Path::new("/"))?;
    for component in path.strip_prefix("/")?.components() {
        let Component::Normal(name) = component else { bail!("invalid scanner output directory") };
        let child = PathBuf::from(format!("/proc/self/fd/{}", parent.as_raw_fd())).join(name);
        parent = match open(&child) {
            Err(error) if create && error.kind() == ErrorKind::NotFound => {
                match fs::DirBuilder::new().mode(0o700).create(&child) {
                    Err(error) if error.kind() != ErrorKind::AlreadyExists => return Err(error.into()),
                    _ => open(&child)?,
                }
            }
            result => result?,
        };
    }
    Ok(parent)
}

fn validate_optional_write_path(config: &AppConfig, value: &str) -> Result<Option<PathBuf>> {
    if value.trim().is_empty() {
        return Ok(None);
    }

    let path = PathBuf::from(value.trim());
    if !path.is_absolute() {
        bail!("write path must be absolute");
    }

    within_roots(&path, &config.allowed_write_roots).map(Some)
        .with_context(|| format!("write path {} is outside the allowed write roots", path.display()))
}

fn validate_optional_database_path(config: &AppConfig, value: &str) -> Result<Option<PathBuf>> {
    if value.trim().is_empty() {
        return Ok(None);
    }

    let path = PathBuf::from(value.trim());
    if !path.is_absolute() {
        bail!("database path must be absolute");
    }
    if !path.exists() {
        bail!("database path {} does not exist", path.display());
    }

    within_roots(&path, &config.allowed_database_roots).map(Some)
        .with_context(|| format!("database path {} is outside the allowed database roots", path.display()))
}

fn validate_temp_dir(config: &AppConfig, value: &str) -> Result<PathBuf> {
    let path = if value.trim().is_empty() { config.temp_dir.clone() } else { PathBuf::from(value.trim()) };
    if !path.is_absolute() {
        bail!("tempdir must be absolute");
    }
    within_roots(&path, std::slice::from_ref(&config.temp_dir))
        .with_context(|| format!("tempdir {} must stay under {}", path.display(), config.temp_dir.display()))
}

fn push_if_non_empty(args: &mut Vec<String>, flag: &str, value: &str) {
    if !value.trim().is_empty() {
        args.push(format!("{flag}={value}"));
    }
}

fn push_boolean_disable(args: &mut Vec<String>, flag: &str, enabled: bool) {
    if !enabled {
        args.push(format!("{flag}=no"));
    }
}

fn render_preview(program: &str, args: &[String]) -> String {
    let mut parts = vec![program.to_string()];
    parts.extend(args.iter().map(|value| shell_escape(value)));
    parts.join(" \\\n  ")
}

fn shell_escape(value: &str) -> String {
    if value
        .chars()
        .all(|ch| ch.is_ascii_alphanumeric() || "/._=-".contains(ch))
    {
        value.to_string()
    } else {
        format!("'{}'", value.replace('\'', "'\"'\"'"))
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn clean_summary_requires_success_and_an_explicit_zero_detection_count() {
        for (lines, exit_code, clean) in [
            (vec!["Scanned files: 1"], 0, false),
            (vec!["Infected files: invalid"], 0, false),
            (vec!["Infected files: 1"], 0, false),
            (vec!["Infected files: 0"], 2, false),
            (vec!["Infected files: 0"], 0, true),
        ] {
            let lines = lines.into_iter().map(str::to_string).collect::<Vec<_>>();
            let summary = super::parse_summary(&lines, exit_code).expect("summary fields present");
            assert_eq!(summary.clean, clean, "{lines:?}, exit {exit_code}");
        }
        assert!(super::parse_summary(&["partial raw output".to_string()], 0).is_none());
    }

    use super::{render_preview, within_roots};
    use std::path::Path;

    #[test]
    fn preview_quotes_paths_with_spaces() {
        let rendered = render_preview(
            "clamscan",
            &[
                "--log=/tmp/a.log".to_string(),
                "/tmp/with space".to_string(),
            ],
        );
        assert!(rendered.contains("'/tmp/with space'"));
    }

    #[test]
    fn within_roots_rejects_parent_dir_escapes() {
        // nosemgrep: rust.lang.security.temp-dir -- test fixture folder with a unique name under the system temp dir, not a security decision
        let root = std::env::temp_dir().join(format!("infra-av-validation-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir(&root).unwrap();
        let roots = std::slice::from_ref(&root);
        assert!(within_roots(&root.join("moved"), roots).is_some());
        assert!(within_roots(&root.join("../outside"), roots).is_none());
        assert!(within_roots(Path::new("/etc/cron.d"), roots).is_none());
        std::fs::remove_dir(root).unwrap();
    }

    #[test]
    fn new_output_directories_stay_under_allowed_roots() {
        use std::fs;
        use std::os::unix::fs::symlink;

        // nosemgrep: rust.lang.security.temp-dir -- test fixture folder with a unique name under the system temp dir, not a security decision
        let base = std::env::temp_dir().join(format!("infra-av-output-{}", uuid::Uuid::new_v4()));
        let allowed = base.join("allowed");
        let outside = base.join("outside");
        fs::create_dir_all(&allowed).unwrap();
        fs::create_dir(&outside).unwrap();
        symlink(&outside, allowed.join("alias")).unwrap();
        symlink(base.join("missing"), allowed.join("dangling")).unwrap();
        let roots = std::slice::from_ref(&allowed);
        assert!(within_roots(&allowed.join("alias/new"), roots).is_none());
        assert!(within_roots(&allowed.join("dangling/new"), roots).is_none());
        let checked = within_roots(&allowed.join("new/child"), roots).unwrap();
        symlink(&outside, allowed.join("new")).unwrap();
        assert!(super::open_directory(&checked, true).is_err());
        assert!(!outside.join("child").exists());
        fs::remove_dir_all(base).unwrap();
    }
}
