<!-- Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com -->
# Antivirus web frontend — architecture

**Folder:** `Security/Antivirus/frontend/`

**Authors:** INFRA AI OU (main author), with the help of Haxor AI OU and Yameveo.

The React and Vite web interface of INFRA-AV, the `web` version component.
It signs users in (MUUUUI single sign-on, Linux PAM or the local fallback
account), builds `clamscan` requests with a command preview, queues them
through the backend's POST-only action API, follows their status with pause,
resume and stop, shows engine health and signature updates, and downloads
HTML reports. The platform builds it in parallel with the other modules and
publishes `dist/` as the gateway's `/av-app/` embed; the native installer can
also serve it on the retired standalone HTTPS front.

## Technology

- Vite 6 with `@vitejs/plugin-react-swc`, React 18, TypeScript 5, React
  Router 7, TanStack Query, Tailwind CSS 3 with PostCSS and Autoprefixer,
  shadcn/ui-style components on Radix UI, `lucide-react`.
- The VANTAGE design system release in `src/vantage-design`, verified before
  every build.
- Vitest with jsdom and Testing Library; ESLint 10 with `typescript-eslint`;
  npm (`package-lock.json`) as the installers' package manager, with Bun lock
  files also present.

## Contents

| File | Role |
| --- | --- |
| `package.json`, `package-lock.json`, `bun.lock`, `bun.lockb` | Dependencies and scripts: `dev`, `build` and `build:dev` (each preceded by `scripts/version.sh check` and the design system's `verify.py --check`), `lint`, `test`, `preview`. |
| `vite.config.ts` | Base path from `VITE_BASE`, the `@` alias to `src/`, the design runtime plugin, and a build plugin that verifies `src/vantage-design` and copies it to `dist/vantage-design`; `lovable-tagger` only in development mode. |
| `design-runtime.ts` | Vite plugin that injects the design system's appearance runtime as the first script of `index.html`, so a saved dark theme or compact density applies before CSS and React paint. |
| `index.html`, `logo.png` | The HTML entry and the logo used by the header and sign-in page (the native installer requires it). |
| `tailwind.config.ts`, `postcss.config.js`, `components.json` | Tailwind theme and content globs (`*.ts`, `*.tsx`), PostCSS plugins, shadcn/ui settings. |
| `tsconfig.json`, `tsconfig.app.json`, `tsconfig.node.json`, `eslint.config.js` | TypeScript projects (non-strict) and lint rules. |
| `vitest.config.ts` | Unit tests in jsdom with `src/test/setup.ts`. |
| `playwright.config.ts`, `playwright-fixture.ts` | Playwright configuration from the original project template; no browser test exists. |
| `README.md`, `.gitignore` | Responsibilities and development commands; ignored build output and logs. |

## Subfolders

| Folder | Summary |
| --- | --- |
| [`src/`](src/ARCHITECTURE.md) | The application: providers and sign-in gate, the scan page, the scanner components and UI primitives, the session context, the typed API client, the test setup, and the verified design-system snapshot. |
| `public/` | `robots.txt`, `placeholder.svg` and the generated `version.json`. No ARCHITECTURE.md: Vite copies the folder verbatim into the published web root. |
| `dist/` | Build output. No ARCHITECTURE.md: generated, not in git. |
| `node_modules/` | Installed npm packages. No ARCHITECTURE.md: third-party code, not in git. |

## How it works

In development, `VITE_API_BASE=http://127.0.0.1:5000 npm run dev` serves the
app on port 8080 against a native backend. The platform's web build copies
the product without `node_modules` and `dist`, runs `npm ci` and
`npm run build` with `VITE_BASE=/av-app/` and `VITE_API_BASE=/av-app`, checks
the design snapshot and the version file, and publishes the result to
`/opt/muuuui/av-app`.

## Related documents

- [Frontend README](README.md)
- [Antivirus README](../README.md#frontend-notes)
