<!-- Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com -->
# Antivirus frontend test setup — architecture

**Folder:** `Security/Antivirus/frontend/src/test/`

**Authors:** INFRA AI OU (main author), with the help of Haxor AI OU and Yameveo.

The Vitest setup of the frontend. `vitest.config.ts` runs every
`src/**/*.{test,spec}.{ts,tsx}` file in jsdom and loads `setup.ts` first.

## Technology

- Vitest with jsdom, `@testing-library/jest-dom` matchers.

## Contents

| File | Role |
| --- | --- |
| `setup.ts` | Loads the jest-dom matchers and stubs `window.matchMedia`, which jsdom lacks. |
| `example.test.ts` | A placeholder test that always passes. |

## Related documents

- [Verification in the Antivirus README](../../../README.md#verification)
