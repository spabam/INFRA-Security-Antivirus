<!-- Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com -->
# Antivirus backend configuration examples — architecture

**Folder:** `Security/Antivirus/backend/config/`

**Authors:** INFRA AI OU (main author), with the help of Haxor AI OU and Yameveo.

Examples of the backend's configuration for a manual setup. No installer
reads them: the native installer generates `/etc/infra-av/backend.env` and
`/etc/infra-av/users.json` with values for the machine, and the container
deployment keeps its settings in a protected environment file.

## Contents

| File | Role |
| --- | --- |
| `backend.env.example` | The backend's environment variables with example values: listen address and port (5000), JWT signing secret placeholder, data directory, PAM service, default role `member`, users file, `clamscan` and `freshclam` paths, allowed scan, write and database roots, device scans off, CORS origins. |
| `users.example.json` | The shape of the local users file: a list of `username`, `password_hash` (bcrypt) and `role`. |

## Related documents

- [Important installer environment variables](../../README.md#important-installer-environment-variables)
