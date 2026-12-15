<!-- Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com -->
# Antivirus backend sources — architecture

**Folder:** `Security/Antivirus/backend/src/`

**Authors:** INFRA AI OU (main author), with the help of Haxor AI OU and Yameveo.

The Rust sources of `infra-av-backend`. One binary serves the action API,
works the scan queue, runs signature updates and writes the local users file.
`containers/Dockerfile` copies this whole folder into its build stage, so a
change to any file here, documentation included, rebuilds the `antivirus`
image; the final image holds only the compiled binary.

## Technology

- Rust 2024 edition: actix-web and actix-cors (HTTP), clap (commands),
  jsonwebtoken (HS256), bcrypt, pam-client (Linux PAM), serde/serde_json,
  chrono, regex, uuid, libc (signals, descriptors).
- ClamAV `clamscan` and `freshclam` as child processes, started without a
  shell.

## Contents

| File | Role |
| --- | --- |
| `main.rs` | The commands: `server`, `worker [--once] [--interval-seconds 30]`, `signatures [--once] [--interval-seconds 14400]` and `bootstrap-user`, which reads a password on standard input and writes a bcrypt entry to the users file. |
| `config.rs` | `AppConfig` from the environment: listen address, JWT and broker secrets (current and previous), the data directory with its queue (`pending`, `processing`, `done`, `failed`), result, log, quarantine and temporary folders, PAM service, default role, users file, scanner paths, allowed scan, read-only, write and database roots, device scans, CORS origins, split worker. |
| `api.rs` | The Actix-Web server: `POST /api` dispatches the actions (`auth.login`, `auth.sso`, `health.check`, `scan.browse`, `scan.submit`, `scan.status`, `scan.report`, `scan.list`, `scan.pause`, `scan.resume`, `scan.stop`, `scan.runWorkerOnce`, `signatures.update`); `GET /api/health`, `/api/capabilities` and `/api/openapi.json` follow the MUUUUI API contract; one HTTP worker per CPU, at most eight. |
| `auth.rs` | Sign-in through PAM first and the local users file second, the backend's own HS256 tokens, the MUUUUI broker hand-off token, the per-request `X-MUUUUI-Identity` assertion (audience `av`, current and previous key), revocation of removed or changed local accounts, the bootstrap of the users file, and the scan scope of non-admin accounts (their home folder). |
| `browser.rs` | Target browsing: directories under the allowed roots (only the home folder for non-admins), regular files and folders without following symbolic links, and block devices from `/sys/class/block` for admins. |
| `clamav.rs` | Target validation and pinning before the scanner starts (the scanner runs inside the pinned folder, so a swapped symbolic link cannot redirect it or its remove, move and copy), and the `clamscan` argument list built from the options. |
| `queue.rs` | Queue files `{request_id}.av.json`: request ids as one safe path segment, enqueueing, claiming under an exclusive lock, listing and owner scoping. |
| `worker.rs` | Runs claimed jobs: rebuilds and runs `clamscan`, records its PID for pause (`SIGSTOP`), resume (`SIGCONT`) and stop, writes the scan log, parses the summary, stores the result and report, and persists rejected targets and missing executables as terminal failures without retries. |
| `report.rs` | The HTML report of a scan, and the project evidence for the SAST AI check (counts and bounded, project-relative detections). |
| `signatures.rs` | One-shot or periodic `freshclam --stdout` under a lock shared with the API's manual update. |
| `models.rs` | Request, response and job types of the API and the queue. |
| `version.rs` | The release reported by `--version`, health and capabilities, read from `version.json` with the compiled version as fallback. |
| `openapi.json` | The OpenAPI 3.1 document of the API (`MUUUUI Antivirus API`), compiled in and read by the MUUUUI contract tools. |

## How it works

The Rust unit tests sit beside the code (`cargo test`), including real ClamAV
clean, detection, quarantine and removal cases with a private signature
database; the API and worker are also exercised end to end by
`../tests/test_api_lifecycle.py`.

## Related documents

- [Backend design in the Antivirus README](../../README.md#backend-design)
- [Backend crate](../ARCHITECTURE.md)
