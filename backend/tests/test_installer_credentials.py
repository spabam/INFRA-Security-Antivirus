# Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com
"""Native installer credential handoff with a temporary configuration and offline probes."""

import json
import os
import ssl
from pathlib import Path
import subprocess
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer


INSTALLER = Path(__file__).resolve().parents[2] / "installer.sh"
INITIALIZE = '''
source "$INSTALLER"
ENV_DIR="$PWD/config"
ENV_FILE="$ENV_DIR/backend.env"
USERS_FILE="$ENV_DIR/users.json"
DATA_DIR="$PWD/data"
LOG_DIR="$PWD/log"
'''


class InstallerCredentials(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)

    def shell(self, script, *, check=True):
        return subprocess.run(
            ["bash", "-c", INITIALIZE + script], cwd=self.root,
            env={"PATH": os.environ["PATH"], "INSTALLER": str(INSTALLER)},
            text=True, capture_output=True, check=check,
        )

    def test_signing_file_and_pam_policy_survive_upgrade(self):
        self.shell("umask 000\nensure_generated_values\nwrite_env_file")
        config = self.root / "config/backend.env"
        initial = config.read_text()
        self.assertIn("INFRA_AV_DEFAULT_ROLE=member\n", initial)
        self.assertEqual(config.stat().st_mode & 0o777, 0o600)
        existing = initial.replace("DEFAULT_ROLE=member", "DEFAULT_ROLE=admin")
        config.write_text(existing)
        config.chmod(0o644)
        result = self.shell("ensure_generated_values\nwrite_env_file")
        self.assertIn("previous native signing key", result.stderr)
        self.assertEqual(config.read_text(), existing)
        self.assertEqual(config.stat().st_mode & 0o777, 0o600)
        self.shell('DEFAULT_ROLE=member\nJWT_SECRET=fixture-replacement\nensure_generated_values\nwrite_env_file')
        self.assertIn("INFRA_AV_DEFAULT_ROLE=member\n", config.read_text())
        self.assertIn("INFRA_AV_JWT_SECRET=fixture-replacement\n", config.read_text())

    def test_device_scans_are_off_on_fresh_installs_and_kept_on_upgrade(self):
        config = self.root / "config/backend.env"
        self.shell("ensure_generated_values\nwrite_env_file")
        self.assertIn("INFRA_AV_ALLOW_DEVICE_SCANS=0\n", config.read_text())
        config.write_text(config.read_text().replace("ALLOW_DEVICE_SCANS=0", "ALLOW_DEVICE_SCANS=1"))
        self.shell("ensure_generated_values\nwrite_env_file")
        self.assertIn("INFRA_AV_ALLOW_DEVICE_SCANS=1\n", config.read_text())
        self.shell("ALLOW_DEVICE_SCANS=0\nensure_generated_values\nwrite_env_file")
        self.assertIn("INFRA_AV_ALLOW_DEVICE_SCANS=0\n", config.read_text())

    def test_the_old_device_scan_default_is_migrated_once(self):
        config = self.root / "config/backend.env"
        marker = self.root / "config/.device-scans-default-0"
        # An install by the previous installer: 1 by default, no marker.
        self.shell("ALLOW_DEVICE_SCANS=1\nensure_generated_values\nwrite_env_file")
        marker.unlink()
        result = self.shell("ensure_generated_values\nwrite_env_file")
        self.assertIn("INFRA_AV_ALLOW_DEVICE_SCANS=0\n", config.read_text())
        self.assertIn("changed from 1 (the previous installer default) to 0", result.stderr)
        self.assertTrue(marker.is_file())
        self.assertEqual(marker.stat().st_mode & 0o777, 0o600)
        # An administrator re-enables device scans: kept from now on.
        config.write_text(config.read_text().replace("ALLOW_DEVICE_SCANS=0", "ALLOW_DEVICE_SCANS=1"))
        for _ in range(2):
            result = self.shell("ensure_generated_values\nwrite_env_file")
            self.assertIn("INFRA_AV_ALLOW_DEVICE_SCANS=1\n", config.read_text())
            self.assertNotIn("changed from 1", result.stderr)

    def test_build_uses_a_supported_rust_toolchain(self):
        result = self.shell('''
mkdir -p toolchain/bin
touch toolchain/env toolchain/bin/cargo
chmod 0700 toolchain/bin/cargo
RUST_ENV_FILE="$PWD/toolchain/env"
rustup() { printf '%s\\n' "$*"; }
rustc() { printf 'rustc %s\\n' "$active"; }
for active in 1.88.0 1.89.0 1.95.0; do
  unset RUSTUP_TOOLCHAIN
  install_rust
  echo "$active: ${RUSTUP_TOOLCHAIN:-existing}"
done
''')
        self.assertEqual(result.stdout.splitlines(), [
            "toolchain install 1.89 --profile minimal --no-self-update",
            "1.88.0: 1.89", "1.89.0: existing", "1.95.0: existing",
        ])

    def test_frontend_verifies_the_configured_hostname_and_certificate(self):
        for name in ("fixture.test", "other.test"):
            subprocess.run([
                "openssl", "req", "-x509", "-nodes", "-newkey", "ec",
                "-pkeyopt", "ec_paramgen_curve:prime256v1", "-days", "1",
                "-subj", f"/CN={name}", "-addext", f"subjectAltName=DNS:{name}",
                "-keyout", f"{name}.key", "-out", f"{name}.crt",
            ], cwd=self.root, capture_output=True, check=True)

        class Frontend(BaseHTTPRequestHandler):
            def handle(self):
                try:
                    super().handle()
                except (ConnectionError, ssl.SSLEOFError):
                    pass  # A client rejecting the certificate closes before its GET.

            def do_GET(self):
                self.send_response(204 if self.path == "/favicon.ico" else 200)
                self.send_header("Content-Length", "0")
                self.end_headers()

            def log_message(self, *args):
                pass

        with HTTPServer(("127.0.0.1", 0), Frontend) as server:
            ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            ctx.load_cert_chain(self.root / "fixture.test.crt", self.root / "fixture.test.key")
            server.socket = ctx.wrap_socket(server.socket, server_side=True)
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                for name, cert, succeeds in [
                    ("fixture.test", "fixture.test", True),
                    ("other.test", "fixture.test", False),
                    ("fixture.test", "other.test", False),
                ]:
                    with self.subTest(name=name, cert=cert):
                        result = self.shell(
                            f'SERVER_NAME={name} NGINX_PORT={server.server_port} '
                            f'TLS_CERT_FILE={cert}.crt verify_frontend', check=False,
                        )
                        self.assertEqual(result.returncode == 0, succeeds, result.stderr)
            finally:
                server.shutdown()
                thread.join()

    def test_generated_password_is_handed_off_privately(self):
        result = self.shell('''
ensure_generated_values
write_env_file
mock_bootstrap() {
  printf '%s\\n' "$@" >"$PWD/bootstrap-args"
  cat >"$PWD/bootstrap-stdin"
  printf '[{"username":"admin"}]\\n' >"$USERS_FILE"
}
INSTALLED_BINARY=mock_bootstrap
bootstrap_admin_user
print_summary
chmod 0644 "$USERS_FILE"
bootstrap_admin_user
''')
        secret = (self.root / "bootstrap-stdin").read_text()
        self.assertTrue(secret)
        self.assertNotIn(secret, result.stdout + result.stderr)
        self.assertNotIn(secret, (self.root / "bootstrap-args").read_text())
        receipt, = (self.root / "config").glob("bootstrap-password.*")
        self.assertIn(str(receipt), result.stdout)
        self.assertEqual(receipt.stat().st_mode & 0o777, 0o600)
        self.assertEqual(receipt.read_text(), secret + "\n")
        self.assertEqual((self.root / "config/users.json").stat().st_mode & 0o777, 0o600)

    def test_verification_pipes_json_and_bearer_header(self):
        password = 'quoted"\\ fixture\nsecond line'
        (self.root / "fixture").write_text(password)
        result = self.shell('''
ADMIN_PASSWORD="$(cat fixture)"
ADMIN_USER='-user"fixture'
ALLOW_DEVICE_SCANS=1
curl() {
  [[ "$1" == --disable && "$2" == --noproxy && "$3" == '*' ]] || return 1
  printf '%s\\n' "$@" >>curl-args
  if [[ " $* " == *" --data-binary @- "* ]]; then
    cat >login
    printf '%s' '{"data":{"token":"fixture-bearer"}}'
  else
    cat >>headers
    printf '%s' '{"data":{"exitCode":0,"entries":[1]}}'
  fi
}
verify_authentication
''')
        logged = (self.root / "curl-args").read_text() + result.stdout + result.stderr
        self.assertNotIn("fixture-bearer", logged)
        self.assertNotIn("second line", logged)
        login = json.loads((self.root / "login").read_text())
        self.assertEqual(login["payload"], {"username": '-user"fixture', "password": password})
        self.assertEqual((self.root / "headers").read_text().splitlines(),
                         ["Authorization: Bearer fixture-bearer"] * 3)


if __name__ == "__main__":
    unittest.main()
