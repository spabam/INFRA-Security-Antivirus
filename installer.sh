#!/usr/bin/env bash
# Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com

if [[ "${1:-}" == --containers ]]; then
  shift
  project="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
  for entrypoint in "$project"/{..,../..}/{System/MUUUUI,MUUUUI}/containers/platform/module-entrypoint.sh; do
    if [[ -f "$entrypoint" ]]; then exec bash "$entrypoint" antivirus "$@"; fi
  done
  printf '%s\n' '[antivirus] Container deployment requires the complete VANTAGE checkout.' >&2
  exit 2
fi

if [[ "${1:-}" == --container-image ]]; then
  shift
  exec bash "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/containers/build-image.sh" "$@"
fi

# --- VANTAGE edition: new (MUUUUI-integrated) ONLY ---
# The old standalone edition was removed 2026-11-18. VANTAGE installs only the new,
# MUUUUI-integrated edition (one UI on :31337); 'old'/'standalone' is refused.
: "${VANTAGE_EDITION:=new}"
case "${VANTAGE_EDITION}" in
  new) ;;
  old|standalone|2|o|O) echo "[vantage] the old standalone edition has been removed; only the new MUUUUI-integrated edition is available" >&2; exit 2 ;;
  *) echo "VANTAGE_EDITION must be 'new'" >&2; exit 2 ;;
esac
export VANTAGE_EDITION
printf '[vantage] installing the new (MUUUUI-integrated) edition\n' >&2
# The standalone nginx web front (INFRA-AV HTTPS on :8099 + /var/www/infra-av/frontend)
# belonged to the removed standalone edition and collides with the MUUUUI broker (:8099).
# In the integrated edition MUUUUI serves INFRA-AV through its gateway (:31337), so the
# front is skipped. Off by default; INFRA_AV_STANDALONE_FRONT=1 restores the retired front.
STANDALONE_FRONT="${INFRA_AV_STANDALONE_FRONT:-0}"
# --- end edition selector ---

# VANTAGE_INSTALLER_CLEANUP_BOOTSTRAP
register_installer_cleanup() {
  local directory="$PROJECT_ROOT"
  while [[ "$directory" != / ]]; do
    if [[ -f "$directory/.installer_cleanup.sh" ]]; then
      # shellcheck source=/dev/null
      . "$directory/.installer_cleanup.sh"
      vantage_register_installer_cleanup "$PROJECT_ROOT"
      return
    fi
    directory="$(dirname -- "$directory")"
  done
}


set -euo pipefail
# A progress bar is mandatory: each stage reports how far the installation is.
_vp_helper="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/scripts/vantage-progress.sh"
if [[ -f "$_vp_helper" ]]; then
  # shellcheck source=/dev/null
  source "$_vp_helper"
else
  # A copy of this installer without its folder (a test fixture) still reports
  # to the platform installer's bar; only the lines of a run on its own are missing.
  _VP_BASE="${VANTAGE_PROGRESS_BASE:-0}"; _VP_SPAN="${VANTAGE_PROGRESS_SPAN:-100}"
  vantage_progress() {
    [[ -n "${VANTAGE_PROGRESS_FILE:-}" && -w "${VANTAGE_PROGRESS_FILE:-}" ]] || return 0
    local at
    at="$(awk -v f="$1" -v t="$2" -v b="$_VP_BASE" -v s="$_VP_SPAN" 'BEGIN { printf "%.2f %.4f", b + s * f / 100, s * (t - f) / 100 }' 2>/dev/null)" || return 0
    [[ -n "$at" ]] || return 0
    export VANTAGE_PROGRESS_BASE="${at% *}" VANTAGE_PROGRESS_SPAN="${at#* }"
    printf 'percent\t%s\t%s\t%s\n' "${VANTAGE_PROGRESS_MODULE:-}" "${at% *}" "$3" >> "$VANTAGE_PROGRESS_FILE" 2>/dev/null || true
  }
  # nosemgrep: bash.lang.correctness.unquoted-variable-expansion-in-command -- only inside arithmetic expansion $(( )), which is not word-split
  vantage_step() { vantage_progress "$(( ($1 - 1) * 100 / $2 ))" "$(( $1 * 100 / $2 ))" "$3 ($1/$2)"; }
  vantage_progress_done() { :; }
fi
unset _vp_helper
declare -F vantage_install_begin >/dev/null || vantage_install_begin() { :; }   # helper missing: no lock, no record

SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}")"
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FRONTEND_DIR="$PROJECT_ROOT/frontend"
BACKEND_DIR="$PROJECT_ROOT/backend"
# Build artifacts are staged privately; services and cron use a stable copy
# outside the checkout so source cleanup cannot remove their executable.
INSTALL_BIN_DIR="${INFRA_AV_INSTALL_BIN_DIR:-/usr/local/lib/infra-av}"
INSTALLED_BINARY="$INSTALL_BIN_DIR/infra-av-backend"
INSTALL_MODE="${1:-install}"

ENV_DIR="/etc/infra-av"
ENV_FILE="$ENV_DIR/backend.env"
# Present once the device-scan default (1 before 2026-12-01, now 0) has been
# migrated: a stored 1 is from then on an administrator's choice and is kept.
device_scans_marker() { printf '%s' "$ENV_DIR/.device-scans-default-0"; }
USERS_FILE="$ENV_DIR/users.json"
DATA_DIR="/var/lib/infra-av"
LOG_DIR="/var/log/infra-av"
DEPLOY_FRONTEND_DIR="/var/www/infra-av/frontend"
TLS_DIR="$ENV_DIR/tls"
FRESHCLAM_CONFIG_FILE="/etc/clamav/freshclam.conf"
FRESHCLAM_CONFIG_BACKUP="/etc/clamav/freshclam.conf.infra-av.backup"
FRESHCLAM_LOCK_FILE="/var/lock/infra-av-freshclam.lock"
FRESHCLAM_SERVICE="clamav-freshclam.service"

BACKEND_HOST="${INFRA_AV_BACKEND_HOST:-127.0.0.1}"
BACKEND_PORT="${INFRA_AV_BACKEND_PORT:-5000}"
NGINX_PORT="${INFRA_AV_NGINX_PORT:-8099}"
SERVER_NAME="${INFRA_AV_SERVER_NAME:-_}"
PAM_SERVICE="${INFRA_AV_PAM_SERVICE:-infra-av}"
DEFAULT_ROLE="${INFRA_AV_DEFAULT_ROLE:-}"
TLS_CERT_FILE="${INFRA_AV_TLS_CERT_FILE:-$TLS_DIR/infra-av.crt}"
TLS_KEY_FILE="${INFRA_AV_TLS_KEY_FILE:-$TLS_DIR/infra-av.key}"
TLS_CERT_DAYS="${INFRA_AV_TLS_CERT_DAYS:-825}"
JWT_SECRET="${INFRA_AV_JWT_SECRET:-}"
ADMIN_USER="${INFRA_AV_ADMIN_USER:-}"
ADMIN_PASSWORD="${INFRA_AV_ADMIN_PASSWORD:-}"
ALLOWED_SCAN_ROOTS="${INFRA_AV_ALLOWED_SCAN_ROOTS:-/home,/srv,/tmp}"
# Off on fresh installs; an upgrade keeps the value already configured in the
# environment file. Device scans are an administrator action either way.
ALLOW_DEVICE_SCANS="${INFRA_AV_ALLOW_DEVICE_SCANS:-}"
ENABLE_FRESHCLAM_CRON="${INFRA_AV_ENABLE_FRESHCLAM_CRON:-1}"
SOURCE_OWNER="$(stat -c '%U:%G' "$PROJECT_ROOT")"
RUST_ENV_FILE="/root/.cargo/env"
FALLBACK_ACCOUNT_MODE="created"
FALLBACK_PASSWORD_SUMMARY=""

SERVICE_FILE="/etc/systemd/system/infra-av-backend.service"
CRON_FILE="/etc/cron.d/infra-av"
NGINX_SITE="/etc/nginx/sites-available/infra-av.conf"
NGINX_LINK="/etc/nginx/sites-enabled/infra-av.conf"
PAM_SERVICE_FILE="/etc/pam.d/$PAM_SERVICE"
SUDO_ENV_VARS=(
  INFRA_AV_BACKEND_HOST
  INFRA_AV_BACKEND_PORT
  INFRA_AV_NGINX_PORT
  INFRA_AV_SERVER_NAME
  INFRA_AV_PAM_SERVICE
  INFRA_AV_DEFAULT_ROLE
  INFRA_AV_TLS_CERT_FILE
  INFRA_AV_TLS_KEY_FILE
  INFRA_AV_TLS_CERT_DAYS
  INFRA_AV_JWT_SECRET
  INFRA_AV_ADMIN_USER
  INFRA_AV_ADMIN_PASSWORD
  INFRA_AV_ALLOWED_SCAN_ROOTS
  INFRA_AV_ALLOW_DEVICE_SCANS
  INFRA_AV_ENABLE_FRESHCLAM_CRON
)

elevate_if_needed() {
  if [[ "${EUID}" -eq 0 ]]; then
    return
  fi

  if ! command -v sudo >/dev/null 2>&1; then
    echo "sudo is required to install INFRA-AV. Install sudo or run this script as root." >&2
    exit 1
  fi

  local preserve_env
  # nosemgrep: bash.lang.security.ifs-tampering -- IFS is set only inside the $( ) subshell, to join the array with commas
  preserve_env="$(IFS=,; echo "${SUDO_ENV_VARS[*]}")"

  echo "Root privileges are required. sudo will prompt for your password."
  exec sudo --preserve-env="$preserve_env" bash "$SCRIPT_PATH" "$@"
}

require_root() {
  if [[ "${EUID}" -ne 0 ]]; then
    echo "Failed to obtain root privileges." >&2
    exit 1
  fi
}

ensure_infrauth_helper() {
  local helper=/etc/infrascan/infrauth temporary
  [[ ! -e "$helper" ]] || return 0
  temporary="$(mktemp)"
  if printf '%s\n' 'echo www.infrascan.net' > "$temporary" &&
      install -d -m 0755 "${helper%/*}" && install -m 0644 "$temporary" "$helper"; then
    rm -f -- "$temporary"
  else
    rm -f -- "$temporary"
    return 1
  fi
}

install_packages() {
  export DEBIAN_FRONTEND=noninteractive
  export NEEDRESTART_SUSPEND=1
  local packages=(
    build-essential \
    ca-certificates \
    clamav \
    clamav-freshclam \
    clang \
    curl \
    cron \
    libclang-dev \
    libpam-modules \
    libpam-modules-bin \
    libpam-runtime \
    libpam0g-dev \
    nginx \
    openssl \
    p7zip-full \
    pkg-config \
    python3 \
    rsync \
    util-linux \
    unzip \
    zip
  )

  if ! command -v node >/dev/null 2>&1; then
    packages+=(nodejs)
  fi

  if ! command -v npm >/dev/null 2>&1; then
    packages+=(npm)
  fi

  apt-get -qq update
  apt-get -yqq install "${packages[@]}"

  local optional_packages=(
    clamav-docs
    libclamunrar
    libclamunrar11
    rar
    unace
    unrar
    arc
  )

  for package in "${optional_packages[@]}"; do
    if apt-cache policy "$package" 2>/dev/null | grep -q 'Candidate: ' \
      && ! apt-cache policy "$package" 2>/dev/null | grep -q 'Candidate: (none)'; then
      apt-get -yqq install "$package"
    fi
  done
}

backup_freshclam_config() {
  if [[ -f "$FRESHCLAM_CONFIG_FILE" && ! -f "$FRESHCLAM_CONFIG_BACKUP" ]]; then
    cp -a "$FRESHCLAM_CONFIG_FILE" "$FRESHCLAM_CONFIG_BACKUP"
  fi
}

write_freshclam_config() {
  mkdir -p /etc/clamav "$LOG_DIR"
  backup_freshclam_config

  cat >"$FRESHCLAM_CONFIG_FILE" <<'EOF'
# Managed by INFRA-AV
DatabaseOwner clamav
LogVerbose false
LogSyslog true
LogFacility LOG_LOCAL6
LogTime true
Foreground false
Debug false
MaxAttempts 5
DatabaseDirectory /var/lib/clamav
DNSDatabaseInfo current.cvd.clamav.net
ConnectTimeout 30
ReceiveTimeout 0
TestDatabases yes
ScriptedUpdates yes
CompressLocalDatabase no
Bytecode true
Checks 24
DatabaseMirror db.local.clamav.net
DatabaseMirror database.clamav.net
EOF

  chmod 644 "$FRESHCLAM_CONFIG_FILE"
  systemctl disable --now "$FRESHCLAM_SERVICE" >/dev/null 2>&1 || true
}

restore_freshclam_config() {
  if [[ -f "$FRESHCLAM_CONFIG_BACKUP" ]]; then
    cp -a "$FRESHCLAM_CONFIG_BACKUP" "$FRESHCLAM_CONFIG_FILE"
    rm -f "$FRESHCLAM_CONFIG_BACKUP"
  fi
  systemctl enable --now "$FRESHCLAM_SERVICE" >/dev/null 2>&1 || true
}

reload_nginx_if_present() {
  if ! command -v nginx >/dev/null 2>&1; then
    return
  fi

  if nginx -t >/dev/null 2>&1; then
    systemctl restart nginx >/dev/null 2>&1 || true
  fi
}

print_uninstall_summary() {
  cat <<EOF

INFRA-AV uninstall completed.

Removed:
  $SERVICE_FILE
  $CRON_FILE
  $NGINX_SITE
  $NGINX_LINK
  $PAM_SERVICE_FILE
  $ENV_DIR
  $DATA_DIR
  $LOG_DIR
  $DEPLOY_FRONTEND_DIR
  $INSTALL_BIN_DIR

Restored:
  $FRESHCLAM_CONFIG_FILE

EOF
}

# Remove only the regenerable service artifacts (systemd unit, cron, nginx site,
# PAM policy, deployed frontend + binary). Deliberately PRESERVES $ENV_DIR (JWT
# secret + users.json), $DATA_DIR (scan history, quarantine) and $LOG_DIR, so an
# install-over-existing (reinstall/upgrade) is non-destructive.
remove_service_artifacts() {
  systemctl disable --now infra-av-backend.service >/dev/null 2>&1 || true
  rm -f "$SERVICE_FILE"
  systemctl daemon-reload >/dev/null 2>&1 || true

  rm -f "$CRON_FILE"
  rm -f "$NGINX_LINK" "$NGINX_SITE"
  rm -f "$PAM_SERVICE_FILE"
  rm -rf "$DEPLOY_FRONTEND_DIR"
  rm -rf "$INSTALL_BIN_DIR"
}

# Full teardown, INCLUDING all persistent state. Only invoked for an explicit
# `uninstall`, never for a reinstall.
uninstall_existing_install() {
  remove_service_artifacts
  rm -rf "$ENV_DIR" "$DATA_DIR" "$LOG_DIR"

  restore_freshclam_config
  reload_nginx_if_present
}

install_rust() {
  if [[ ! -x "${RUST_ENV_FILE%/*}/bin/cargo" ]]; then
    curl https://sh.rustup.rs -sSf | sh -s -- -y --profile minimal
  fi
  # shellcheck disable=SC1090
  source "$RUST_ENV_FILE"
  local minimum current
  minimum="$(sed -n 's/^rust-version = "\([0-9.]*\)"$/\1/p' "$BACKEND_DIR/Cargo.toml")"
  [[ -n "$minimum" ]] || { echo "Missing backend rust-version" >&2; return 1; }
  current="$(rustc --version | awk '{print $2}')"
  if ! printf '%s\n' "$minimum" "$current" | sort -V -C; then
    rustup toolchain install "$minimum" --profile minimal --no-self-update
    export RUSTUP_TOOLCHAIN="$minimum"
  fi
}

check_frontend_tree() {
  if [[ ! -d "$FRONTEND_DIR" ]]; then
    echo "Missing frontend directory: $FRONTEND_DIR" >&2
    exit 1
  fi
  if [[ ! -f "$FRONTEND_DIR/logo.png" ]]; then
    echo "Missing frontend logo asset: $FRONTEND_DIR/logo.png" >&2
    exit 1
  fi
  if [[ ! -d "$BACKEND_DIR" ]]; then
    echo "Missing backend directory: $BACKEND_DIR" >&2
    exit 1
  fi
}

ensure_generated_values() {
  if [[ -f "$ENV_FILE" ]]; then
    if [[ -z "$JWT_SECRET" ]]; then
      local mode
      mode="$(stat -Lc %a -- "$ENV_FILE")"
      if [[ "$(stat -Lc %u -- "$ENV_FILE")" != "$EUID" ]] || (( (8#$mode & 077) != 0 )); then
        echo "The previous native signing key may have been exposed. Set a fresh INFRA_AV_JWT_SECRET after coordinating with its consumers. Rotation requires native users to sign in again." >&2
      fi
      JWT_SECRET="$(sed -n 's/^INFRA_AV_JWT_SECRET=//p' "$ENV_FILE" | head -n 1)"
    fi
    if [[ -z "$DEFAULT_ROLE" ]]; then
      DEFAULT_ROLE="$(sed -n 's/^INFRA_AV_DEFAULT_ROLE=//p' "$ENV_FILE" | head -n 1)"
      if [[ "$DEFAULT_ROLE" == admin ]]; then
        echo "The stored PAM default grants admin to unlisted users. Set INFRA_AV_DEFAULT_ROLE=member to limit new sign-ins." >&2
      fi
    fi
  fi
  DEFAULT_ROLE="${DEFAULT_ROLE:-member}"
  if [[ -z "$ALLOW_DEVICE_SCANS" && -f "$ENV_FILE" ]]; then
    ALLOW_DEVICE_SCANS="$(sed -n 's/^INFRA_AV_ALLOW_DEVICE_SCANS=//p' "$ENV_FILE" | head -n 1)"
    # The old installer wrote 1 by default. Migrate that once; afterwards a 1
    # in the file was set by an administrator and stays.
    if [[ "$ALLOW_DEVICE_SCANS" == 1 && ! -e "$(device_scans_marker)" ]]; then
      ALLOW_DEVICE_SCANS=0
      echo "Device scans: INFRA_AV_ALLOW_DEVICE_SCANS changed from 1 (the previous installer default) to 0 in $ENV_FILE. To scan block devices (administrators only), set it to 1 again or run the installer with INFRA_AV_ALLOW_DEVICE_SCANS=1; that choice is kept." >&2
    fi
  fi
  ALLOW_DEVICE_SCANS="${ALLOW_DEVICE_SCANS:-0}"
  if [[ -z "$JWT_SECRET" ]]; then
    JWT_SECRET="$(openssl rand -hex 32)"
  fi

  if [[ -z "$ADMIN_USER" ]]; then
    ADMIN_USER="admin"
  fi
}

read_existing_fallback_username() {
  if [[ ! -f "$USERS_FILE" ]]; then
    return 1
  fi

  sed -n 's/^[[:space:]]*"username":[[:space:]]*"\([^"]*\)".*$/\1/p' "$USERS_FILE" | head -n 1
}

generate_admin_password() {
  openssl rand -base64 24 | tr -d '\n' | tr '/+' 'AB' | cut -c1-20
}

build_backend() {
  bash "$PROJECT_ROOT/scripts/version.sh" check
  # shellcheck disable=SC1090
  source "$RUST_ENV_FILE"
  pushd "$BACKEND_DIR" >/dev/null
  cargo build --locked --release
  popd >/dev/null
}

build_frontend() {
  python3 "$FRONTEND_DIR/src/vantage-design/verify.py" --check
  pushd "$FRONTEND_DIR" >/dev/null
  npm ci --include=dev --no-audit --no-fund --loglevel=error
  BROWSERSLIST_IGNORE_OLD_DATA=1 VITE_API_BASE="" npm run build
  popd >/dev/null
}

# Independent backend and UI builds must overlap, including native installs.
# Keep one private source snapshot, per-target logs and a complete wait barrier.
build_native_parallel() {
  AV_NATIVE_BUILD_DIR="$(mktemp -d "${TMPDIR:-/var/tmp}/infra-av-native-builds.XXXXXX")"
  printf '[antivirus] Building backend and frontend in parallel; logs: %s\n' "$AV_NATIVE_BUILD_DIR"
  local coordinator status=0 interrupted=0 saved_int saved_term
  saved_int="$(trap -p INT)"
  saved_term="$(trap -p TERM)"
  # An async coordinator lets this shell catch signals while waiting. The first
  # interrupt suppresses further interrupts until the coordinator reaps every
  # compiler; return its signal status so main cannot enter deployment.
  trap 'interrupted=130; trap "" INT TERM' INT
  trap 'interrupted=143; trap "" INT TERM' TERM
  (
    live_source="$PROJECT_ROOT"
    local -a excludes=(--exclude=.git --exclude=target --exclude=node_modules
      --exclude=dist --exclude=.version.lock --exclude=__pycache__)
    local -a pids=() names=(backend frontend)
    local i rc changes failed=0
    wait_native_builds() {
      for i in "${!pids[@]}"; do
        rc=0
        wait "${pids[$i]}" || rc=$?
        printf '%s\n' "$rc" >"$AV_NATIVE_BUILD_DIR/${names[$i]}.status"
        if (( rc )); then
          failed=1
          printf '[antivirus] %s failed; see %s/%s.log\n' "${names[$i]}" "$AV_NATIVE_BUILD_DIR" "${names[$i]}" >&2
        fi
      done
      pids=()
    }
    cleanup_native_builds() {
      local status=$?
      trap - EXIT
      trap '' INT TERM
      wait_native_builds
      rm -rf -- "$AV_NATIVE_BUILD_DIR/source"
      exit "$status"
    }
    trap cleanup_native_builds EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    mkdir -p "$AV_NATIVE_BUILD_DIR/source" "$AV_NATIVE_BUILD_DIR/artifacts"
    rsync -a "${excludes[@]}" "$live_source/" "$AV_NATIVE_BUILD_DIR/source/" || exit 1
    PROJECT_ROOT="$AV_NATIVE_BUILD_DIR/source"
    BACKEND_DIR="$PROJECT_ROOT/backend"
    FRONTEND_DIR="$PROJECT_ROOT/frontend"
    unset CARGO_TARGET_DIR
    (trap - EXIT; build_backend) >"$AV_NATIVE_BUILD_DIR/backend.log" 2>&1 & pids+=("$!")
    (trap - EXIT; build_frontend) >"$AV_NATIVE_BUILD_DIR/frontend.log" 2>&1 & pids+=("$!")
    wait_native_builds
    (( failed == 0 )) || exit 1
    changes="$(rsync -anrc --omit-dir-times --delete --itemize-changes "${excludes[@]}" "$live_source/" "$PROJECT_ROOT/")" || exit 1
    if [[ -n "$changes" ]]; then
      printf '[antivirus] Sources changed during the build; retry before deploying.\n' >&2
      exit 1
    fi
    install -m 0755 "$BACKEND_DIR/target/release/infra-av-backend" "$AV_NATIVE_BUILD_DIR/artifacts/backend" || exit 1
    cp -a "$FRONTEND_DIR/dist" "$AV_NATIVE_BUILD_DIR/artifacts/frontend"
  ) &
  coordinator=$!
  wait "$coordinator" || status=$?
  if (( interrupted )); then
    wait "$coordinator" || true
    status="$interrupted"
  fi
  if [[ -n "$saved_int" ]]; then eval "$saved_int"; else trap - INT; fi
  if [[ -n "$saved_term" ]]; then eval "$saved_term"; else trap - TERM; fi
  return "$status"
}

deploy_backend() {
  # Publish the verified staging artifact before removing temporary output.
  install -d -m 755 "$INSTALL_BIN_DIR"
  install -m 755 "${AV_NATIVE_BUILD_DIR:?Build artifacts first}/artifacts/backend" "$INSTALLED_BINARY"
}

deploy_frontend() {
  mkdir -p "$(dirname "$DEPLOY_FRONTEND_DIR")"
  rm -rf "$DEPLOY_FRONTEND_DIR"
  cp -a "${AV_NATIVE_BUILD_DIR:?Build artifacts first}/artifacts/frontend" "$DEPLOY_FRONTEND_DIR"
  rm -f "$DEPLOY_FRONTEND_DIR/favicon.ico"
}

build_cors_origins() {
  local origins=(
    "http://localhost:8080"
    "http://127.0.0.1:8080"
    "https://localhost:$NGINX_PORT"
    "https://127.0.0.1:$NGINX_PORT"
  )

  if [[ "$SERVER_NAME" != "_" && -n "$SERVER_NAME" ]]; then
    origins+=("https://$SERVER_NAME:$NGINX_PORT")
  fi

  local IFS=,
  printf '%s' "${origins[*]}"
}

# Publish a complete root-only file without inheriting an existing file's mode.
write_private_file() (
  local temporary
  temporary="$(mktemp -- "$ENV_DIR/.credential.XXXXXXXX")" || return 1
  trap 'rm -f -- "$temporary"' EXIT
  cat >"$temporary" && mv -fT -- "$temporary" "$1"
)

write_env_file() {
  mkdir -p -m 0750 -- "$ENV_DIR"
  local mode
  mode="$(stat -c %a -- "$ENV_DIR")"
  if [[ -L "$ENV_DIR" || "$(stat -c %u -- "$ENV_DIR")" != "$EUID" ]] || (( (8#$mode & 022) != 0 )); then
    echo "Credential directory must be owned by root and writable only by root: $ENV_DIR" >&2
    return 1
  fi
  mkdir -p "$DATA_DIR" "$LOG_DIR"
  local cors_origins
  cors_origins="$(build_cors_origins)"

  write_private_file "$ENV_FILE" <<EOF
INFRA_AV_PROJECT_ROOT=$PROJECT_ROOT
INFRA_AV_HOST=$BACKEND_HOST
INFRA_AV_PORT=$BACKEND_PORT
INFRA_AV_JWT_SECRET=$JWT_SECRET
INFRA_AV_DATA_DIR=$DATA_DIR
INFRA_AV_PAM_SERVICE=$PAM_SERVICE
INFRA_AV_DEFAULT_ROLE=$DEFAULT_ROLE
INFRA_AV_USERS_FILE=$USERS_FILE
INFRA_AV_CLAMSCAN_BIN=/usr/bin/clamscan
INFRA_AV_FRESHCLAM_BIN=/usr/bin/freshclam
INFRA_AV_ALLOWED_SCAN_ROOTS=$ALLOWED_SCAN_ROOTS
INFRA_AV_ALLOWED_WRITE_ROOTS=$DATA_DIR/quarantine
INFRA_AV_ALLOWED_DATABASE_ROOTS=/var/lib/clamav,/usr/local/share/clamav
INFRA_AV_ALLOW_DEVICE_SCANS=$ALLOW_DEVICE_SCANS
INFRA_AV_CORS_ORIGINS=$cors_origins
EOF
  if [[ ! -e "$(device_scans_marker)" ]]; then
    write_private_file "$(device_scans_marker)" <<<"device scan default migrated $(date -u +%Y-%m-%dT%H:%M:%SZ); INFRA_AV_ALLOW_DEVICE_SCANS=$ALLOW_DEVICE_SCANS"
  fi
}

bootstrap_admin_user() {
  local should_replace=0

  if [[ -v INFRA_AV_ADMIN_USER || -v INFRA_AV_ADMIN_PASSWORD || ! -f "$USERS_FILE" ]]; then
    should_replace=1
  fi

  if [[ "$should_replace" -eq 0 ]]; then
    local existing_user
    # Earlier installers sometimes published the password hashes as mode 0644.
    if [[ "$(stat -c %a -- "$USERS_FILE")" != 600 || "$(stat -c %u -- "$USERS_FILE")" != "$EUID" ]]; then
      write_private_file "$USERS_FILE" <"$USERS_FILE"
    fi
    existing_user="$(read_existing_fallback_username || true)"
    if [[ -n "$existing_user" ]]; then
      ADMIN_USER="$existing_user"
    fi
    FALLBACK_ACCOUNT_MODE="reused"
    FALLBACK_PASSWORD_SUMMARY="unchanged existing value"
    return
  fi

  local generated_file=""
  if [[ -z "$ADMIN_PASSWORD" ]]; then
    ADMIN_PASSWORD="$(generate_admin_password)"
    generated_file="$(mktemp -- "$ENV_DIR/bootstrap-password.XXXXXXXX")"
    printf '%s\n' "$ADMIN_PASSWORD" >"$generated_file"
    FALLBACK_PASSWORD_SUMMARY="retrieve from $generated_file as root"
  else
    FALLBACK_PASSWORD_SUMMARY="operator supplied"
  fi

  if ! printf '%s' "$ADMIN_PASSWORD" | "$INSTALLED_BINARY" bootstrap-user \
    --username "$ADMIN_USER" \
    --role admin \
    --output "$USERS_FILE"; then
    [[ -z "$generated_file" ]] || rm -f -- "$generated_file"
    return 1
  fi

  FALLBACK_ACCOUNT_MODE="created"
}

validate_pam_service_name() {
  if [[ ! "$PAM_SERVICE" =~ ^[A-Za-z0-9._-]+$ ]]; then
    echo "Invalid INFRA_AV_PAM_SERVICE value: $PAM_SERVICE" >&2
    exit 1
  fi
}

verify_pam_stack() {
  local required_files=(
    /etc/pam.d/common-auth
    /etc/pam.d/common-account
    /etc/pam.d/common-session-noninteractive
  )

  local path
  for path in "${required_files[@]}"; do
    if [[ ! -f "$path" ]]; then
      echo "Missing PAM stack file: $path" >&2
      echo "The system PAM runtime is incomplete. Ensure libpam-runtime is installed." >&2
      exit 1
    fi
  done
}

write_pam_service() {
  cat >"$PAM_SERVICE_FILE" <<EOF
# INFRA-AV PAM policy
auth      requisite pam_nologin.so
auth      include   common-auth
account   include   common-account
session   include   common-session-noninteractive
EOF

  chmod 644 "$PAM_SERVICE_FILE"
}

write_systemd_service() {
  cat >"$SERVICE_FILE" <<EOF
[Unit]
Description=INFRA-AV Rust backend
After=network.target

[Service]
Type=simple
WorkingDirectory=$DATA_DIR
EnvironmentFile=$ENV_FILE
ExecStart=$INSTALLED_BINARY server
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
}

write_cron_file() {
  cat >"$CRON_FILE" <<EOF
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/root/.cargo/bin

* * * * * root flock -n /var/lock/infra-av-worker.lock $INSTALLED_BINARY worker --once >> $LOG_DIR/worker-cron.log 2>&1
EOF

  if [[ "$ENABLE_FRESHCLAM_CRON" == "1" ]]; then
    cat >>"$CRON_FILE" <<EOF
17 */4 * * * root flock -n $FRESHCLAM_LOCK_FILE /usr/bin/freshclam --stdout >> $LOG_DIR/freshclam-cron.log 2>&1
EOF
  fi
}

ensure_port_is_free() {
  if ss -ltn "( sport = :$NGINX_PORT )" | tail -n +2 | grep -q .; then
    if [[ -f "$NGINX_SITE" ]] \
      && grep -Eq "listen[[:space:]]+$NGINX_PORT([[:space:]]+ssl)?;" "$NGINX_SITE" \
      && ss -ltnp "( sport = :$NGINX_PORT )" | grep -q nginx; then
      return
    fi

    echo "Port $NGINX_PORT is already in use. Set INFRA_AV_NGINX_PORT to another port." >&2
    exit 1
  fi
}

build_tls_san_list() {
  local san_entries=(
    "DNS:localhost"
    "IP:127.0.0.1"
  )
  local host_fqdn

  if [[ "$SERVER_NAME" != "_" && -n "$SERVER_NAME" ]]; then
    san_entries+=("DNS:$SERVER_NAME")
  fi

  host_fqdn="$(hostname -f 2>/dev/null || hostname 2>/dev/null || true)"
  if [[ -n "$host_fqdn" && "$host_fqdn" != "localhost" && "$host_fqdn" != "$SERVER_NAME" ]]; then
    san_entries+=("DNS:$host_fqdn")
  fi

  local IFS=,
  printf '%s' "${san_entries[*]}"
}

ensure_tls_certificate() {
  mkdir -p "$(dirname "$TLS_CERT_FILE")" "$(dirname "$TLS_KEY_FILE")"

  if [[ -f "$TLS_CERT_FILE" && -f "$TLS_KEY_FILE" ]]; then
    return
  fi

  if [[ -f "$TLS_CERT_FILE" || -f "$TLS_KEY_FILE" ]]; then
    echo "Both TLS certificate and key must exist together: $TLS_CERT_FILE / $TLS_KEY_FILE" >&2
    exit 1
  fi

  local common_name="127.0.0.1"
  if [[ "$SERVER_NAME" != "_" && -n "$SERVER_NAME" ]]; then
    common_name="$SERVER_NAME"
  fi

  local openssl_config
  openssl_config="$(mktemp)"
  cat >"$openssl_config" <<EOF
[req]
default_bits = 4096
distinguished_name = req_distinguished_name
x509_extensions = v3_req
prompt = no

[req_distinguished_name]
CN = $common_name
O = INFRA-AV

[v3_req]
subjectAltName = $(build_tls_san_list)
keyUsage = digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
EOF

  if ! openssl req \
    -x509 \
    -nodes \
    -newkey rsa:4096 \
    -sha256 \
    -days "$TLS_CERT_DAYS" \
    -keyout "$TLS_KEY_FILE" \
    -out "$TLS_CERT_FILE" \
    -config "$openssl_config" >/dev/null 2>&1; then
    rm -f "$openssl_config"
    echo "Failed to generate the INFRA-AV TLS certificate." >&2
    exit 1
  fi

  rm -f "$openssl_config"
  chmod 600 "$TLS_KEY_FILE"
  chmod 644 "$TLS_CERT_FILE"
}

write_nginx_site() {
  ensure_port_is_free
  ensure_tls_certificate

  cat >"$NGINX_SITE" <<EOF
server {
    listen $NGINX_PORT ssl;
    server_name $SERVER_NAME;

    ssl_certificate $TLS_CERT_FILE;
    ssl_certificate_key $TLS_KEY_FILE;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_session_timeout 1d;
    ssl_session_cache shared:INFRAAVSSL:10m;

    error_page 497 =307 https://\$host:\$server_port\$request_uri;

    add_header Strict-Transport-Security "max-age=31536000" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header Referrer-Policy "no-referrer" always;

    root $DEPLOY_FRONTEND_DIR;
    index index.html;

    location /api {
        proxy_pass http://$BACKEND_HOST:$BACKEND_PORT/api;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
    }

    location = /favicon.ico {
        access_log off;
        log_not_found off;
        return 204;
    }

    location / {
        try_files \$uri \$uri/ /index.html;
    }
}
EOF

  ln -sf "$NGINX_SITE" "$NGINX_LINK"
  nginx -t
}

enable_services() {
  systemctl daemon-reload
  systemctl enable --now infra-av-backend.service
  systemctl restart infra-av-backend.service
  systemctl enable --now cron
  if [[ "$STANDALONE_FRONT" == 1 ]]; then
    systemctl enable --now nginx
    systemctl restart nginx
  fi
}

warm_up_clamav() {
  flock -n "$FRESHCLAM_LOCK_FILE" freshclam --stdout >/dev/null
}

json_query() {
  local path="$1"
  JSON_QUERY_PATH="$path" node -e '
const fs = require("fs");
const path = process.env.JSON_QUERY_PATH.split(".");
let value = JSON.parse(fs.readFileSync(0, "utf8"));
for (const part of path) {
  value = value?.[part];
}
if (value === undefined || value === null) {
  process.exit(1);
}
if (typeof value === "object") {
  process.stdout.write(JSON.stringify(value));
} else {
  process.stdout.write(String(value));
}
'
}

verify_installation() {
  local required_commands=(
    cargo
    clamscan
    curl
    freshclam
    flock
    lsblk
    nginx
    node
    npm
    openssl
  )
  local command_name
  for command_name in "${required_commands[@]}"; do
    if ! command -v "$command_name" >/dev/null 2>&1; then
      echo "Missing required command after installation: $command_name" >&2
      exit 1
    fi
  done

  local required_files=(
    "$INSTALLED_BINARY"
    "$ENV_FILE"
    "$USERS_FILE"
    "$SERVICE_FILE"
    "$CRON_FILE"
    "$PAM_SERVICE_FILE"
  )
  # The standalone nginx front's artifacts only exist when it is installed.
  if [[ "$STANDALONE_FRONT" == 1 ]]; then
    required_files+=("$NGINX_SITE" "$TLS_CERT_FILE" "$TLS_KEY_FILE")
  fi
  local path
  for path in "${required_files[@]}"; do
    if [[ ! -e "$path" ]]; then
      echo "Missing required installed file: $path" >&2
      exit 1
    fi
  done

  verify_pam_stack

  if ! systemctl is-active --quiet infra-av-backend.service; then
    echo "infra-av-backend.service is not active after installation." >&2
    exit 1
  fi

  if [[ "$STANDALONE_FRONT" == 1 ]]; then
    if ! systemctl is-active --quiet nginx; then
      echo "nginx is not active after installation." >&2
      exit 1
    fi
  fi

  if ! systemctl is-active --quiet cron; then
    echo "cron is not active after installation." >&2
    exit 1
  fi

  if [[ "$STANDALONE_FRONT" == 1 ]]; then
    verify_frontend
  fi

  if ! curl -fsS "http://127.0.0.1:$BACKEND_PORT/api" \
    -H 'Content-Type: application/json' \
    -d '{"action":"health.check","payload":{}}' >/dev/null; then
    echo "Backend API health check failed on http://127.0.0.1:$BACKEND_PORT/api." >&2
    exit 1
  fi

  verify_authentication
}

verify_frontend() {
  local tls_host="${SERVER_NAME:-localhost}"
  if [[ "$tls_host" == "_" ]]; then tls_host=localhost; fi
  local -a curl_options=(--disable --noproxy '*' --silent --show-error
    --cacert "$TLS_CERT_FILE" --connect-to "$tls_host:$NGINX_PORT:127.0.0.1:$NGINX_PORT")
  if ! curl "${curl_options[@]}" --fail "https://$tls_host:$NGINX_PORT/" >/dev/null; then
    echo "HTTPS frontend verification failed for $tls_host using $TLS_CERT_FILE." >&2
    return 1
  fi
  if [[ "$(curl "${curl_options[@]}" -o /dev/null -w '%{http_code}' "https://$tls_host:$NGINX_PORT/favicon.ico")" != "204" ]]; then
    echo "Favicon removal check failed: expected HTTPS /favicon.ico to return 204." >&2
    return 1
  fi
}

verify_authentication() {
  # Authenticated checks need a password we know. When the installer REUSED a pre-existing
  # admin account (FALLBACK_ACCOUNT_MODE=reused) its password is unknown — ADMIN_PASSWORD
  # is empty — so logging in would fail with HTTP 400. The health check above already
  # proves the backend is up; skip the authenticated probes in that case.
  if [[ "$FALLBACK_ACCOUNT_MODE" != "created" || -z "$ADMIN_PASSWORD" ]]; then
    echo "Admin account reused (password preserved); skipping authenticated verification probes." >&2
    return
  fi

  local login_json token browse_json signatures_json
  login_json="$(
    printf '%s' "$ADMIN_PASSWORD" |
      node -e 'const password = require("node:fs").readFileSync(0, "utf8");
        process.stdout.write(JSON.stringify({ action: "auth.login", payload: { username: process.argv[1], password } }));' -- "$ADMIN_USER" |
      curl --disable --noproxy '*' -fsS "http://127.0.0.1:$BACKEND_PORT/api" -H 'Content-Type: application/json' --data-binary @-
  )"
  token="$(printf '%s' "$login_json" | json_query "data.token")"
  if [[ -z "$token" ]]; then
    echo "Backend login verification failed." >&2
    exit 1
  fi

  browse_json="$(
    authenticated_probe "$token" '{"action":"scan.browse","payload":{"scanType":"directory"}}'
  )"
  if [[ "$(printf '%s' "$browse_json" | json_query "data.entries.length")" -lt 1 ]]; then
    echo "Scan target browser verification failed: no directory roots were returned." >&2
    exit 1
  fi

  if [[ "$ALLOW_DEVICE_SCANS" == "1" ]]; then
    browse_json="$(
      authenticated_probe "$token" '{"action":"scan.browse","payload":{"scanType":"device"}}'
    )"
    printf '%s' "$browse_json" | json_query "data.entries.length" >/dev/null || {
      echo "Device browser verification failed." >&2
      exit 1
    }
  fi

  signatures_json="$(
    authenticated_probe "$token" '{"action":"signatures.update","payload":{}}'
  )"
  if [[ "$(printf '%s' "$signatures_json" | json_query "data.exitCode")" != "0" ]]; then
    echo "Signature update verification failed." >&2
    exit 1
  fi
}

authenticated_probe() {
  printf 'Authorization: Bearer %s\n' "$1" |
    curl --disable --noproxy '*' -fsS "http://127.0.0.1:$BACKEND_PORT/api" -H 'Content-Type: application/json' -H @- -d "$2"
}

fix_project_permissions() {
  chown -R "$SOURCE_OWNER" "$PROJECT_ROOT"
}

display_web_host() {
  if [[ "$SERVER_NAME" != "_" && -n "$SERVER_NAME" ]]; then
    printf '%s' "$SERVER_NAME"
    return
  fi

  printf '%s' "127.0.0.1"
}

print_summary() {
  local web_host
  web_host="$(display_web_host)"

  local web_access tls_summary front_service
  if [[ "$STANDALONE_FRONT" == 1 ]]; then
    web_access="Web UI (HTTPS only): https://$web_host:$NGINX_PORT/"
    tls_summary="TLS files:
  Certificate: $TLS_CERT_FILE
  Private key: $TLS_KEY_FILE
"
    front_service="  $NGINX_SITE
"
  else
    web_access="Web UI: the unified MUUUUI shell on https://<host>:31337/ (INFRA-AV tab). The standalone nginx front was removed."
    tls_summary=""
    front_service=""
  fi

  cat <<EOF

INFRA-AV installation completed.

Usage:
  $web_access

Authentication:
  PAM service:         $PAM_SERVICE
  System login:        use your Linux username and password
  Local fallback user: $ADMIN_USER
  Local fallback pass: $FALLBACK_PASSWORD_SUMMARY
  Update signatures:   use the frontend button or run sudo /usr/bin/freshclam --stdout

Frontend Features:
  Target selection:    explorer-style browser for files, folders, and devices
  Scan controls:       pause, resume, and stop on live clamscan processes

Ports:
  backend internal API: $BACKEND_HOST:$BACKEND_PORT/tcp

Backend API:
  Direct internal URL: http://$BACKEND_HOST:$BACKEND_PORT/api

${tls_summary}Service files:
  $SERVICE_FILE
  $CRON_FILE
${front_service}  $PAM_SERVICE_FILE
  $ENV_FILE

Installed binary:
  $INSTALLED_BINARY

Maintenance:
  Reinstall (keeps data):  ./installer.sh
  Uninstall + purge data:  ./installer.sh uninstall

EOF
}

main() {
  elevate_if_needed "$@"
  require_root
  if [[ -L /var/lib/vantage-containers/platform/antivirus/current ]]; then
    printf '%s\n' '[antivirus] Antivirus uses the container deployment. Use this installer with --containers --apply or --containers --status.' >&2
    exit 2
  fi
  # One installation at a time (the shared helper): started on its own, this
  # takes the platform's installation lock, publishes a run record that MUUUUI
  # Admin -> Updates shows and, when it succeeds, records the installed version
  # as the platform installer does; under the platform installer it inherits.
  case "$INSTALL_MODE" in
    install) vantage_install_begin --record antivirus || exit 1 ;;
    uninstall|--uninstall) vantage_install_begin antivirus || exit 1 ;;
  esac
  register_installer_cleanup
  if [[ "$INSTALL_MODE" == "uninstall" || "$INSTALL_MODE" == "--uninstall" ]]; then
    uninstall_existing_install
    fix_project_permissions
    print_uninstall_summary
    return
  fi
  if [[ "$INSTALL_MODE" != "install" ]]; then
    echo "Unsupported installer mode: $INSTALL_MODE" >&2
    exit 1
  fi
  vantage_step 1 11 'sign-in helper and generated values'
  ensure_infrauth_helper
  check_frontend_tree
  validate_pam_service_name
  ensure_generated_values
  vantage_step 2 11 'system packages'
  install_packages
  verify_pam_stack
  vantage_step 3 11 'Rust toolchain'
  install_rust
  vantage_step 4 11 'building backend and web interface in parallel'
  build_native_parallel
  remove_service_artifacts
  vantage_step 5 11 'installing the backend'
  deploy_backend
  vantage_step 6 11 'installing the web interface'
  if [[ "$STANDALONE_FRONT" == 1 ]]; then deploy_frontend; fi
  rm -rf -- "$AV_NATIVE_BUILD_DIR/artifacts"
  vantage_step 7 11 'configuration and administrator'
  write_freshclam_config
  write_env_file
  bootstrap_admin_user
  write_pam_service
  vantage_step 8 11 'services and schedules'
  write_systemd_service
  write_cron_file
  if [[ "$STANDALONE_FRONT" == 1 ]]; then write_nginx_site; fi
  vantage_step 9 11 'virus signatures'
  warm_up_clamav
  vantage_step 10 11 'starting the services'
  enable_services
  vantage_step 11 11 'checking the installation'
  verify_installation
  fix_project_permissions
  vantage_progress_done 'Antivirus installed'
  print_summary
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
