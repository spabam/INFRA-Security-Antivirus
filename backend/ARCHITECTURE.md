<!-- Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com -->
# Antivirus backend — architecture

**Folder:** `Security/Antivirus/backend/`

**Authors:** INFRA AI OU (main author), with the help of Haxor AI OU and Yameveo.

The Rust crate `infra-av-backend`, the `backend` version component of
INFRA-AV: one binary with three roles. `server` is the Actix-Web API (a
POST-only action endpoint plus health, capabilities and OpenAPI routes),
`worker` takes queued scan jobs and runs the real `clamscan` without a shell,
and `signatures` runs `freshclam` updates. The container deployment runs each
role in its own container from one image; the native deployment runs the API
as a service and the worker from cron.

## Technology

- Rust 2024 edition (rust-version 1.89): actix-web and actix-cors, clap,
  jsonwebtoken (HS256 tokens), bcrypt (local accounts), pam-client (Linux
  PAM), serde/serde_json, chrono, regex, uuid, libc.
- ClamAV (`clamscan`, `freshclam`); JSON queue files on disk; HTML reports.

## Contents

| File | Role |
| --- | --- |
| `Cargo.toml`, `Cargo.lock` | Crate manifest and locked dependencies (`cargo build --locked`). |
| `build.rs` | Embeds the product and backend versions from `../VERSION`; with `VANTAGE_VERSION_PLACEHOLDER=1` (image builds) it compiles the placeholder `0.0.0-image`, and the program reports the release of its `version.json` at run time. |
| `.gitignore` | Keeps `target/`, `data/` and a real `config/users.json` out of git. |

## Subfolders

| Folder | Summary |
| --- | --- |
| [`src/`](src/ARCHITECTURE.md) | The sources: the commands (`server`, `worker`, `signatures`, `bootstrap-user`), configuration, the Actix-Web action API with health, capabilities and OpenAPI routes, PAM, local and MUUUUI sign-in, target browsing, target pinning and the `clamscan` argument list, queue files, the worker with pause, resume and stop, reports and project evidence, and FreshClam updates. `containers/Dockerfile` copies the folder whole into the image build. |
| [`config/`](config/ARCHITECTURE.md) | Example `backend.env` and `users.json` for a manual setup; the installers generate the real files. |
| [`deploy/`](deploy/ARCHITECTURE.md) | Example systemd unit, cron entries and nginx site of the original native deployment. |
| [`tests/`](tests/ARCHITECTURE.md) | Python tests of the compiled API and worker, of the native installer's credential handling and of its parallel build of backend and frontend. |

## How it works

**Requests.** Every action is `POST /api` with `{action, payload}`:
`auth.login`, `auth.sso`, `health.check`, `scan.browse`, `scan.submit`,
`scan.status`, `scan.report`, `scan.list`, `scan.pause`, `scan.resume`,
`scan.stop`, `scan.runWorkerOnce`, `signatures.update`. `GET /api/health`,
`/api/capabilities` and `/api/openapi.json` follow the MUUUUI API contract.
Under the gateway each request carries a signed directory identity, verified
with `INFRA_AV_BROKER_SECRET` (and a previous key during rotation); the
standalone mode signs its own tokens with `INFRA_AV_JWT_SECRET`.

**Scans.** A submitted scan becomes a JSON job in the queue (`pending`,
`processing`, `done`, `failed`) under the data directory
(`/var/lib/infra-av` by default). The worker moves the oldest job to
`processing`, rebuilds the `clamscan` argument list from the stored request,
checks the path policy (absolute paths under the allowed scan roots; device
scans only for admins and only when enabled; read-only Drive mounts never
targeted by destructive actions), records the scanner's PID for pause
(`SIGSTOP`), resume (`SIGCONT`) and stop, writes its own log, parses the
ClamAV summary and stores the result and an HTML report. Non-admin accounts
scan read-only inside their own home folder.

## Related documents

- [Antivirus README](../README.md#backend-design): action API, queue file
  contract, worker responsibilities and ClamAV validation rules.
