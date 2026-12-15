<!-- Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com -->
# Antivirus frontend session — architecture

**Folder:** `Security/Antivirus/frontend/src/contexts/`

**Authors:** INFRA AI OU (main author), with the help of Haxor AI OU and Yameveo.

The sign-in state of the standalone Antivirus frontend, shared with every
component through a React context.

## Technology

- React context and hooks, `sessionStorage` (key `infra-av-auth`), the
  backend's action API through `@/lib/api`.

## Contents

| File | Role |
| --- | --- |
| `AuthContext.tsx` | `AuthProvider` and `useAuth()`: the user, role and backend token. On load it restores a saved session and revalidates its token; without one it tries the MUUUUI single sign-on hand-off once (`GET /api/session/token`, then the `auth.sso` action) before the login form is shown; `login()` uses `auth.login` (Linux PAM or the local fallback account); a rejected token raises the `infra-av-auth-invalid` event and signs the user out. |

## Related documents

- [MUUUUI unified interface in the Antivirus README](../../../README.md#muuuui-unified-interface)
