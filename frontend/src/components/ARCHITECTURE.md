<!-- Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com -->
# Antivirus frontend components — architecture

**Folder:** `Security/Antivirus/frontend/src/components/`

**Authors:** INFRA AI OU (main author), with the help of Haxor AI OU and Yameveo.

The building blocks of the standalone Antivirus scan page
(`pages/Index.tsx`): the header with engine health, the target browser, the
ClamAV options, the command preview and the scan output.

## Technology

- React 18 with TypeScript, Tailwind CSS, the primitives of `ui/`,
  `lucide-react` icons; Vitest and Testing Library for the component test.

## Contents

| File | Role |
| --- | --- |
| `Header.tsx` | Page header: the signed-in user and sign-out, engine health and queue depth (`health.check`), the **Update Signatures** button (`signatures.update`) and the appearance controls. |
| `ScanTarget.tsx` | Explorer-style target browser (`scan.browse`): a locations sidebar, breadcrumbs, directory listings, file, directory and device targets. |
| `ScanOptions.tsx` | The ClamAV options with their defaults (`ClamAVOptions`): recursion, include and exclude patterns, size, file-count and recursion limits, symbolic-link following, signature database, PUA detection, the file types to scan, alert switches, and the remove, move or copy actions for detections. |
| `CommandPreview.tsx` | Shows the `clamscan` command line that matches the backend's own flag mapping. |
| `ScanOutput.tsx` | Scan status and result: the parsed ClamAV summary, detections, and the pause, resume and stop controls; only a completed scan with an explicit clean summary and zero detections is called clean. |
| `ScanOutput.test.tsx` | Tests of truthful outcomes: no clean result without a summary, failed and cancelled scans never called clean. |
| `AppearanceControls.tsx` | Dark theme and compact density buttons that call the VANTAGE design runtime. |
| `NavLink.tsx` | A React Router `NavLink` wrapper with `className`, `activeClassName` and `pendingClassName` props. |

## Subfolders

| Folder | Summary |
| --- | --- |
| [`ui/`](ui/ARCHITECTURE.md) | The shadcn/ui-style primitives on Radix UI (buttons, form controls, dialogs, menus, layout, toasts) styled with Tailwind and the design tokens; the page uses a few of them directly. |

## Related documents

- [Frontend README](../../README.md)
