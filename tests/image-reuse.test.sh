#!/usr/bin/env bash
# Copyright (c) 2026-2036 Andrea Bodei — www.andreabodei.com
# Image reuse (scripts/vantage-image.sh) with the real image builder and the
# VANTAGE workspace's fake Docker (tests/fake_docker.py), on a temporary copy:
#   * a change outside the images (installer.sh) reuses the antivirus image
#     (a thin build that applies the current labels);
#   * a version bump rebuilds it: build.rs compiles VERSION into the binary
#     (--version, the API's version), so the image content really changes;
#   * a backend source change rebuilds it.
#
#   bash tests/image-reuse.test.sh
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT="$(cd "${HERE}/.." && pwd)"
FAKE="${PROJECT}/../../tests/fake_docker.py"
if [[ ! -f "${FAKE}" ]]; then echo 'ok - skipped: needs the VANTAGE workspace tests/fake_docker.py'; exit 0; fi
WORK="$(mktemp -d "${TMPDIR:-/tmp}/av-image-reuse.XXXXXX")"
trap 'rm -rf -- "${WORK}"' EXIT
rsync -a --exclude=.git --exclude=target --exclude=node_modules --exclude=dist "${PROJECT}/" "${WORK}/project/"
printf '#!/bin/sh\nexec python3 "%s" "$@"\n' "${FAKE}" > "${WORK}/docker"
chmod 0755 "${WORK}/docker"
export PATH="${WORK}:${PATH}" FAKE_DOCKER_STATE="${WORK}/state"
unset VANTAGE_IMAGE_REBUILD
PASSED=0 FAILED=0
check() { if [[ "$2" == "$3" ]]; then PASSED=$((PASSED + 1)); echo "ok - $1"; else FAILED=$((FAILED + 1)); echo "not ok - $1: got $2, expected $3"; fi; }
build() { bash "${WORK}/project/containers/build-image.sh" "$@" >/dev/null 2>&1; python3 -c 'import json,sys; print(json.loads(open(sys.argv[1]).read().splitlines()[-1])["kind"])' "${WORK}/state/builds.jsonl"; }

check 'first build is a full build' "$(build)" full
printf '\n# an installer-only change\n' >> "${WORK}/project/installer.sh"
check 'an installer change reuses antivirus' "$(build)" thin
bash "${WORK}/project/scripts/version.sh" bump installer --at 203001010000 >/dev/null
check 'a version bump rebuilds antivirus (version compiled in)' "$(build)" full
check 'an unchanged image is reused' "$(build)" thin
printf '\n// a source change\n' >> "${WORK}/project/backend/src/main.rs"
check 'a backend change rebuilds antivirus' "$(build)" full
printf '%s passed, %s failed\n' "${PASSED}" "${FAILED}"
(( FAILED == 0 ))
