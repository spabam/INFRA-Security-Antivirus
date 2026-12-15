<!-- Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com -->
# Antivirus frontend pages — architecture

**Folder:** `Security/Antivirus/frontend/src/pages/`

**Authors:** INFRA AI OU (main author), with the help of Haxor AI OU and Yameveo.

The routes of the standalone Antivirus frontend. `App.tsx` shows `Login`
until the user is signed in, then serves `Index` at `/` and `NotFound` for
every other path, below the base path the build was made for.

## Technology

- React 18, React Router 7, TanStack Query provider, TypeScript.

## Contents

| File | Role |
| --- | --- |
| `Index.tsx` | The scan page: target, options and command preview; submits a scan (`scan.submit`), polls `scan.status`, offers pause, resume and stop, loads the report (`scan.report`) and downloads it as HTML. |
| `Login.tsx` | Sign-in with a Linux account (PAM) or the local fallback account. |
| `NotFound.tsx` | The 404 page. |

## Related documents

- [Frontend README](../../README.md)
