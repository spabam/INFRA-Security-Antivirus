<!-- Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com -->
# Antivirus UI primitives — architecture

**Folder:** `Security/Antivirus/frontend/src/components/ui/`

**Authors:** INFRA AI OU (main author), with the help of Haxor AI OU and Yameveo.

The component library of the standalone Antivirus frontend, in the shadcn/ui
style (`components.json`: style `default`, base colour slate, CSS variables):
one file per primitive, built on Radix UI and styled with Tailwind CSS
classes and the VANTAGE design tokens. The application imports only a few of
them directly (`button`, `dialog`, `select`, `toast` and `toaster`, `tooltip`,
`sonner`); the others stay available for the pages.

## Technology

- React 18 with TypeScript; Radix UI primitives (`@radix-ui/react-*`);
  `class-variance-authority`, `clsx` and `tailwind-merge` (through `cn()` in
  `@/lib/utils`) for variants; `lucide-react` icons.
- Wrappers of other libraries: `cmdk` (command), `vaul` (drawer), `sonner`
  (toasts), `recharts` (chart), `react-day-picker` (calendar),
  `embla-carousel-react` (carousel), `input-otp`, `react-hook-form` (form),
  `react-resizable-panels` (resizable).

## Contents

| Files | Role |
| --- | --- |
| `button.tsx`, `input.tsx`, `textarea.tsx`, `label.tsx`, `checkbox.tsx`, `radio-group.tsx`, `switch.tsx`, `slider.tsx`, `select.tsx`, `toggle.tsx`, `toggle-group.tsx`, `input-otp.tsx`, `form.tsx`, `calendar.tsx` | Form controls and their variants. |
| `dialog.tsx`, `alert-dialog.tsx`, `sheet.tsx`, `drawer.tsx`, `popover.tsx`, `hover-card.tsx`, `tooltip.tsx`, `dropdown-menu.tsx`, `context-menu.tsx`, `menubar.tsx`, `navigation-menu.tsx`, `command.tsx` | Overlays, menus and the command palette. |
| `card.tsx`, `table.tsx`, `tabs.tsx`, `accordion.tsx`, `collapsible.tsx`, `separator.tsx`, `scroll-area.tsx`, `resizable.tsx`, `aspect-ratio.tsx`, `sidebar.tsx`, `breadcrumb.tsx`, `pagination.tsx`, `carousel.tsx` | Layout and navigation. |
| `alert.tsx`, `badge.tsx`, `avatar.tsx`, `progress.tsx`, `skeleton.tsx`, `chart.tsx` | Status and data display. |
| `toast.tsx`, `toaster.tsx`, `use-toast.ts`, `sonner.tsx` | Toast notifications (Radix toasts and Sonner). |

## Related documents

- [Frontend README](../../../README.md)
- [VANTAGE design system section of the Antivirus README](../../../../README.md#vantage-design-system)
