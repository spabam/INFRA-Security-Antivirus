<!-- Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com -->
# Antivirus frontend API client — architecture

**Folder:** `Security/Antivirus/frontend/src/lib/`

**Authors:** INFRA AI OU (main author), with the help of Haxor AI OU and Yameveo.

The client of the INFRA-AV backend and a styling helper.

## Technology

- `fetch` with JSON bodies and bearer tokens; TypeScript types of every
  request and response; `clsx` and `tailwind-merge`.

## Contents

| File | Role |
| --- | --- |
| `api.ts` | The POST-only action API: every call is `POST {VITE_API_BASE}/api` with `{action, payload}` and the bearer token. Typed wrappers for `auth.login`, `auth.sso`, `health.check`, `scan.submit`, `scan.status`, `scan.report`, `scan.browse`, `scan.pause`, `scan.resume`, `scan.stop`, `scan.runWorkerOnce`, `signatures.update`, and session validation with a one-item `scan.list`. A 401 or a missing or invalid authorization raises the `infra-av-auth-invalid` event. |
| `utils.ts` | `cn()`, which merges Tailwind class names. |

## Related documents

- [Backend design in the Antivirus README](../../../README.md#backend-design)
