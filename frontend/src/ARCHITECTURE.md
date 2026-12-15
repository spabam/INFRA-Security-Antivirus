<!-- Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com -->
# Antivirus frontend sources — architecture

**Folder:** `Security/Antivirus/frontend/src/`

**Authors:** INFRA AI OU (main author), with the help of Haxor AI OU and Yameveo.

The React application of the standalone Antivirus web interface: sign-in,
target selection, ClamAV options with a command preview, queued scans with
live status and controls, engine health, signature updates and HTML reports.
Inside MUUUUI the Antivirus page is the native module
`System/MUUUUI/modules/av`; this application is built and published as the
`/av-app` embed of the gateway and for the retired standalone front.

## Technology

- React 18, TypeScript, Vite 6, React Router 7, TanStack Query, Tailwind CSS
  3 with the VANTAGE design system release (Inter and JetBrains Mono, light
  and dark themes, comfortable and compact density).
- Vitest with jsdom and Testing Library.

## Contents

| File | Role |
| --- | --- |
| `main.tsx` | Mounts the app and loads the styles in order: `index.css`, the design system CSS and Tailwind layer, the design runtime, then `vantage-adapter.css`. |
| `App.tsx` | Providers (TanStack Query, tooltips, toasts, `AuthProvider`) and the sign-in gate; the router uses the build's base path. |
| `index.css` | The Tailwind base, components and utilities layers. |
| `App.css` | Styles of the original Vite template; no module imports it. |
| `vantage-adapter.css` | INFRA-AV's adapter of the page layout to the design tokens, used by standalone and gateway builds. |
| `version.json` | Generated copy of the product version (`versioning.json` lists it), shown in the header. |
| `vite-env.d.ts` | Vite client type references. |

## Subfolders

| Folder | Summary |
| --- | --- |
| [`pages/`](pages/ARCHITECTURE.md) | The scan page (`Index.tsx`: submit, poll, pause, resume, stop, report download), the sign-in page and the 404 page. |
| [`components/`](components/ARCHITECTURE.md) | Header with health and signature updates, target browser, ClamAV options, command preview, scan output with its test, appearance controls and a router link wrapper; `ui/` holds the shadcn/ui-style primitives. |
| [`contexts/`](contexts/ARCHITECTURE.md) | `AuthContext.tsx`: the session in `sessionStorage`, MUUUUI single sign-on hand-off, PAM or local sign-in, sign-out on a rejected token. |
| [`hooks/`](hooks/ARCHITECTURE.md) | The toast store and the mobile breakpoint hook. |
| [`lib/`](lib/ARCHITECTURE.md) | `api.ts`, the typed client of the POST-only action API, and the `cn()` class helper. |
| [`test/`](test/ARCHITECTURE.md) | The Vitest setup (jest-dom matchers, `matchMedia` stub) and a placeholder test. |
| `vantage-design/` | The local VANTAGE design system release 2.0.1: tokens, components, the Tailwind 3 layer, the appearance runtime, fonts with their licences, a manifest with the SHA-256 of every file and `verify.py`, which every build runs; the build copies it whole to `dist/vantage-design`. No ARCHITECTURE.md: verified design-system snapshot, changed only through a new design release. |

## Related documents

- [Frontend README](../README.md)
- [VANTAGE design system in the Antivirus README](../../README.md#vantage-design-system)
