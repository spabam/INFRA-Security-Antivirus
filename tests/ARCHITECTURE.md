<!-- Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com -->
# Antivirus product tests — architecture

**Folder:** `Security/Antivirus/tests/`

**Authors:** INFRA AI OU (main author), with the help of Haxor AI OU and Yameveo.

Product-level tests of INFRA-AV. The backend and installer tests are in
`backend/tests/`, the Rust unit tests in the backend sources and the frontend
tests in `frontend/src/`.

## Contents

| File | What it checks |
| --- | --- |
| `image-reuse.test.sh` | Image reuse with the real `scripts/vantage-image.sh` and the workspace's fake Docker (`tests/fake_docker.py`), on a temporary copy: an installer change and a version bump reuse the `antivirus` image (the version layer installs the new `version.json`), a backend source change rebuilds it. |

## Related documents

- [Container image guide](../containers/README.md)
