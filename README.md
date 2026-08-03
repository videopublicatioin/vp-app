# VP App

A progressive web app for running a video production team: equipment
checkout and return, shoot scheduling, crew assignment, leave requests and
expense tracking. Built to be used on a phone in a gear room, offline, by
people who are in a hurry.

**→ [docs/SETUP.md](docs/SETUP.md) — start here. Full setup takes about 45
minutes.**

---

## What it does

**Equipment lifecycle.** Scan a QR code to check gear out, record its condition,
and hand it back. Returns route through a per-department verification policy —
straight back to the shelf, cleared by the next person who takes it, or held for
a manager. Anything returned with a reported fault always waits for a manager.
Items without barcodes (batteries, consumables, borrowed odds and ends) ride
along on the same transaction as manual items.

**Shoots and crew.** Plan shoots, drag crew onto them in a planner that keeps
drafts private until you publish, assign people to specific time windows within
a shoot rather than the whole day, and notify them over push and WhatsApp.
Optional Google Calendar sync and Jira Service Desk import.

**Multi-department.** One deployment serves several teams. Each department has
its own equipment, users, shoots and feature set — turn inventory, shoots,
calendar, crew management and leaves on or off per department. It also relabels
itself: "Shoot"/"Crew" for a video team, "Event"/"Team" for an events team, or
whatever you configure.

**Offline-first.** React Query with IndexedDB persistence, plus a Workbox
service worker. The gear room is usually the place with no signal.

**Audited.** Every checkout, return, verification and edit is written to an
append-only log table, scoped by department, readable per row.

## Stack

Next.js 16 (App Router) · React 19 · TypeScript strict · Tailwind CSS v4 ·
Supabase (Postgres + Auth + RLS + Realtime) · React Query v5 ·
Firebase Cloud Messaging · `@ducanh2912/next-pwa`

## Quick start

```bash
npm install
cp .env.example .env.local     # then fill it in — see docs/SETUP.md
npm run dev
```

You also need a Supabase project with `supabase/schema.sql` applied, and a first
admin user. Both are covered in the setup guide; neither works by guessing.

## Scripts

```bash
npm run dev          # dev server (Turbopack)
npm run dev:mobile   # dev server on 0.0.0.0 for testing on a real phone
npm run dev:https    # HTTPS dev server — required to use the camera QR scanner
npm run build        # production build (webpack, not Turbopack)
npm start            # serve the production build
npm run lint         # ESLint
```

There is no test suite.

## Layout

| Path | What lives there |
|---|---|
| `src/lib/storage.ts` | Every database query. The first file to read |
| `src/types/index.ts` | Every shared type; effectively the schema contract |
| `src/middleware.ts` | Edge auth and role checks |
| `src/hooks/` | React Query wrappers over `storage.ts` |
| `supabase/schema.sql` | Complete database schema — run once on a new project |
| `docs/` | Setup guide and architecture notes |
| `workflow-blueprint/` | Diagrams and walkthroughs of each subsystem |

Fuller tour in [docs/SETUP.md § 11](docs/SETUP.md#11-codebase-tour).

## Security

Read [docs/SETUP.md § 8](docs/SETUP.md#8-security-checklist-before-go-live)
before putting real data in. The short version:

- `SUPABASE_SERVICE_ROLE_KEY` and `FIREBASE_PRIVATE_KEY` are server-only and
  bypass all access control. Never let them near a `NEXT_PUBLIC_` variable.
- Row Level Security is enabled on all 13 tables. The shipped policies are
  deliberately broad — any signed-in active user can read the operational
  tables. Section 17 of `supabase/schema.sql` explains what to tighten if your
  departments must not see each other.
- New signups are created `PENDING` and cannot use the app until an admin
  activates them. Keep that default.

## License

MIT — see [LICENSE](LICENSE). Use it, change it, ship it; keep the copyright
notice.
