<!-- Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com -->
# Antivirus container image — architecture

**Folder:** `Security/Antivirus/containers/`

**Authors:** INFRA AI OU (main author), with the help of Haxor AI OU and Yameveo.

The OCI image of the MUUUUI-integrated Antivirus and its deployment guide.
One image, `antivirus:<release>`, runs three roles in three containers:
`sast-av-api` (`server`, on the host loopback at `127.0.0.1:8090` for the
gateway), `sast-av-worker` (`worker`, no network) and `sast-av-signatures`
(`signatures`, outbound DNS and HTTPS for ClamAV updates). The platform
builds the image in its parallel build phase and deploys it with
`installer.sh --containers --apply`.

## Technology

- Multi-stage Docker build: Rust 1.94 on Debian trixie (with clang and the
  PAM headers) to compile the backend, Debian trixie slim with ClamAV,
  `clamav-freshclam`, `curl`, `libpam0g` and `util-linux` at run time, both
  base images pinned by digest.
- The shared image-reuse helper `scripts/vantage-image.sh`.

## Contents

| File | Role |
| --- | --- |
| `Dockerfile` | Compiles `infra-av-backend` with `VANTAGE_VERSION_PLACEHOLDER=1` and copies it into the runtime image with the FreshClam configuration and defaults (`INFRA_AV_PORT=8090`, data in `/var/lib/infra-av`, split worker, `/srv/vantage-storage-mounts` as read-only scan roots); the version layer installs `version.json` as `/usr/local/share/infra-av/version.json`. |
| `Dockerfile.dockerignore` | Admits only the version file, the backend crate and these container files into the build context. |
| `build-image.sh` | `installer.sh --container-image`: checks the version metadata and builds `antivirus:<release>` through `scripts/vantage-image.sh`, which reuses an image whose content did not change. |
| `freshclam.conf` | FreshClam settings of the image: database owner `clamav`, directory `/var/lib/clamav`, mirror `database.clamav.net` (`INFRA_AV_FRESHCLAM_CONF` points to another file). |
| `README.md` | Deployment and verification: the three roles and their mounts, capabilities, read-only root filesystem, the signature database, cutover from the native services, and the queue's behaviour after an interruption. |

## How it works

The API and the worker share the scan state (queue, logs, results, temporary
files and quarantine) and the scan roots at the same absolute paths; the
worker gets the signature database read-only. Registered Drive mounts are
mounted read-only, so a destructive scan can never target them. The API and
signature roles get `SETUID` and `SETGID` so FreshClam can switch to the
`clamav` account; `DAC_OVERRIDE` (and `FOWNER` for sticky directories) only
when scans must read or quarantine other accounts' files. The scheduler
refreshes signatures at start and every four hours, sharing one lock with the
API's manual refresh.

## Related documents

- [Container deployment guide](README.md)
- [Platform deployment in the Antivirus README](../README.md#platform-deployment)
