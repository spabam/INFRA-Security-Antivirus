<!-- Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com -->
# Antivirus OCI deployment

Deploy the MUUUUI service from this product directory with
`sudo bash installer.sh --containers --apply`. Use `--containers --dry-run`
to preview or `--containers --status` to check the result.

Build the MUUUUI-integrated Antivirus backend from the recorded product release.

```bash
bash Security/Antivirus/installer.sh --container-image
```

The build publishes the local image as `antivirus:<release>`. Its three
roles run from the same image. The MUUUUI Antivirus page and the existing
`/av-app` embed continue to use the installed gateway.

An image whose content did not change is not built again.
`scripts/vantage-image.sh` (an identical copy of `MUUUUI/deploy/vantage-image.sh`)
fingerprints exactly what goes into the image: the Dockerfile, the build
arguments it uses and the files its `COPY` instructions take. When an image with
that fingerprint exists (`antivirus:fp-<24 hex>`), a thin build on top of it only
applies the current labels and tags and runs the image's version layer. The
release is not compiled into the image: it builds with
`VANTAGE_VERSION_PLACEHOLDER=1` (the placeholder `0.0.0-image`, `VERSION` is not
copied), and `infra-av-backend` reports the release of
`/usr/local/share/infra-av/version.json` (`INFRA_AV_VERSION_FILE` overrides the
path) in `--version`, `/api/health`, `/api/capabilities` and the health action.
The version layer at the end of `containers/Dockerfile` installs that file on
every build. So a version bump, or a change to the installer, the web frontend,
documentation or tests, reuses the image (only the version layer runs, and the
cargo stage is not repeated); a backend source change rebuilds it. A host build
(`backend/` with `cargo build`) still compiles `VERSION` in and reports it
while no version file exists. `VANTAGE_IMAGE_REBUILD=1` forces a full build.
Test: `bash tests/image-reuse.test.sh`.

| Container | Image arguments | Network | Persistent mounts |
| --- | --- | --- | --- |
| `sast-av-api` | `server` | Host loopback at `127.0.0.1:8090` for the gateway | Shared scan state and scan targets. Read-write signature database for administrator updates. |
| `sast-av-worker` | `worker` | None | Shared scan state and scan targets. Read-only signature database. |
| `sast-av-signatures` | `signatures` | Outbound DNS and HTTPS for ClamAV updates | Shared state `temp` subdirectory and read-write signature database. |

The API serves HTTP with one worker thread per CPU, capped at eight, so the
container's process limit stays available for scans on hosts with many CPUs.

Keep the scan state at its configured path, normally `/var/lib/infra-av`.
Mount the same queue, logs, result files, temporary storage, and quarantine in
the API and worker. Keep scan roots and custom database roots at their
configured absolute paths in both containers. Choose read-write access only
for target roots that require quarantine moves or removal, and writable
destination roots only for quarantine or copies. A read-only target mount
permits scanning and copying detections to a writable quarantine directory.
Keep device scans disabled for the container profile. The default host
configuration uses `/home`, `/srv`, and `/tmp`. The image keeps its own
temporary files in the shared state `temp` directory.
Mount `/srv/vantage-storage-mounts` and its registered mounts read-only. A
destructive scan cannot target a protected mount, recursively scan through it,
or follow symlinks to an unreviewed location. Scanning and copying detections
to a separate writable quarantine remain available.

Keep API configuration in a protected environment file. Retain
`INFRA_AV_JWT_SECRET`, `INFRA_AV_BROKER_SECRET`, any previous signing key
during a rotation, and `MUUUUI_DIRECTORY_URL` so the server accepts the
gateway's signed AV identity. Keep the installed CORS origins. Worker and
signature containers only need their role's path and ClamAV configuration.
The MUUUUI PAM broker handles Linux user sign-in on the host and issues signed
requests to the API.

Use a read-only root filesystem and the runtime's init process. Start the
runtime with dropped capabilities. Grant `DAC_OVERRIDE` for mounted scan
targets when the configured host scanner needs to read or quarantine files
owned by other accounts. Removing entries from sticky directories owned by
other accounts also requires `FOWNER`. Grant `SETUID` and `SETGID` to the API and signature
roles so FreshClam can switch to the image's `clamav` account. The worker
signals only the ClamAV child it started, in its own PID namespace. For the
existing administrator action `scan.runWorkerOnce`, the API can process one
job using the same exclusive queue lock and mounted scan paths.

Use a dedicated directory for the OCI signature database at
`/var/lib/clamav`. Seed it from verified existing signatures where available.
Use `id -u clamav` and `id -g clamav` inside the built image to determine
ownership for the new directory. Preserve the original host signature store
when preparing a replacement. The default image FreshClam configuration uses
`database.clamav.net`. Set `INFRA_AV_FRESHCLAM_CONF` to the container path
of a mounted config for sites with a different approved mirror. The scheduler
refreshes at startup and then every four hours. The API's manual refresh
and the scheduler share one lock in the scan state's `temp` directory.

## Cutover and verification

The workspace installer accepts `bash installer.sh --only antivirus --dry-run` and `sudo bash installer.sh --only antivirus --apply`. Use `bash installer.sh --containers --status --modules antivirus` from the workspace root to inspect a deployment. The installer's authenticated HTTPS check connects to the loopback gateway and verifies the leaf certificate against the configured certificate at `/etc/muuuui/tls/muuuui.crt` before transmitting credentials. If verification fails after certificate rotation, compare the installed public certificate with the certificate the active listener serves.

Verify `GET /api/health` on a private port and exercise a signed request with a
benign fixture. Before final transfer, fence new scan submissions and wait
for active jobs to finish. Pause native `muuuui-av.service` and
`muuuui-av-worker.service` before attaching the shared state to replacements.
Retain native units and runtime data for recovery. The native MUUUUI signature
updater is `/etc/cron.d/muuuui-av-freshclam`; check existing host FreshClam
jobs before selecting which updater writes each database directory.

The queue lock prevents two container workers from consuming the same job.
After an interruption, a replacement worker marks leftover processing
records as failed and leaves pending records queued. Check the target before
resubmitting a job that may have moved or deleted a file before the interruption.
Scan reports and quarantined files remain in the mounted state.
