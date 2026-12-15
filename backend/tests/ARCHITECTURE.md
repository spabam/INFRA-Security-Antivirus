<!-- Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com -->
# Antivirus backend and installer tests — architecture

**Folder:** `Security/Antivirus/backend/tests/`

**Authors:** INFRA AI OU (main author), with the help of Haxor AI OU and Yameveo.

Python tests of the compiled backend and of the native installer. They use
disposable paths, temporary credentials, fake compilers and offline probes;
they touch no installed service, production credential or existing scan. The
Rust unit tests are inside the backend sources (`cargo test`).

## Technology

- Python 3 `unittest` (also runnable with pytest), `subprocess`, a local
  loopback server of the debug build (`target/debug/infra-av-backend`, or
  `INFRA_AV_TEST_BINARY`) and a local scanner fixture.

## Contents

| File | What it checks |
| --- | --- |
| `test_api_lifecycle.py` | The API and worker of the compiled backend: the release read from the version file; pause, resume and stop with truthful terminal results and owner-scoped access; a slow health probe does not block shutdown; a cancelled pending scan never runs; targets outside the allowed roots are rejected. |
| `test_installer_credentials.py` | The native installer's credential hand-off: the signing key and PAM policy survive an upgrade, device scans are off on fresh installs and the old default is migrated once, a supported Rust toolchain is used, the installer's check of the HTTPS front accepts only the configured host name and certificate, a generated password is handed off privately, verification requests send JSON and a bearer header. |
| `test_parallel_builds.py` | The native build of backend and frontend: both compilers start before either finishes, generated output does not count as source drift, a failed compiler stops its peer and publishes nothing, source drift rejects both artifacts, interrupts reap the workers. |

## Related documents

- [Verification in the Antivirus README](../../README.md#verification)
- [Parallel build policy](../../../../PARALLEL_BUILDS.md)
