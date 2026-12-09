// Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com
use std::fs;
use std::io::{ErrorKind, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use anyhow::{Context, Result, anyhow, bail};
use bcrypt::{DEFAULT_COST, hash, verify};
use chrono::Utc;
use jsonwebtoken::{Algorithm, DecodingKey, EncodingKey, Header, Validation, decode, encode};
use pam_client::conv_mock::Conversation as PamConversation;
use pam_client::{Context as PamContext, Flag as PamFlag};
use serde::{Deserialize, Serialize};

use crate::config::AppConfig;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Claims {
    pub sub: String,
    pub role: String,
    pub exp: usize,
    pub iat: usize,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source: Option<AccountSource>,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum AccountSource {
    Local,
    Pam,
    Broker,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct StoredUser {
    username: String,
    password_hash: String,
    #[serde(default = "default_role")]
    role: String,
}

fn default_role() -> String {
    "member".to_string()
}

pub fn authenticate(config: &AppConfig, username: &str, password: &str) -> Result<(String, AccountSource)> {
    if authenticate_with_pam(config, username, password).is_ok() {
        return Ok(match read_users(config)?.into_iter().find(|user| user.username == username) {
            Some(user) => (user.role, AccountSource::Local),
            None => (config.default_role.clone(), AccountSource::Pam),
        });
    }

    Ok((authenticate_with_local(config, username, password)?, AccountSource::Local))
}

pub fn issue_token(config: &AppConfig, username: &str, role: &str, source: AccountSource) -> Result<String> {
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or(Duration::from_secs(0))
        .as_secs() as usize;
    let expires_at = (Utc::now() + chrono::Duration::hours(8)).timestamp() as usize;

    let claims = Claims {
        sub: username.to_string(),
        role: role.to_string(),
        exp: expires_at,
        iat: now,
        source: Some(source),
    };

    let token = encode(
        &Header::default(),
        &claims,
        &EncodingKey::from_secret(config.jwt_secret.as_bytes())?,
    )
    .context("failed to encode jwt")?;

    Ok(token)
}

#[derive(Debug, Clone, Deserialize)]
struct BrokerClaims {
    sub: String,
    #[serde(default)]
    roles: Vec<String>,
    #[allow(dead_code)]
    exp: usize,
}

/// Verify a MUUUUI broker handoff token (HS256, short-lived) and return the
/// authenticated username together with the MUUUUI roles it carries.
pub fn verify_broker_token(secret: &str, token: &str) -> Result<(String, Vec<String>)> {
    let mut validation = Validation::new(Algorithm::HS256);
    validation.validate_exp = true;
    let data = decode::<BrokerClaims>(
        token,
        &DecodingKey::from_secret(secret.as_bytes())?,
        &validation,
    )
    .context("invalid SSO token")?;
    Ok((data.claims.sub, data.claims.roles))
}

pub fn decode_token(config: &AppConfig, token: &str) -> Result<Claims> {
    let mut validation = Validation::new(Algorithm::HS256);
    validation.validate_exp = true;

    let data = decode::<Claims>(
        token,
        &DecodingKey::from_secret(config.jwt_secret.as_bytes())?,
        &validation,
    )
    .context("invalid token")?;

    Ok(data.claims)
}

fn role_is_current(source: Option<AccountSource>, stored_role: Option<&str>, token_role: &str, default_role: &str) -> bool {
    match stored_role {
        Some(role) => role == token_role,
        None => match source {
            Some(AccountSource::Broker) => true,
            Some(AccountSource::Pam) => token_role == default_role,
            // Tokens issued before the source claim may belong to a deleted local account.
            Some(AccountSource::Local) | None => false,
        },
    }
}

/// Re-check locally assigned roles and account removal on each standalone request.
pub fn reauthorize_native(config: &AppConfig, claims: &Claims) -> Result<()> {
    let stored_role = read_users(config)?
        .into_iter()
        .find(|candidate| candidate.username == claims.sub)
        .map(|user| user.role);
    if !role_is_current(claims.source, stored_role.as_deref(), &claims.role, &config.default_role) {
        bail!("invalid token: account access changed; please sign in again");
    }
    Ok(())
}

pub fn directory_enabled() -> bool {
    std::env::var("MUUUUI_DIRECTORY_URL").is_ok_and(|value| !value.is_empty())
}

/// A fresh assertion is supplied by nginx after checking current platform
/// membership and AV access. A cached AV login token cannot retain old rights.
pub fn directory_claims(config: &AppConfig, token: &str) -> Result<Claims> {
    directory_claims_for(config, token, "av")
}

pub fn directory_claims_for(config: &AppConfig, token: &str, audience: &str) -> Result<Claims> {
    // Accept the current broker secret and, during a rotation overlap window, the
    // previous one (MUUUUI/shared/muuuui-identity/CONTRACT.md).
    let secrets: Vec<&str> = config
        .broker_secret
        .as_deref()
        .into_iter()
        .chain(config.broker_secret_previous.as_deref())
        .collect();
    verify_directory_identity_with_keys(&secrets, token, audience)
}

fn verify_directory_identity_with_keys(secrets: &[&str], token: &str, audience: &str) -> Result<Claims> {
    if secrets.is_empty() {
        bail!("invalid token: directory verification is not configured");
    }
    let mut last_error = None;
    for secret in secrets {
        match verify_directory_identity(secret, token, audience) {
            Ok(claims) => return Ok(claims),
            Err(error) => last_error = Some(error),
        }
    }
    Err(last_error.expect("at least one secret was tried"))
}

// Verification rules per the MUUUUI identity-assertion contract
// (MUUUUI/shared/muuuui-identity/CONTRACT.md): HS256, exact audience, not expired,
// 0 < exp-iat <= 120 s, iat not in the future. MAX_TTL bounds the damage window
// if a key leaks, independent of whatever exp a forger chooses.
const DIRECTORY_MAX_TTL_SECONDS: usize = 120;
const DIRECTORY_SKEW_SECONDS: usize = 30;

fn verify_directory_identity(secret: &str, token: &str, audience: &str) -> Result<Claims> {
    #[derive(Deserialize)]
    struct Identity {
        sub: String,
        #[serde(default)]
        native_subject: Option<String>,
        #[serde(default)]
        roles: Vec<String>,
        #[serde(rename = "moduleRole")]
        module_role: String,
        exp: usize,
        iat: usize,
    }
    let mut validation = Validation::new(Algorithm::HS256);
    validation.set_audience(&[audience]);
    validation.leeway = DIRECTORY_SKEW_SECONDS as u64;
    let identity = decode::<Identity>(token, &DecodingKey::from_secret(secret.as_bytes())?, &validation)
        .context("invalid token: MUUUUI directory assertion")?.claims;
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|elapsed| elapsed.as_secs() as usize)
        .unwrap_or(0);
    if identity.exp <= identity.iat
        || identity.exp - identity.iat > DIRECTORY_MAX_TTL_SECONDS
        || identity.iat > now + DIRECTORY_SKEW_SECONDS
    {
        bail!("invalid token: MUUUUI directory assertion lifetime");
    }
    let administrator = identity.roles.iter().any(|role| role == "admin" || role == "superadmin") || identity.module_role == "admin";
    Ok(Claims { sub: identity.native_subject.unwrap_or(identity.sub), role: if administrator { "admin" } else { "member" }.to_string(), exp: identity.exp, iat: identity.iat, source: Some(AccountSource::Broker) })
}

fn authenticate_with_pam(config: &AppConfig, username: &str, password: &str) -> Result<()> {
    let mut context = PamContext::new(
        &config.pam_service,
        None,
        PamConversation::with_credentials(username, password),
    )
    .with_context(|| format!("failed to initialize PAM service {}", config.pam_service))?;

    context
        .authenticate(PamFlag::NONE)
        .context("PAM authentication failed")?;
    context
        .acct_mgmt(PamFlag::NONE)
        .context("PAM account validation failed")?;

    Ok(())
}

fn authenticate_with_local(config: &AppConfig, username: &str, password: &str) -> Result<String> {
    let user = read_users(config)?
        .into_iter()
        .find(|candidate| candidate.username == username)
        .ok_or_else(|| anyhow!("invalid username or password"))?;

    if !verify(password, &user.password_hash).context("password verification failed")? {
        bail!("invalid username or password");
    }

    Ok(user.role)
}

fn read_users(config: &AppConfig) -> Result<Vec<StoredUser>> {
    let content = match fs::read_to_string(&config.users_file) {
        Ok(content) => content,
        Err(error) if error.kind() == ErrorKind::NotFound => return Ok(Vec::new()),
        Err(error) => {
            return Err(error).with_context(|| {
                format!(
                    "failed to read users file {}, run installer.sh first",
                    config.users_file.display()
                )
            });
        }
    };

    serde_json::from_str::<Vec<StoredUser>>(&content)
        .with_context(|| format!("failed to parse users file {}", config.users_file.display()))
}

pub fn bootstrap_user_file(
    output: &Path,
    username: &str,
    password: &str,
    role: &str,
) -> Result<()> {
    if let Some(parent) = output.parent() {
        fs::create_dir_all(parent)
            .with_context(|| format!("failed to create {}", parent.display()))?;
    }

    let users = vec![StoredUser {
        username: username.to_string(),
        password_hash: hash(password, DEFAULT_COST).context("failed to hash password")?,
        role: role.to_string(),
    }];

    let content = serde_json::to_vec_pretty(&users).context("failed to serialize users")?;
    let temporary = output.with_file_name(format!(".bootstrap-{}", uuid::Uuid::new_v4()));
    let mut file = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&temporary)
        .context("failed to create private user file")?;
    let result = file.write_all(&content)
        .and_then(|_| file.sync_all())
        .and_then(|_| fs::rename(&temporary, output));
    if result.is_err() {
        let _ = fs::remove_file(&temporary);
    }
    result.with_context(|| format!("failed to write {}", output.display()))
}

/// The folder a caller may scan and browse: `None` (no restriction) for an
/// administrator, otherwise the account's own home folder.
pub fn scan_scope(config: &AppConfig, claims: &Claims) -> Result<Option<PathBuf>> {
    if claims.role == "admin" {
        return Ok(None);
    }
    member_home_with(config, &claims.sub, passwd_home).map(Some)
}

/// An account's home folder: from the password database (and owned by that
/// account), or `/home/<name>` where the database does not list it (the
/// container image). It must be a real folder inside the allowed scan roots.
pub(crate) fn member_home_with(
    config: &AppConfig,
    username: &str,
    lookup: impl Fn(&str) -> Option<(PathBuf, u32)>,
) -> Result<PathBuf> {
    if username.is_empty() || Path::new(username).file_name() != Some(std::ffi::OsStr::new(username)) {
        bail!("you do not have permission to scan: no home folder is known for this account");
    }
    let (home, owner) = match lookup(username) {
        Some((home, uid)) => (home, Some(uid)),
        None => (Path::new("/home").join(username), None),
    };
    let unavailable = || anyhow!("you do not have permission to scan: no home folder is available for {username}");
    let resolved = fs::canonicalize(&home).map_err(|_| unavailable())?;
    let metadata = fs::metadata(&resolved).map_err(|_| unavailable())?;
    if !metadata.is_dir() || resolved.parent().is_none() {
        return Err(unavailable());
    }
    if owner.is_some_and(|uid| std::os::unix::fs::MetadataExt::uid(&metadata) != uid) {
        bail!("you do not have permission to scan: the home folder of {username} is not owned by that account");
    }
    let inside_roots = config
        .allowed_scan_roots
        .iter()
        .filter_map(|root| fs::canonicalize(root).ok())
        .any(|root| resolved.starts_with(root));
    if !inside_roots {
        bail!(
            "you do not have permission to scan: the home folder {} is outside the allowed scan roots",
            resolved.display()
        );
    }
    Ok(resolved)
}

fn passwd_home(username: &str) -> Option<(PathBuf, u32)> {
    use std::ffi::{CStr, CString, OsStr};
    use std::os::unix::ffi::OsStrExt;
    let name = CString::new(username).ok()?;
    let mut buffer = vec![0 as libc::c_char; 16 * 1024];
    // SAFETY: getpwnam_r fills `entry` with pointers into `buffer`, which
    // outlives every use below.
    // nosemgrep: rust.lang.security.unsafe-usage -- reviewed libc FFI call (getpwnam_r, pre_exec fcntl, flock, kill) with valid owned arguments
    let mut entry: libc::passwd = unsafe { std::mem::zeroed() };
    let mut result = std::ptr::null_mut();
    // nosemgrep: rust.lang.security.unsafe-usage -- reviewed libc FFI call (getpwnam_r, pre_exec fcntl, flock, kill) with valid owned arguments
    let rc = unsafe {
        libc::getpwnam_r(name.as_ptr(), &mut entry, buffer.as_mut_ptr(), buffer.len(), &mut result)
    };
    if rc != 0 || result.is_null() || entry.pw_dir.is_null() {
        return None;
    }
    // nosemgrep: rust.lang.security.unsafe-usage -- reviewed libc FFI call (getpwnam_r, pre_exec fcntl, flock, kill) with valid owned arguments
    let directory = unsafe { CStr::from_ptr(entry.pw_dir) };
    Some((PathBuf::from(OsStr::from_bytes(directory.to_bytes())), entry.pw_uid))
}

#[cfg(test)]
mod directory_tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn directory_roles_replace_cached_privileges_and_preserve_native_ownership() {
        let secret = "isolated-directory-secret";
        let now = Utc::now().timestamp();
        let mut claims = json!({"sub":"person@example.test","native_subject":"legacy-av-name","aud":"av","roles":["member"],"moduleRole":"member","iat":now,"exp":now+60});
        let token = |claims: &serde_json::Value| encode(&Header::default(), claims, &EncodingKey::from_secret(b"isolated-directory-secret").unwrap()).unwrap();
        let member = verify_directory_identity(secret, &token(&claims), "av").unwrap();
        assert_eq!((member.sub.as_str(), member.role.as_str()), ("legacy-av-name", "member"));
        claims["moduleRole"] = json!("admin");
        assert_eq!(verify_directory_identity(secret, &token(&claims), "av").unwrap().role, "admin");
        claims["moduleRole"] = json!("member");
        claims["roles"] = json!(["superadmin"]);
        assert_eq!(verify_directory_identity(secret, &token(&claims), "av").unwrap().role, "admin");
        claims["aud"] = json!("ticket");
        assert!(verify_directory_identity(secret, &token(&claims), "av").is_err());
        claims["aud"] = json!("av");
        claims["exp"] = json!(now - 120);
        assert!(verify_directory_identity(secret, &token(&claims), "av").is_err());
    }

    // Mirrors MUUUUI/shared/muuuui-identity/vectors.json for the av verifier.
    #[test]
    fn directory_assertion_conformance() {
        let current = "muuuui-identity-conformance-key";
        let previous = "muuuui-identity-conformance-previous-key";
        let unknown = "muuuui-identity-conformance-unknown-key";
        let now = Utc::now().timestamp();
        let sign = |secret: &str, claims: &serde_json::Value| {
            encode(&Header::default(), claims, &EncodingKey::from_secret(secret.as_bytes()).unwrap()).unwrap()
        };
        let base = |iat: i64, ttl: i64| {
            json!({"sub":"alice@muuuui.local","uid":"11111111-1111-1111-1111-111111111111",
                   "kind":"app","roles":["member"],"moduleRole":"member","aud":"av","iat":iat,"exp":iat+ttl})
        };
        // valid
        assert!(verify_directory_identity(current, &sign(current, &base(now, 60)), "av").is_ok());
        let mut evidence = base(now, 60);
        evidence["aud"] = json!("av-evidence");
        assert!(verify_directory_identity(current, &sign(current, &evidence), "av-evidence").is_ok());
        assert!(verify_directory_identity(current, &sign(current, &evidence), "av").is_err());
        assert!(verify_directory_identity(current, &sign(current, &base(now, 60)), "av-evidence").is_err());
        // wrong aud
        let mut wrong_aud = base(now, 60);
        wrong_aud["aud"] = json!("ticket");
        assert!(verify_directory_identity(current, &sign(current, &wrong_aud), "av").is_err());
        // expired
        assert!(verify_directory_identity(current, &sign(current, &base(now - 120, 60)), "av").is_err());
        // iat in the future (beyond skew)
        assert!(verify_directory_identity(current, &sign(current, &base(now + 120, 60)), "av").is_err());
        // lifetime over the 120 s cap
        assert!(verify_directory_identity(current, &sign(current, &base(now, 600)), "av").is_err());
        // missing sub
        let mut no_sub = base(now, 60);
        no_sub.as_object_mut().unwrap().remove("sub");
        assert!(verify_directory_identity(current, &sign(current, &no_sub), "av").is_err());
        // bad signature (signed with a key the verifier does not hold)
        assert!(verify_directory_identity(current, &sign(unknown, &base(now, 60)), "av").is_err());
        // key set: current + previous accepted (rotation overlap), unknown rejected
        let keys = [current, previous];
        assert!(verify_directory_identity_with_keys(&keys, &sign(current, &base(now, 60)), "av").is_ok());
        assert!(verify_directory_identity_with_keys(&keys, &sign(previous, &base(now, 60)), "av").is_ok());
        assert!(verify_directory_identity_with_keys(&keys, &sign(unknown, &base(now, 60)), "av").is_err());
    }

    #[test]
    fn standalone_tokens_recheck_local_membership_and_roles() {
        let user: StoredUser = serde_json::from_value(json!({"username":"guest","password_hash":"fixture"})).unwrap();
        assert_eq!(user.role, "member");
        for source in [Some(AccountSource::Local), None] {
            assert!(role_is_current(source, Some("admin"), "admin", "member"));
            assert!(!role_is_current(source, Some("member"), "admin", "member"));
            assert!(!role_is_current(source, None, "admin", "member"));
        }
        assert!(role_is_current(Some(AccountSource::Pam), None, "member", "member"));
        assert!(!role_is_current(Some(AccountSource::Pam), None, "admin", "member"));
        assert!(role_is_current(Some(AccountSource::Broker), None, "admin", "member"));
    }

    #[test]
    fn a_member_scope_is_the_owned_home_folder_inside_the_scan_roots() {
        // nosemgrep: rust.lang.security.temp-dir -- test fixture folder with a unique name under the system temp dir, not a security decision
        let base = std::env::temp_dir().join(format!("infra-av-home-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(base.join("roots/alice")).unwrap();
        fs::create_dir_all(base.join("elsewhere/carol")).unwrap();
        let base = fs::canonicalize(&base).unwrap();
        let mut config = AppConfig::from_env(false).unwrap();
        config.allowed_scan_roots = vec![base.join("roots")];
        let uid = std::os::unix::fs::MetadataExt::uid(&fs::metadata(&base).unwrap());
        let lookup = |name: &str| match name {
            "alice" => Some((base.join("roots/alice"), uid)),
            "mallory" => Some((base.join("roots/alice"), uid + 1)),
            "carol" => Some((base.join("elsewhere/carol"), uid)),
            "system" => Some((PathBuf::from("/"), uid)),
            _ => None,
        };
        assert_eq!(member_home_with(&config, "alice", lookup).unwrap(), base.join("roots/alice"));
        for name in ["mallory", "carol", "system", "../alice", "", "nobody-without-a-home-folder"] {
            let error = member_home_with(&config, name, lookup).unwrap_err().to_string();
            assert!(error.contains("permission"), "{name}: {error}");
        }
        let admin = Claims { sub: "root".into(), role: "admin".into(), exp: 0, iat: 0, source: None };
        assert!(scan_scope(&config, &admin).unwrap().is_none());
        fs::remove_dir_all(&base).unwrap();
    }
}
