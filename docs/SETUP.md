# Setup Guide

Getting this app running from nothing takes about 45 minutes. Steps 1–5 are
required; step 6 is optional integrations you can skip and come back to.

Nothing here needs a paid plan. Supabase, Firebase and Vercel free tiers are
enough for a team of a few dozen people.

---

## Contents

1. [Prerequisites](#1-prerequisites)
2. [Install the code](#2-install-the-code)
3. [Create the Supabase project](#3-create-the-supabase-project)
4. [Bootstrap your first department and admin](#4-bootstrap-your-first-department-and-admin)
5. [Firebase push notifications](#5-firebase-push-notifications)
6. [Optional integrations](#6-optional-integrations)
7. [Deploy to Vercel](#7-deploy-to-vercel)
8. [Security checklist before go-live](#8-security-checklist-before-go-live)
9. [Make it yours](#9-make-it-yours)
10. [Troubleshooting](#10-troubleshooting)
11. [Codebase tour](#11-codebase-tour)

---

## 1. Prerequisites

| Thing | Version / note |
|---|---|
| Node.js | 20 or newer (`node -v`) |
| npm | ships with Node |
| Git | any recent version |
| Supabase account | free tier — supabase.com |
| Firebase account | free tier — console.firebase.google.com, only if you want push notifications |
| Vercel account | free tier — only when you deploy |

Everything runs on Windows, macOS and Linux. No Docker, no local Postgres.

---

## 2. Install the code

```bash
git clone <this-repo-url> vp-app
cd vp-app
npm install
cp .env.example .env.local
```

Leave `.env.local` empty for now — the next step produces the values.

> **Windows note:** `cp` works in Git Bash and PowerShell 7+. In older
> PowerShell use `Copy-Item .env.example .env.local`.

---

## 3. Create the Supabase project

Supabase gives you the Postgres database, the auth system, and the
row-level-security layer. All three are needed.

### 3.1 Create the project

1. supabase.com → **New project**.
2. Name it whatever you like.
3. **Save the database password** somewhere safe — it is shown once.
4. Pick the region closest to your team. Latency here is felt on every screen.
5. Wait ~2 minutes for provisioning.

### 3.2 Create the schema

1. Left sidebar → **SQL Editor** → **New query**.
2. Open `supabase/schema.sql` from this repo, copy the whole file, paste it in.
3. **Run**.

You should see `Success. No rows returned`. That one file creates all 13 tables,
their indexes, the JWT-claims trigger, the RLS helper functions, and every
row-level-security policy. It is idempotent — safe to run again if you are
unsure whether it finished.

Verify: **Table Editor** should now list `assignment_segments`, `assignments`,
`departments`, `equipment`, `leaves`, `logs`, `notifications`,
`planner_draft_assignments`, `push_tokens`, `shoots`, `transactions`,
`user_sessions`, `users`.

> **Worth knowing:** `schema.sql` was reconstructed from the application code —
> every column the app reads or writes, with the types the code implies — rather
> than dumped from an existing database. It is complete for a fresh install, but
> if you hit a type or default that doesn't match what a screen expects, the
> mismatch is here and not in the app. `src/lib/storage.ts` is the reference for
> what each column really holds.

### 3.3 Turn on authentication

**Authentication → Providers**:

- **Email** — enable. For a small internal team also turn **Confirm email**
  *off* (Authentication → Providers → Email), otherwise every new signup waits
  on an inbox before an admin can even see them.
- **Google** — optional, but recommended if your team already has Google
  accounts. It is also required if you want the Google Calendar sync in step 6.
  You will need an OAuth client from Google Cloud Console; paste its client ID
  and secret into the Supabase Google provider, and add the callback URL
  Supabase shows you to the Google client's authorised redirect URIs.

### 3.4 Copy the keys into `.env.local`

**Project Settings → API**:

| Supabase field | `.env.local` variable |
|---|---|
| Project URL | `NEXT_PUBLIC_SUPABASE_URL` |
| `anon` `public` key | `NEXT_PUBLIC_SUPABASE_ANON_KEY` |
| `service_role` `secret` key | `SUPABASE_SERVICE_ROLE_KEY` |

The `service_role` key bypasses every RLS policy in the database. It belongs in
`.env.local` and in Vercel's environment variables, and nowhere else — not in a
`NEXT_PUBLIC_` variable, not in client code, not in a screenshot, not in chat.
If it leaks, rotate it immediately in the same Supabase settings page.

Also set:

```env
NEXT_PUBLIC_APP_URL=http://localhost:3000
```

---

## 4. Bootstrap your first department and admin

This is the one step you cannot do through the UI, because the UI needs an admin
to exist first. Order matters: department → signup → promote.

### 4.1 Create a department

SQL Editor → new query:

```sql
insert into public.departments (name, slug, enabled_features, settings)
values (
    'Video Production',
    'video-production',
    '{inventory,shoots,calendar,crew_management,leaves}',
    '{"returnVerification": "manager"}'::jsonb
);
```

**`enabled_features`** controls which sections appear in the sidebar and bottom
tab bar for this department. Valid values, exactly these five:

| Slug | What it turns on |
|---|---|
| `inventory` | Equipment list, checkout, returns, verification |
| `shoots` | Shoot planning and crew assignment |
| `calendar` | Calendar view of shoots |
| `crew_management` | User and role administration |
| `leaves` | Leave requests and approvals |

**`settings.returnVerification`** decides how a returned item gets back to
`AVAILABLE`:

| Value | Behaviour |
|---|---|
| `none` | A return with no reported issue goes straight back to available |
| `checkout` | The return waits until the *next* person checking it out confirms its condition — two people, no manager needed |
| `manager` | Every return waits for a manager to verify it |

An item returned *with* a reported issue always waits for a manager, whatever
the mode.

You can add more departments later from **Admin → Departments** in the UI.

### 4.2 Sign up through the app

```bash
npm run dev
```

Open http://localhost:3000, switch the login form to **Sign up**, and register
with your own email. Pick the department you just created.

You will land on `/inactive`. That is correct — every new signup is created
`PENDING` with role `CREW` and cannot use the app until activated.

### 4.3 Promote yourself to super admin

SQL Editor, using the email you just signed up with:

```sql
update public.users
set role   = 'SUPER_ADMIN',
    status = 'ACTIVE'
where email = 'you@example.com';
```

Now **sign out and sign back in**. This matters: the middleware reads your role
from the JWT, not the database, and the JWT is only reissued on login. Until you
re-login you will still be treated as pending crew.

From here everything else is UI work — **Admin → Users** to activate teammates
and set roles, **Inventory → Add** to enter equipment.

### 4.4 The role model

| Role | Can do |
|---|---|
| `SUPER_ADMIN` | Everything, across all departments; can switch to a "Global" view |
| `ADMIN` | Everything within their own department |
| `MANAGER` | Verify returns, manage inventory, plan shoots |
| `FINANCE_MANAGER` | Shoot expense tracking |
| `CREW` | Check out and return equipment, see their own assignments and leave |

Roles are enforced in three places, and all three must agree: the JWT claim used
by `src/middleware.ts`, the guards inside each page, and the RLS policies in the
database. If you add a role, update all three plus the `users_role_check`
constraint in `supabase/schema.sql`.

---

## 5. Firebase push notifications

Skip this if you don't need push. The app works without it; you just won't get
notifications when the browser is closed. In-app notifications still work.

### 5.1 Create the Firebase project

1. console.firebase.google.com → **Add project**.
2. Skip Google Analytics.
3. Project overview → **Add app** → **Web** (`</>` icon). Register it.
4. Copy the `firebaseConfig` values it shows you into `.env.local`:
   `NEXT_PUBLIC_FIREBASE_API_KEY`, `AUTH_DOMAIN`, `PROJECT_ID`,
   `STORAGE_BUCKET`, `MESSAGING_SENDER_ID`, `APP_ID`.

### 5.2 Get the VAPID key

**Project settings → Cloud Messaging → Web configuration → Web Push
certificates → Generate key pair**. Copy it to
`NEXT_PUBLIC_FIREBASE_VAPID_KEY`.

### 5.3 Get the server credentials

**Project settings → Service accounts → Generate new private key**. A JSON file
downloads. From it:

```env
FIREBASE_CLIENT_EMAIL=firebase-adminsdk-xxxxx@your-project.iam.gserviceaccount.com
FIREBASE_PRIVATE_KEY="-----BEGIN PRIVATE KEY-----\nMIIEv...\n-----END PRIVATE KEY-----\n"
```

Keep the surrounding double quotes and the literal `\n` sequences exactly as
they appear in the JSON. This is a real private key — same handling rules as the
service-role key.

### 5.4 Paste the config into the two service workers

Service workers run outside the bundler and cannot read `process.env`, so the
config is hardcoded in two files. Both currently contain `YOUR_*` placeholders:

- `public/firebase-messaging-sw.js`
- `worker/index.js`

Replace the placeholders in both with the same six values from step 5.1. These
are the public web config values, safe to commit.

If you skip this, push notifications fail with
`Missing App configuration value: "projectId"`.

---

## 6. Optional integrations

Each of these is independent. Nothing breaks if you leave the variables blank.

### Google Calendar sync

Pushes shoots to the creator's Google Calendar. Requires the Google auth
provider from step 3.3, because the app reuses the OAuth provider token from
the Supabase session.

1. Google Cloud Console → **APIs & Services** → enable the **Google Calendar
   API**.
2. Use the same OAuth client you configured for Supabase.
3. Set `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` in `.env.local`.
4. The scope requested is `https://www.googleapis.com/auth/calendar.events`.

### Leave-request emails

Uses Gmail SMTP via nodemailer.

1. On the sending Google account, enable 2-factor auth, then create an **App
   Password** (Google Account → Security → App passwords).
2. `NODEMAILER_USER_EMAIL` = the address, `NODEMAILER_APP_PASSWORD` = the
   16-character app password. Not the account password.

### Jira Service Desk import

Lets an admin paste a ticket ID into the shoot form and pull in venue, dates,
crew and point-of-contact. This one is very specific to how a Jira instance is
configured — expect to edit `supabase/functions/fetch-ticket-details/index.ts`
to match your own field names.

```bash
npm i -g supabase
supabase login
supabase link --project-ref YOUR_PROJECT_REF
supabase secrets set JIRA_USER_EMAIL=you@example.com JIRA_API_TOKEN=xxx JIRA_DOMAIN=servicedesk.example.com
supabase functions deploy fetch-ticket-details
```

Also set `NEXT_PUBLIC_JIRA_DOMAIN` in `.env.local` so the UI can build ticket
links.

Deploy the function **with JWT verification on** (the default). Do not use
`--no-verify-jwt` — that makes the endpoint callable by anyone on the internet
with your Jira credentials behind it.

### WhatsApp crew messages

`src/lib/whatsapp.ts` needs no setup or API key. It builds a formatted message
and opens `wa.me` with it prefilled; a human presses send. The greeting and
footer are hardcoded in that file — edit them to suit your team.

---

## 7. Deploy to Vercel

1. Push your repo to GitHub.
2. vercel.com → **Add New** → **Project** → import the repo.
3. Framework preset: **Next.js**. Build command and output directory: leave the
   defaults.
4. **Environment Variables**: add every non-empty line from your `.env.local`.
   Set `NEXT_PUBLIC_APP_URL` to your real deployment URL, not localhost.
5. Deploy.

Notes that will save you a bad afternoon:

- The build uses webpack, not Turbopack (`next build --webpack` in
  `package.json`). Turbopack builds are not tested here.
- `next.config.ts` pins `outputFileTracingRoot` to the project directory. Keep
  it. Without the pin, a stray `package-lock.json` in a parent directory makes
  Next.js infer the wrong workspace root, which breaks Tailwind/PostCSS
  resolution — the build succeeds but ships unstyled pages.
- The PWA service worker is disabled in development and generated at build time.
  `public/sw.js` and `public/worker-*.js` are build output; they are gitignored
  and should not be committed.
- If you want separate production and staging databases, create two Supabase
  projects and scope each set of Vercel environment variables to the
  Production / Preview environment respectively.

---

## 8. Security checklist before go-live

Work through this before real people and real equipment data go in.

- [ ] **`.env.local` is gitignored and was never committed.** Check with
      `git log --all --diff-filter=A --name-only -- '.env*'` — it should print
      nothing.
- [ ] **The `service_role` key is only in Vercel env vars and your local
      `.env.local`.** Grep the repo for it before every push.
- [ ] **RLS is enabled on all 13 tables.** Supabase warns you in the dashboard
      if any table is unprotected. `schema.sql` enables it everywhere, but
      verify after any manual table change.
- [ ] **Read the RLS commentary in `supabase/schema.sql` section 17.** The
      shipped baseline lets any signed-in active user read the equipment,
      transaction and shoot tables for the whole instance. That matches how the
      app behaves, but if you run several departments that should not see each
      other, tighten those policies to compare `department_id` against the
      caller's. Test with a real non-admin account: a too-tight policy returns
      an empty array rather than an error, so it looks like missing data, not a
      permission problem.
- [ ] **New signups default to `PENDING`.** Keep it that way. It is the only
      thing stopping anyone who finds your URL from creating a working account.
- [ ] **Edge functions deploy with JWT verification enabled.**
- [ ] **Rotate any key that has ever been pasted into a chat, ticket, or doc.**
- [ ] **Decide whether your repo should be public.** The code is safe to share;
      the risk is that a future commit adds a key. If in doubt, keep it private.

---

## 9. Make it yours

### Branding

`public/` intentionally ships without icons — supply your own:

| File | Used by |
|---|---|
| `favicon.png` | browser tab |
| `icon-192.png`, `icon-512.png` | PWA install, `manifest.json` |
| `apple-touch-icon.png` | iOS home screen |
| `logo.png`, `vp-logo.png` | in-app header and login screen |

`node scripts/generate-icons.js` regenerates the sized PNGs from one source
image (needs `sharp`, already a dev dependency).

Then edit `public/manifest.json` — `name`, `short_name`, `description`,
`theme_color` — and `APP_CONFIG.name` in `src/lib/config.ts`.

### Vocabulary

The app says "Shoot" and "Crew" by default, or "Event" and "Team" for
event-flavoured departments. That mapping lives in
`src/lib/department-labels.ts`. To override per department without touching
code, put labels in the department's `settings`:

```sql
update public.departments
set settings = settings || '{"uiLabels": {
    "workSingular": "Session",
    "workPlural": "Sessions",
    "teamPlural": "Engineers",
    "leadLabel": "Session Lead"
}}'::jsonb
where slug = 'your-department';
```

### Equipment categories and barcodes

Barcodes are generated from item metadata in
`src/lib/equipment-barcodes.ts` — brand, model, connector ends for cables. If
your inventory is not camera gear, this is the file to rewrite. Categories are
free-text on the `equipment` row; there is no enum to update.

### Theme

`PreferencesProvider` stores theme, accent colour and density in
`localStorage` under the `vpub_` prefix and applies them as `data-*` attributes
on `<html>`. Colour tokens live in `src/app/globals.css`.

---

## 10. Troubleshooting

**`Missing App configuration value: "projectId"`**
Step 5.4 — the Firebase config was not pasted into
`public/firebase-messaging-sw.js` and `worker/index.js`.

**Signed in, but every list is empty**
Almost always RLS. Open the browser console: supabase-js returns
`{ data: [], error: null }` when a policy denies a read, so it looks like empty
data. Check the caller's `status` is `ACTIVE` and their `department_id` matches
the rows.

**"Forbidden: Admin access required" after promoting yourself**
Sign out and back in. The middleware reads role from the JWT, which is only
reissued at login (step 4.3).

**`relation "public.xxx" does not exist`**
`schema.sql` did not finish. Re-run it; it is idempotent.

**`npm run build` fails with `Error: supabaseUrl is required`**
Expected with an empty `.env.local`. Several API routes construct their Supabase
client at module scope, and Next.js evaluates those modules while collecting
page data, so the build needs real values — not just runtime. At minimum
`NEXT_PUBLIC_SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_ANON_KEY` and
`SUPABASE_SERVICE_ROLE_KEY` must be set before building. The same applies on
Vercel: add the environment variables *before* the first deploy, or it fails at
"Collecting page data". `npm run dev` is more forgiving and will start without
them.

**Styles missing after deploy, build logs clean**
The workspace-root problem. Confirm `outputFileTracingRoot` is still set in
`next.config.ts` and that no `package-lock.json` exists in the parent directory
of the project.

**Service worker serving stale pages in development**
The PWA is disabled in dev, but a previously registered worker can survive.
DevTools → Application → Service Workers → Unregister, then hard reload.

**Push notification arrives on one device only**
Expected on old data. `users.fcm_token` is the legacy single-device column;
`push_tokens` is the multi-device table. Registration writes to `push_tokens`.

---

## 11. Codebase tour

```
src/
  app/                    Next.js App Router — one directory per route
    api/                  Server routes; the only place the service-role key is used
      admin/              Admin-only endpoints, role-checked against the DB
    admin/                Admin UI (users, departments, logs, notifications)
    checkout/ returns/ verification/    The equipment lifecycle
    inventory/            Item list, detail, add, bulk add
    shoots/ calendar/     Scheduling and crew planning
    transactions/         Checkout history
  components/             Shared UI. ShootPlanner.tsx and QRScanner.tsx are the big ones
  hooks/                  React Query wrappers over storage.ts (useInventory, useShoots…)
  lib/
    storage.ts            EVERY database query lives here. Start reading here
    supabase.ts           Browser client
    supabase-admin.ts     Service-role client — server only
    auth.tsx              Session, profile sync, PENDING/SUSPENDED redirects
    department-context.tsx   Active department + hasFeature()
    preferences-context.tsx  Theme, accent, density
    return-verification.ts   The per-department return sign-off rules
    equipment-barcodes.ts    Barcode generation from item metadata
  middleware.ts           Edge auth + RBAC. Fast path reads JWT claims
  types/index.ts          Every shared type. The schema's source of truth
supabase/
  schema.sql              Run once on a fresh project
  functions/              Edge functions (Deno)
docs/                     This guide and the architecture notes
workflow-blueprint/       Flow diagrams and written walkthroughs of each subsystem
```

Two conventions worth knowing before you edit anything:

**Database columns are `snake_case`; TypeScript is `camelCase`.** The mapping is
done by hand in `src/lib/storage.ts`. If you add a column, add it to the mapping
in both the read and the write function, or it will silently not persist.

**`transactions.notes` is dual-purpose.** It holds free text *and* an encoded
block describing manual (non-barcoded) items. Always go through
`src/lib/transaction-manual-items.ts`; never read or write that column raw.

Further reading in `docs/`: `APPLICATION_WORKFLOW_DIAGRAM.md`,
`DEPARTMENT_CONFIGURATION_ARCHITECTURE.md`, `MULTI_TENANCY_STRATEGY.md`,
`SCALABLE_ARCHITECTURE_PLAN.md`, `local-https-debugging.md` (needed for testing
the camera-based QR scanner on a phone, which requires HTTPS).
