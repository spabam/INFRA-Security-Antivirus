<!-- Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com -->
# Antivirus backend deployment examples — architecture

**Folder:** `Security/Antivirus/backend/deploy/`

**Authors:** INFRA AI OU (main author), with the help of Haxor AI OU and Yameveo.

Example service, cron and nginx files of the original native deployment,
with `/path/to/...` placeholders. The installers do not copy them: the native
installer writes its own unit, cron entries and (only for the retired
standalone front) nginx site, and the MUUUUI integration uses its own units
and the gateway.

## Contents

| File | Role |
| --- | --- |
| `infra-av-backend.service.example` | A systemd unit running `infra-av-backend server` from a build directory with `/etc/infra-av/backend.env`. |
| `infra-av.cron.example` | The worker every minute (`worker --once` under `flock`) and a one-shot `freshclam` update every four hours. |
| `infra-av.nginx.conf.example` | An HTTPS site on port 8099 that serves the built frontend and proxies `/api` to the backend on `127.0.0.1:5000`. |

## Related documents

- [Cron specification](../../README.md#cron-specification) in the Antivirus
  README.
- [Historical native HTTPS frontend](../../README.md#historical-native-https-frontend)
  in the Antivirus README.
