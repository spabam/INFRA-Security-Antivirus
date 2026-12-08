# Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com
"""Native build barriers with fake compilers and real private source copies."""
import os
from pathlib import Path
import subprocess
import signal
import tempfile
import time
import unittest


INSTALLER = Path(__file__).resolve().parents[2] / "installer.sh"


class ParallelNativeBuilds(unittest.TestCase):
    def run_build(self, mode="ok"):
        with tempfile.TemporaryDirectory(prefix="av-build-test-") as directory:
            base = Path(directory)
            source = base / "checkout"
            (source / "backend").mkdir(parents=True)
            (source / "frontend").mkdir()
            (source / "VERSION").write_text("fixture-version\n")
            result = subprocess.run(["bash", "-c", r'''
source "$INSTALLER"
PROJECT_ROOT="$TEST_ROOT/checkout"
barrier() {
  touch "$TEST_ROOT/$1.started"
  for attempt in {1..200}; do
    [[ ! -f "$TEST_ROOT/backend.started" || ! -f "$TEST_ROOT/frontend.started" ]] || return 0
    sleep 0.01
  done
  return 9
}
build_backend() {
  barrier backend || return
  [[ "$TEST_MODE" != failure ]] || return 7
  mkdir -p "$BACKEND_DIR/target/release"
  printf '#!/bin/sh\necho fixture\n' >"$BACKEND_DIR/target/release/infra-av-backend"
  if [[ "$TEST_MODE" == generated ]]; then touch -m -d '@946684800' "$BACKEND_DIR"; fi
  touch "$TEST_ROOT/backend.finished"
}
build_frontend() {
  barrier frontend || return
  if [[ "$TEST_MODE" == drift ]]; then echo changed >>"$TEST_ROOT/checkout/VERSION"; fi
  mkdir -p "$FRONTEND_DIR/dist"
  printf 'fixture interface\n' >"$FRONTEND_DIR/dist/index.html"
  if [[ "$TEST_MODE" == generated ]]; then touch -m -d '@946684800' "$FRONTEND_DIR"; fi
  touch "$TEST_ROOT/frontend.finished"
}
build_native_parallel
INSTALL_BIN_DIR="$TEST_ROOT/installed-bin"
INSTALLED_BINARY="$INSTALL_BIN_DIR/infra-av-backend"
DEPLOY_FRONTEND_DIR="$TEST_ROOT/installed-web"
deploy_backend
deploy_frontend
'''], env=dict(os.environ, INSTALLER=str(INSTALLER), TEST_ROOT=str(base),
               TMPDIR=str(base), TEST_MODE=mode), capture_output=True, text=True, timeout=10)
            logs = next(base.glob("infra-av-native-builds.*"))
            self.assertTrue((base / "backend.started").exists())
            self.assertTrue((base / "frontend.started").exists())
            self.assertTrue((base / "frontend.finished").exists())
            self.assertFalse((logs / "source").exists())
            self.assertFalse((source / "backend/target").exists())
            self.assertFalse((source / "frontend/dist").exists())
            self.assertEqual((logs / "frontend.status").read_text(), "0\n")
            if mode in ("ok", "generated"):
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertTrue((logs / "artifacts/backend").is_file())
                self.assertTrue((logs / "artifacts/frontend/index.html").is_file())
                self.assertTrue((base / "installed-bin/infra-av-backend").is_file())
                self.assertEqual((base / "installed-web/index.html").read_text(), "fixture interface\n")
            else:
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse((logs / "artifacts/backend").exists())
                self.assertFalse((base / "installed-bin").exists())
                if mode == "failure":
                    self.assertEqual((logs / "backend.status").read_text(), "7\n")
                else:
                    self.assertIn("Sources changed", result.stderr)

    def test_independent_compilers_start_before_either_finishes(self):
        self.run_build()

    def test_generated_output_directory_times_do_not_count_as_source_drift(self):
        self.run_build("generated")

    def test_failed_compiler_reaps_peer_and_publishes_no_artifacts(self):
        self.run_build("failure")

    def test_source_drift_rejects_both_artifacts(self):
        self.run_build("drift")

    def test_repeated_parent_interrupts_reap_workers_and_preserve_exit_cleanup(self):
        with tempfile.TemporaryDirectory(prefix="av-interrupt-test-") as directory:
            base = Path(directory)
            source = base / "checkout"
            (source / "backend").mkdir(parents=True)
            (source / "frontend").mkdir()
            (source / "VERSION").write_text("fixture-version\n")
            script = r'''
source "$INSTALLER"
PROJECT_ROOT="$TEST_ROOT/checkout"
trap 'touch "$TEST_ROOT/outer-cleanup"' EXIT
await_release() {
  touch "$TEST_ROOT/$1.started"
  for attempt in {1..500}; do
    [[ ! -f "$TEST_ROOT/release" ]] || return 0
    sleep 0.01
  done
  return 9
}
build_backend() {
  await_release backend || return
  mkdir -p "$BACKEND_DIR/target/release"
  printf '#!/bin/sh\nexit 0\n' >"$BACKEND_DIR/target/release/infra-av-backend"
  touch "$TEST_ROOT/backend.finished"
}
build_frontend() {
  await_release frontend || return
  mkdir -p "$FRONTEND_DIR/dist"
  printf 'fixture interface\n' >"$FRONTEND_DIR/dist/index.html"
  touch "$TEST_ROOT/frontend.finished"
}
build_native_parallel
touch "$TEST_ROOT/deployment-started"
'''
            process = subprocess.Popen(["bash", "-c", script], stdout=subprocess.PIPE,
                                       stderr=subprocess.PIPE, text=True,
                                       env=dict(os.environ, INSTALLER=str(INSTALLER),
                                                TEST_ROOT=str(base), TMPDIR=str(base)))
            try:
                deadline = time.monotonic() + 5
                while not all((base / f"{name}.started").exists() for name in ("backend", "frontend")):
                    self.assertLess(time.monotonic(), deadline, "compiler workers did not start")
                    time.sleep(0.01)
                process.send_signal(signal.SIGTERM)
                time.sleep(0.05)
                process.send_signal(signal.SIGTERM)
                self.assertIsNone(process.poll(), "parent abandoned active compilers")
                (base / "release").touch()
                stdout, stderr = process.communicate(timeout=5)
                self.assertEqual(process.returncode, 143, stdout + stderr)
                self.assertTrue((base / "outer-cleanup").exists())
                self.assertFalse((base / "deployment-started").exists())
                logs = next(base.glob("infra-av-native-builds.*"))
                self.assertFalse((logs / "source").exists())
                for name in ("backend", "frontend"):
                    self.assertTrue((base / f"{name}.finished").exists())
                    self.assertEqual((logs / f"{name}.status").read_text(), "0\n")
            finally:
                (base / "release").touch()
                if process.poll() is None:
                    process.communicate(timeout=5)


if __name__ == "__main__":
    unittest.main()
