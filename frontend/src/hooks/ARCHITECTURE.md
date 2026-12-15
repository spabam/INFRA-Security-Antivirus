<!-- Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com -->
# Antivirus frontend hooks — architecture

**Folder:** `Security/Antivirus/frontend/src/hooks/`

**Authors:** INFRA AI OU (main author), with the help of Haxor AI OU and Yameveo.

Small React hooks used by the frontend and its UI primitives.

## Technology

- React 18 hooks (`useSyncExternalStore`, reducers) with TypeScript.

## Contents

| File | Role |
| --- | --- |
| `use-toast.ts` | The toast store behind `ui/toast.tsx` and `ui/toaster.tsx`: a reducer that keeps at most one toast at a time, with `toast()` and `useToast()`. |
| `use-mobile.tsx` | `useIsMobile()`: true below a width of 768 pixels, from a media query. |

## Related documents

- [UI primitives](../components/ui/ARCHITECTURE.md)
