<!-- Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com -->
# Antivirus (INFRA-AV) — architecture

**Folder:** `Security/Antivirus/`

**Authors:** INFRA AI OU (main author), with the help of Haxor AI OU and Yameveo.

INFRA-AV is the VANTAGE antivirus: a web interface and API around ClamAV for
on-demand scans of files, folders and devices on the server, with queued
jobs, live pause, resume and stop, quarantine actions, signature updates and
HTML reports. In MUUUUI it is **Security → Local scans → Antivirus** (route
`/av`, native page in `System/MUUUUI/modules/av`; the built frontend is also
published as the `/av-app` embed), grouped with SAST and the AI check; an AI
check includes a fresh Antivirus scan of the project folder as evidence. The
product is one git repository with its own `AGENTS.md`; its platform installer
module id is `antivirus` (alias `av`, group `security`, phase `containers`).

## Technology

- Backend: Rust (`infra-av-backend`, Actix-Web) with Linux PAM, bcrypt local
  accounts and HS256 tokens; ClamAV `clamscan` and `freshclam`; JSON queue
  files and HTML reports on disk.
- Frontend: React 18, TypeScript, Vite 6, Tailwind CSS 3, shadcn/ui-style
  components on Radix UI, and the verified VANTAGE design system release.
- Deployment: one OCI image (`antivirus:<release>`, Debian trixie slim) for
  three containers, or the native installer with systemd, cron and an optional
  nginx front; Bash installer and helper copies; Python tests.

## Contents

| File | Role |
| --- | --- |
| `README.md` | Product overview: platform deployment, native backend, backend design (action API, queue file contract, worker, ClamAV validation rules), frontend notes, the native installer and its variables, cron, PAM, FreshClam, the historical HTTPS front, verification, the MUUUUI integration and the design system. |
| `AGENTS.md` | Project requirements: version bumps, copyright notice and the mandatory SAST check. |
| `TODO.md` | The historical requirements list of the original ClamAV interface (POST-only API with an `action` field, Rust and Actix-Web); the current state is in the README and manuals. |
| `installer.sh` | `--containers [--apply\|--dry-run\|--status]` hands over to the MUUUUI platform container entrypoint; `--container-image` builds the image. Without options (root) it is the native installer: ClamAV, Rust and Node, the backend and frontend built in parallel from one private source copy, the backend in `/usr/local/lib/infra-av/`, `/etc/infra-av/backend.env` and `users.json`, the PAM policy `/etc/pam.d/infra-av`, a systemd service, cron entries for the worker and FreshClam, and verification; `uninstall` removes it with its data. It refuses to run natively once the container deployment is active. |
| `vantage-module.json` | Platform installer manifest: module `antivirus`, order 30. |
| `VERSION`, `version.json`, `versioning.json`, `VERSIONING.md` | Product version `10.<release>.<YYYYMMDDHHMM>` with components `infra-av` (headline), `backend`, `web` and `installer`, and the generated frontend version files. |
| `.sast-suppressions` | Reviewed SAST findings of the module (an informational advisory, template code, test values). |
| `LICENSE.md`, `COPYRIGHT`, `.gitignore` | Proprietary licence, the copyright notice for files without comments, ignored files. |

## Subfolders

| Folder | Summary |
| --- | --- |
| [`backend/`](backend/ARCHITECTURE.md) | The Rust crate `infra-av-backend` with its `server`, `worker` and `signatures` roles: the POST-only action API with PAM, local and MUUUUI sign-in, the scan queue and `clamscan` worker with path policy and pause, resume and stop, reports, FreshClam updates; example configuration and deployment files and Python tests. |
| [`frontend/`](frontend/ARCHITECTURE.md) | The React and Vite web interface: sign-in, target browser, ClamAV options and command preview, scan output and controls, health and signature updates, HTML report download; Vitest tests and the verified design-system snapshot. |
| [`containers/`](containers/ARCHITECTURE.md) | The image `Dockerfile` and its build script, the FreshClam configuration, and the deployment guide of the three containers `sast-av-api`, `sast-av-worker` and `sast-av-signatures`. |
| [`scripts/`](scripts/ARCHITECTURE.md) | Copies of the VANTAGE image-reuse, progress and version helpers. |
| [`tests/`](tests/ARCHITECTURE.md) | The image-reuse test with the workspace's fake Docker. |
| [`docs/`](docs/ARCHITECTURE.md) | The operator manual, also shown in MUUUUI. |

## How it works

```
MUUUUI /av page ─ gateway /api/av/ (signed X-MUUUUI-Identity, aud "av") ─> sast-av-api   127.0.0.1:8090
                                                                             │ queue files (pending/processing/done/failed)
                                                                             ▼
                                                                          sast-av-worker ─> clamscan (no shell, own PID namespace)
                                                                          sast-av-signatures ─> freshclam (start, then every 4 hours)
```

**Requests and scans.** The interface sends only `POST /api` requests with
an `action` (`auth.login`, `auth.sso`, `scan.submit`, `scan.status`,
`scan.browse`, `scan.pause`, `signatures.update`, ...). The API validates the
request, writes an enriched job file, and the worker rebuilds the `clamscan`
argument list from it, enforces the path policy, runs the scanner, parses the
summary, and stores the result, a server-side log and an HTML report. Results
are scoped to the account that submitted them; admins see every scan.

**Sign-in and roles.** Under MUUUUI, each request carries the broker's signed
directory identity (audience `av`), verified with `INFRA_AV_BROKER_SECRET`
and a previous key during rotation; the page can also exchange the broker's
hand-off token (`auth.sso`). Native installations accept Linux PAM accounts
and a local fallback administrator. Accounts without an explicit role are
`member`: they browse and scan read-only inside their own home folder;
administrators are granted explicitly.

**Safety.** Targets must be absolute paths under the allowed scan roots
(`/home`, `/srv`, `/tmp` by default); device scans are off unless enabled and
only for admins; `remove`, `move` and `copy` are exclusive and use configured
quarantine roots; the target is pinned before the scanner starts, so a
swapped symbolic link cannot redirect it; registered Drive mounts are
read-only and never targets of destructive actions; request ids are a single
safe path segment. Rejected targets and missing executables end as failed
jobs without retries.

**Build and install.** The platform installer (`installer.sh --only antivirus`
at the workspace root) builds the antivirus image and the frontend alongside
the other modules, then deploys the three containers and publishes the web
build. Persistent queue state and retained results survive container
replacement. The image is reused when its content did not change: a version
bump or a change to the installer, frontend, documentation or tests applies
only the version layer, while a backend source change rebuilds it.

**Runtime and data.** The scan state lives in `/var/lib/infra-av` (queue,
logs, results, temporary files and quarantine) and is shared by the API and
the worker; the signature database is a dedicated `/var/lib/clamav` that only
the API and the signature role may write. Settings and secrets
(`INFRA_AV_JWT_SECRET`, `INFRA_AV_BROKER_SECRET`, `MUUUUI_DIRECTORY_URL`) are
kept in a protected environment file; the native installer keeps them in
`/etc/infra-av/`. On a host without the container cutover, the MUUUUI
installer runs the same backend as `muuuui-av.service` and
`muuuui-av-worker.service`.

**Integration.** The SAST AI check submits a scan of the reviewed folder with
a short-lived directory identity and receives counts and project-relative
detections as evidence; Incidents cases link antivirus results by reference,
and the project plan names the quarantine as the future sample source of the
Sandbox module. Superadministrators with Drive installed can scan registered
Drive storage, read-only.

**Tests.** `cargo test` in `backend/` (including real ClamAV clean, detection,
quarantine and removal cases with harmless text and a private signature
database) and `python3 tests/test_api_lifecycle.py` against the debug build;
`npm test`, `npx tsc -p tsconfig.app.json --noEmit` and `npm run build` in
`frontend/`; `bash tests/image-reuse.test.sh`; `bash scripts/version.sh check`.

**Version.** `VERSION` and `version.json`; the backend reports the release of
its `version.json` in `--version`, `/api/health`, `/api/capabilities` and the
health action.

## Related documents

- [README](README.md), [container deployment guide](containers/README.md),
  [operator manual](docs/OPERATOR-MANUAL.md), [versioning](VERSIONING.md),
  [frontend README](frontend/README.md).
- [MUUUUI operator manual](../../System/MUUUUI/docs/OPERATOR-MANUAL.md).
- [Parallel build policy](../../PARALLEL_BUILDS.md).
