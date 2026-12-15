<!-- Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com -->
# Antivirus scripts — architecture

**Folder:** `Security/Antivirus/scripts/`

**Authors:** INFRA AI OU (main author), with the help of Haxor AI OU and Yameveo.

Copies of VANTAGE-wide helpers that INFRA-AV carries so a standalone checkout
needs nothing else. Each file is used by name by the installer, the image
build or the frontend build.

## Contents

| File | Role |
| --- | --- |
| `vantage-image.sh` | Identical copy of the VANTAGE image-reuse helper (canonical in `System/MUUUUI/deploy/`), used by `containers/build-image.sh`: an image whose content fingerprint did not change is reused and only relabelled. |
| `vantage-progress.sh` | Identical copy of the VANTAGE installer progress helper (progress bar, installation lock, installed-version record), sourced by `installer.sh`. |
| `version.sh`, `version.py` | Copy of the VANTAGE version helper: `show`, `value`, `check`, `sync`, `bump` over `VERSION`, `versioning.json`, `version.json` and the generated `frontend/src/version.json` and `frontend/public/version.json`, with the components `infra-av`, `backend`, `web` and `installer`. The frontend build runs `version.sh check` first. |
| `.sast-suppressions` | Reviewed SAST false positive of the shared progress helper. |

## Related documents

- [Versioning](../VERSIONING.md)
