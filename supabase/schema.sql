-- ============================================================================
-- VP App — full database schema
--
-- Run this ONCE against a fresh Supabase project (SQL Editor → New query →
-- paste → Run). It is idempotent: safe to re-run.
--
-- It creates every table, index, function, trigger and RLS policy the app
-- needs. There are no data rows here — you create your own users, departments
-- and equipment through the app UI after setup.
--
-- Order matters: departments → users → everything else (foreign keys).
-- ============================================================================

-- gen_random_uuid()
create extension if not exists pgcrypto;


-- ============================================================================
-- 1. departments
--
-- Every other table carries a department_id. A department is a tenant: its own
-- equipment, users, shoots and transactions. `enabled_features` drives the
-- per-department feature flags read by hasFeature() in department-context.tsx.
-- `settings` is a free-form blob (see DepartmentSettings in src/types/index.ts):
-- returnVerification mode, custom UI labels, and anything added later.
-- ============================================================================
create table if not exists public.departments (
    id                uuid primary key default gen_random_uuid(),
    name              text not null,
    slug              text not null unique,
    enabled_features  text[] not null default '{}',
    settings          jsonb  not null default '{}'::jsonb,
    created_at        timestamptz not null default now()
);


-- ============================================================================
-- 2. users
--
-- Profile table mirroring auth.users. `id` is TEXT holding the auth user's
-- UUID as a string — the app compares it with auth.uid()::text throughout, so
-- keep the type as text.
--
-- New self-signups land as PENDING and are redirected to /inactive until an
-- admin activates them. Admin-created users start ACTIVE.
-- ============================================================================
create table if not exists public.users (
    id                        text primary key,
    name                      text not null,
    email                     text not null unique,
    role                      text not null default 'CREW',
    status                    text not null default 'PENDING',
    active                    boolean,              -- deprecated, superseded by status
    fcm_token                 text,                 -- legacy single-device token; see push_tokens
    avatar_url                text,
    department_id             uuid references public.departments(id) on delete set null,
    is_primary_leave_approver boolean not null default false,
    can_manage_expenses       boolean not null default false,
    can_be_assigned_to_shoots boolean not null default false,
    created_at                timestamptz not null default now()
);

-- Named constraints: adding a role later means dropping and re-adding these.
alter table public.users drop constraint if exists users_role_check;
alter table public.users add constraint users_role_check
    check (role in ('SUPER_ADMIN', 'ADMIN', 'FINANCE_MANAGER', 'MANAGER', 'CREW'));

alter table public.users drop constraint if exists users_status_check;
alter table public.users add constraint users_status_check
    check (status in ('PENDING', 'ACTIVE', 'SUSPENDED'));

comment on column public.users.can_be_assigned_to_shoots is
    'Controls whether this user appears in shoot planner assignment pools.';

create index if not exists users_department_id_idx on public.users(department_id);
create index if not exists users_role_idx           on public.users(role);


-- ============================================================================
-- 3. equipment
--
-- The physical items. `barcode` is what the QR scanner reads; it is generated
-- from metadata by src/lib/equipment-barcodes.ts. `metadata` holds brand,
-- model, size, cable connector ends, and the activeIssue record written when
-- someone reports damage on return.
-- ============================================================================
create table if not exists public.equipment (
    id             text primary key,
    name           text not null,
    category       text,
    barcode        text unique,
    status         text not null default 'AVAILABLE',
    location       text,
    condition      text not null default 'OK',
    serial_number  text,
    metadata       jsonb not null default '{}'::jsonb,
    assigned_to    text,                            -- users.id of the current holder
    last_activity  timestamptz,
    created_at     timestamptz not null default now(),
    department_id  uuid references public.departments(id) on delete set null
);

alter table public.equipment drop constraint if exists equipment_status_check;
alter table public.equipment add constraint equipment_status_check
    check (status in ('AVAILABLE', 'CHECKED_OUT', 'PENDING_VERIFICATION', 'LOST', 'DAMAGED', 'MAINTENANCE'));

alter table public.equipment drop constraint if exists equipment_condition_check;
alter table public.equipment add constraint equipment_condition_check
    check (condition in ('OK', 'SCRATCHES', 'NOT_FUNCTIONING', 'NEEDS_BATTERY', 'LOOSE_MOUNT', 'DAMAGED'));

create index if not exists equipment_department_id_idx on public.equipment(department_id);
create index if not exists equipment_status_idx        on public.equipment(status);
create index if not exists equipment_assigned_to_idx   on public.equipment(assigned_to);
create index if not exists equipment_category_idx      on public.equipment(category);


-- ============================================================================
-- 4. shoots
--
-- The job/event container. `created_by` stores the creator's NAME (not id) —
-- historical, and merge_users() below relies on it. `shoot_number` is the
-- human-facing sequential number shown in the UI. `expenses` is a jsonb array
-- of {id, type, amount, campaign}.
-- ============================================================================
create table if not exists public.shoots (
    id                  text primary key,
    title               text not null,
    description         text,
    location            text,
    status              text not null default 'CONFIRMED',
    start_time          timestamptz not null,
    end_time            timestamptz,
    poc_name            text,
    poc_contact         text,
    required_roles      jsonb not null default '[]'::jsonb,
    created_by          text,
    google_event_id     text,
    cancellation_reason text,
    shoot_number        bigserial,
    jira_ticket_id      text,
    expenses            jsonb not null default '[]'::jsonb,
    created_at          timestamptz not null default now(),
    department_id       uuid references public.departments(id) on delete set null
);

alter table public.shoots drop constraint if exists shoots_status_check;
alter table public.shoots add constraint shoots_status_check
    check (status in ('DRAFT', 'CONFIRMED', 'CANCELLED'));

create index if not exists shoots_department_id_idx on public.shoots(department_id);
create index if not exists shoots_start_time_idx    on public.shoots(start_time);
create index if not exists shoots_status_idx        on public.shoots(status);


-- ============================================================================
-- 5. transactions
--
-- One checkout. `items` is a text[] of equipment ids; `additional_users` a
-- text[] of co-borrower user ids. `pre_checkout_conditions` /
-- `post_return_conditions` map equipment id -> condition string.
--
-- `notes` is dual-purpose: free text PLUS an encoded block holding manual
-- (non-barcoded) items. Always read/write it through
-- src/lib/transaction-manual-items.ts, never raw.
-- ============================================================================
create table if not exists public.transactions (
    id                       text primary key,
    system_id                uuid default gen_random_uuid(),
    display_id               text,
    user_id                  text not null,
    items                    text[] not null default '{}',
    timestamp_out            timestamptz not null default now(),
    timestamp_in             timestamptz,
    project                  text,
    shoot_id                 text references public.shoots(id) on delete set null,
    pre_checkout_conditions  jsonb not null default '{}'::jsonb,
    post_return_conditions   jsonb,
    status                   text not null default 'OPEN',
    additional_users         text[] not null default '{}',
    notes                    text,
    created_at               timestamptz not null default now(),
    department_id            uuid references public.departments(id) on delete set null
);

alter table public.transactions drop constraint if exists transactions_status_check;
alter table public.transactions add constraint transactions_status_check
    check (status in ('OPEN', 'CLOSED'));

create index if not exists transactions_user_id_idx       on public.transactions(user_id);
create index if not exists transactions_status_idx        on public.transactions(status);
create index if not exists transactions_shoot_id_idx      on public.transactions(shoot_id);
create index if not exists transactions_department_id_idx on public.transactions(department_id);
create index if not exists transactions_timestamp_out_idx on public.transactions(timestamp_out desc);


-- ============================================================================
-- 6. assignments — published crew assignments on a shoot
-- ============================================================================
create table if not exists public.assignments (
    id            text primary key,
    shoot_id      text not null references public.shoots(id) on delete cascade,
    user_id       text not null references public.users(id) on delete cascade,
    role          text not null,
    status        text not null default 'PENDING',
    created_at    timestamptz not null default now(),
    department_id uuid references public.departments(id) on delete set null
);

alter table public.assignments drop constraint if exists assignments_status_check;
alter table public.assignments add constraint assignments_status_check
    check (status in ('PENDING', 'ACCEPTED', 'DECLINED'));

create index if not exists assignments_shoot_id_idx      on public.assignments(shoot_id);
create index if not exists assignments_user_id_idx       on public.assignments(user_id);
create index if not exists assignments_department_id_idx on public.assignments(department_id);


-- ============================================================================
-- 7. planner_draft_assignments — unpublished planner scratchpad
--
-- Admins drag crew onto shoots in the planner; nothing is notified until they
-- hit Publish, at which point rows move to `assignments` and are deleted here.
-- ============================================================================
create table if not exists public.planner_draft_assignments (
    id            text primary key,
    shoot_id      text not null references public.shoots(id) on delete cascade,
    user_id       text not null references public.users(id) on delete cascade,
    role          text not null,
    created_by    text references public.users(id) on delete set null,
    created_at    timestamptz not null default now(),
    department_id uuid references public.departments(id) on delete set null,
    unique (shoot_id, user_id)
);

create index if not exists planner_draft_assignments_shoot_id_idx
    on public.planner_draft_assignments(shoot_id);
create index if not exists planner_draft_assignments_user_id_idx
    on public.planner_draft_assignments(user_id);
create index if not exists planner_draft_assignments_department_id_idx
    on public.planner_draft_assignments(department_id);


-- ============================================================================
-- 8. assignment_segments — time slices within an assignment
--
-- A crew member assigned to a shoot can work specific windows rather than the
-- whole shoot. Each segment hangs off exactly one of assignment_id (published)
-- or draft_assignment_id (planner draft) — enforced by the check below.
-- ============================================================================
create table if not exists public.assignment_segments (
    id                  text primary key,
    assignment_id       text references public.assignments(id) on delete cascade,
    draft_assignment_id text references public.planner_draft_assignments(id) on delete cascade,
    shoot_id            text not null references public.shoots(id) on delete cascade,
    user_id             text not null references public.users(id) on delete cascade,
    start_time          timestamptz not null,
    end_time            timestamptz not null,
    role                text,
    note                text,
    created_by          text references public.users(id) on delete set null,
    created_at          timestamptz not null default now(),
    department_id       uuid references public.departments(id) on delete set null,
    check (end_time > start_time),
    check (
        (assignment_id is not null and draft_assignment_id is null)
        or (assignment_id is null and draft_assignment_id is not null)
    )
);

create index if not exists assignment_segments_assignment_id_idx
    on public.assignment_segments(assignment_id);
create index if not exists assignment_segments_draft_assignment_id_idx
    on public.assignment_segments(draft_assignment_id);
create index if not exists assignment_segments_shoot_user_idx
    on public.assignment_segments(shoot_id, user_id);
create index if not exists assignment_segments_department_id_idx
    on public.assignment_segments(department_id);
create index if not exists assignment_segments_time_idx
    on public.assignment_segments(start_time, end_time);


-- ============================================================================
-- 9. leaves
-- ============================================================================
create table if not exists public.leaves (
    id            text primary key,
    user_id       text not null references public.users(id) on delete cascade,
    start_date    date not null,
    end_date      date not null,
    reason        text,
    status        text not null default 'PENDING',
    approver_id   text,
    created_at    timestamptz not null default now(),
    updated_at    timestamptz not null default now(),
    department_id uuid references public.departments(id) on delete set null
);

alter table public.leaves drop constraint if exists leaves_status_check;
alter table public.leaves add constraint leaves_status_check
    check (status in ('PENDING', 'APPROVED', 'REJECTED'));

create index if not exists leaves_user_id_idx       on public.leaves(user_id);
create index if not exists leaves_department_id_idx on public.leaves(department_id);
create index if not exists leaves_status_idx        on public.leaves(status);


-- ============================================================================
-- 10. logs — append-only audit trail
-- ============================================================================
create table if not exists public.logs (
    id            text primary key,
    action        text not null,
    entity_id     text,
    user_id       text,
    timestamp     timestamptz not null default now(),
    details       text,
    old_value     jsonb,
    new_value     jsonb,
    department_id uuid references public.departments(id) on delete set null
);

create index if not exists logs_entity_id_timestamp_idx
    on public.logs (entity_id, timestamp desc);
create index if not exists logs_department_id_timestamp_idx
    on public.logs (department_id, timestamp desc);
create index if not exists logs_user_id_idx on public.logs (user_id);


-- ============================================================================
-- 11. notifications — in-app notification feed
--
-- NOTE: user_id here is uuid, not text (unlike every other table). Kept as-is
-- because the app inserts the raw auth uuid. There is deliberately no FK to
-- public.users because of the type difference.
-- ============================================================================
create table if not exists public.notifications (
    id            uuid primary key default gen_random_uuid(),
    user_id       uuid not null,
    title         text not null,
    message       text,
    link          text,
    read          boolean not null default false,
    created_at    timestamptz not null default now(),
    department_id uuid references public.departments(id) on delete set null
);

create index if not exists notifications_user_id_created_at_idx
    on public.notifications(user_id, created_at desc);


-- ============================================================================
-- 12. user_sessions — one row per device, powers "sign out everywhere"
--
-- user_id is uuid here too, same reason as notifications.
-- ============================================================================
create table if not exists public.user_sessions (
    id             uuid primary key default gen_random_uuid(),
    user_id        uuid not null,
    user_agent     text not null,
    last_active_at timestamptz not null default now(),
    created_at     timestamptz not null default now(),
    unique (user_id, user_agent)
);

create index if not exists user_sessions_user_id_idx on public.user_sessions(user_id);


-- ============================================================================
-- 13. push_tokens — one FCM token per browser/app install
--
-- Supersedes users.fcm_token so one person can get pushes on several devices.
-- ============================================================================
create table if not exists public.push_tokens (
    id           uuid primary key default gen_random_uuid(),
    user_id      text not null references public.users(id) on delete cascade,
    token        text not null unique,
    platform     text,
    user_agent   text,
    created_at   timestamptz not null default now(),
    updated_at   timestamptz not null default now(),
    last_seen_at timestamptz not null default now()
);

create index if not exists push_tokens_user_id_idx      on public.push_tokens(user_id);
create index if not exists push_tokens_last_seen_at_idx on public.push_tokens(last_seen_at);

create or replace function public.set_push_tokens_updated_at()
returns trigger as $$
begin
    new.updated_at = now();
    return new;
end;
$$ language plpgsql;

drop trigger if exists set_push_tokens_updated_at on public.push_tokens;
create trigger set_push_tokens_updated_at
    before update on public.push_tokens
    for each row execute function public.set_push_tokens_updated_at();


-- ============================================================================
-- 14. JWT custom claims
--
-- The edge middleware (src/middleware.ts) decides admin access from the JWT
-- instead of querying the DB on every request. That only works if role and
-- status are mirrored into auth.users.raw_app_meta_data — this trigger does it
-- on every insert/update of public.users.
--
-- Effect on role changes: the new role reaches middleware when the user's JWT
-- is next refreshed, not instantly. Tell an affected user to sign out and back
-- in if a role change needs to take effect immediately.
-- ============================================================================
create or replace function public.sync_user_claims()
returns trigger as $$
begin
    update auth.users
    set raw_app_meta_data =
        coalesce(raw_app_meta_data, '{}'::jsonb)
        || jsonb_build_object('role', new.role, 'status', new.status)
    where id = new.id::uuid;
    return new;
end;
$$ language plpgsql security definer;

drop trigger if exists on_profile_update on public.users;
create trigger on_profile_update
    after insert or update on public.users
    for each row execute procedure public.sync_user_claims();

-- Backfill claims for any users that already exist (no-op on a fresh project).
do $$
declare u record;
begin
    for u in select id, role, status from public.users loop
        update auth.users
        set raw_app_meta_data =
            coalesce(raw_app_meta_data, '{}'::jsonb)
            || jsonb_build_object('role', u.role, 'status', u.status)
        where id = u.id::uuid;
    end loop;
end;
$$;


-- ============================================================================
-- 15. RLS helper
--
-- "Is the caller an ACTIVE admin who may act on this department?"
-- SUPER_ADMIN passes for every department; ADMIN only for their own.
-- ============================================================================
create or replace function public.is_active_admin_for_department(target_department_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
    select exists (
        select 1
        from public.users profile
        where profile.id = auth.uid()::text
          and profile.status = 'ACTIVE'
          and (
              profile.role = 'SUPER_ADMIN'
              or (
                  profile.role = 'ADMIN'
                  and profile.department_id is not null
                  and profile.department_id = target_department_id
              )
          )
    );
$$;

revoke all on function public.is_active_admin_for_department(uuid) from public;
grant execute on function public.is_active_admin_for_department(uuid) to authenticated;


-- ============================================================================
-- 16. merge_users — fold a duplicate account into a primary one
--
-- Called from the app via supabase.rpc('merge_users', ...) when the same person
-- signed up twice (e.g. email/password once, Google once). Repoints every
-- reference, then deletes the duplicate profile row.
--
-- It does NOT delete the duplicate from auth.users — do that in the Supabase
-- dashboard afterwards, or the person can still sign in and recreate a profile.
-- ============================================================================
create or replace function public.merge_users(duplicate_email text, primary_email text)
returns void
language plpgsql
security definer
as $$
declare
    duplicate_user_id   text;
    primary_user_id     text;
    duplicate_user_name text;
    primary_user_name   text;
begin
    select id, name into duplicate_user_id, duplicate_user_name
        from public.users where email = duplicate_email limit 1;
    select id, name into primary_user_id, primary_user_name
        from public.users where email = primary_email limit 1;

    if duplicate_user_id is null then
        raise exception 'Duplicate user with email % not found', duplicate_email;
    end if;
    if primary_user_id is null then
        raise exception 'Primary user with email % not found', primary_email;
    end if;
    if duplicate_user_id = primary_user_id then
        raise exception 'Cannot merge a user into themselves';
    end if;

    update public.equipment set assigned_to = primary_user_id
        where assigned_to = duplicate_user_id;

    -- shoots.created_by stores a name, not an id.
    update public.shoots set created_by = primary_user_name
        where created_by = duplicate_user_name;

    -- Drop assignments that would collide, then repoint the rest.
    delete from public.assignments a
        where a.user_id = duplicate_user_id
          and exists (
              select 1 from public.assignments a2
              where a2.user_id = primary_user_id and a2.shoot_id = a.shoot_id
          );
    update public.assignments set user_id = primary_user_id
        where user_id = duplicate_user_id;

    delete from public.planner_draft_assignments d
        where d.user_id = duplicate_user_id
          and exists (
              select 1 from public.planner_draft_assignments d2
              where d2.user_id = primary_user_id and d2.shoot_id = d.shoot_id
          );
    update public.planner_draft_assignments set user_id = primary_user_id
        where user_id = duplicate_user_id;

    update public.assignment_segments set user_id = primary_user_id
        where user_id = duplicate_user_id;

    update public.leaves set user_id     = primary_user_id where user_id     = duplicate_user_id;
    update public.leaves set approver_id = primary_user_id where approver_id = duplicate_user_id;

    update public.logs set user_id = primary_user_id where user_id = duplicate_user_id;

    -- notifications.user_id and user_sessions.user_id are uuid.
    update public.notifications  set user_id = primary_user_id::uuid where user_id = duplicate_user_id::uuid;
    update public.user_sessions  set user_id = primary_user_id::uuid where user_id = duplicate_user_id::uuid;

    update public.push_tokens set user_id = primary_user_id where user_id = duplicate_user_id;

    update public.transactions set user_id = primary_user_id where user_id = duplicate_user_id;

    -- additional_users is text[]: swap the id, then de-duplicate.
    update public.transactions
        set additional_users = array_replace(additional_users, duplicate_user_id, primary_user_id)
        where duplicate_user_id = any(additional_users);
    update public.transactions
        set additional_users = (select array_agg(distinct elem) from unnest(additional_users) as elem)
        where primary_user_id = any(additional_users);

    delete from public.users where id = duplicate_user_id;
end;
$$;

revoke all on function public.merge_users(text, text) from public;
-- Only the server (service role) may merge. The app calls this from an
-- admin-guarded API route, never straight from the browser.


-- ============================================================================
-- 17. Row Level Security
--
-- READ THIS BEFORE GOING LIVE.
--
-- RLS is enabled on every table so the anon key alone can never read anything.
-- The baseline below is deliberately BROAD: any signed-in ACTIVE user of the
-- app can read and write the operational tables. That mirrors how the app
-- behaves today — crew genuinely need to see the equipment list, create
-- checkouts, and read shoots.
--
-- What is already tightened:
--   * logs                       — own row, own department, or admin. No update/delete ever.
--   * push_tokens                — own tokens only.
--   * planner_draft_assignments  — admins of that department only.
--   * assignment_segments        — admins of that department only.
--   * departments                — read-only from the browser; writes go through
--                                  the service-role API routes under /api/admin.
--
-- What you should tighten for your own deployment, department by department:
--   * transactions / equipment: scope select to the caller's department_id
--     rather than allowing all authenticated reads.
--   * users: crew can currently read colleague rows (needed for name lookups
--     in the planner). Consider a view exposing only id/name/avatar instead.
--
-- Test every change with a real non-admin account before shipping. A too-tight
-- policy fails silently — supabase-js returns an empty array, not an error.
--
-- One known consequence of these policies: storage.resetData() (the "wipe
-- everything" helper) cannot fully succeed from the browser. Logs are
-- append-only and notifications are own-row-delete only, so those two deletes
-- are refused. Equipment and transactions clear normally for an admin. If you
-- want a true reset, do it from the SQL editor with truncate.
-- ============================================================================

-- Helper: "is the caller a signed-in, ACTIVE user of this app?"
create or replace function public.is_active_user()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
    select exists (
        select 1 from public.users u
        where u.id = auth.uid()::text and u.status = 'ACTIVE'
    );
$$;

revoke all on function public.is_active_user() from public;
grant execute on function public.is_active_user() to authenticated;


-- ---- departments: readable by any active user, writable only server-side ----
alter table public.departments enable row level security;

drop policy if exists departments_select on public.departments;
create policy departments_select on public.departments
    for select to authenticated using (public.is_active_user());


-- ---- users ------------------------------------------------------------------
-- Active users may read profiles (the planner and transaction views resolve
-- names from ids). Writes: own row, or an admin of that department. Account
-- creation and role changes go through /api/admin/users (service role).
alter table public.users enable row level security;

drop policy if exists users_select on public.users;
create policy users_select on public.users
    for select to authenticated using (public.is_active_user());

drop policy if exists users_update_self on public.users;
create policy users_update_self on public.users
    for update to authenticated
    using (auth.uid()::text = id)
    with check (auth.uid()::text = id);

drop policy if exists users_insert_self on public.users;
create policy users_insert_self on public.users
    for insert to authenticated
    with check (auth.uid()::text = id);

drop policy if exists users_admin_update on public.users;
create policy users_admin_update on public.users
    for update to authenticated
    using (public.is_active_admin_for_department(department_id))
    with check (public.is_active_admin_for_department(department_id));


-- ---- equipment --------------------------------------------------------------
-- Checkout and return legitimately mutate rows from the browser, so active
-- users get insert/update. Deletes are admin-only.
alter table public.equipment enable row level security;

drop policy if exists equipment_select on public.equipment;
create policy equipment_select on public.equipment
    for select to authenticated using (public.is_active_user());

drop policy if exists equipment_insert on public.equipment;
create policy equipment_insert on public.equipment
    for insert to authenticated with check (public.is_active_user());

drop policy if exists equipment_update on public.equipment;
create policy equipment_update on public.equipment
    for update to authenticated
    using (public.is_active_user()) with check (public.is_active_user());

drop policy if exists equipment_delete_admin on public.equipment;
create policy equipment_delete_admin on public.equipment
    for delete to authenticated using (public.is_active_admin_for_department(department_id));


-- ---- shoots -----------------------------------------------------------------
alter table public.shoots enable row level security;

drop policy if exists shoots_select on public.shoots;
create policy shoots_select on public.shoots
    for select to authenticated using (public.is_active_user());

drop policy if exists shoots_write_admin on public.shoots;
create policy shoots_write_admin on public.shoots
    for all to authenticated
    using (public.is_active_admin_for_department(department_id))
    with check (public.is_active_admin_for_department(department_id));


-- ---- transactions -----------------------------------------------------------
-- Crew create their own checkouts and close them on return.
alter table public.transactions enable row level security;

drop policy if exists transactions_select on public.transactions;
create policy transactions_select on public.transactions
    for select to authenticated using (public.is_active_user());

drop policy if exists transactions_insert on public.transactions;
create policy transactions_insert on public.transactions
    for insert to authenticated with check (public.is_active_user());

drop policy if exists transactions_update on public.transactions;
create policy transactions_update on public.transactions
    for update to authenticated
    using (public.is_active_user()) with check (public.is_active_user());

drop policy if exists transactions_delete_admin on public.transactions;
create policy transactions_delete_admin on public.transactions
    for delete to authenticated using (public.is_active_admin_for_department(department_id));


-- ---- assignments ------------------------------------------------------------
-- Read by any active user (crew see their own schedule); accept/decline is an
-- update by the assignee; admins manage everything.
alter table public.assignments enable row level security;

drop policy if exists assignments_select on public.assignments;
create policy assignments_select on public.assignments
    for select to authenticated using (public.is_active_user());

drop policy if exists assignments_update_self on public.assignments;
create policy assignments_update_self on public.assignments
    for update to authenticated
    using (auth.uid()::text = user_id) with check (auth.uid()::text = user_id);

drop policy if exists assignments_write_admin on public.assignments;
create policy assignments_write_admin on public.assignments
    for all to authenticated
    using (public.is_active_admin_for_department(department_id))
    with check (public.is_active_admin_for_department(department_id));


-- ---- planner_draft_assignments: admins only (unpublished data) --------------
alter table public.planner_draft_assignments enable row level security;

drop policy if exists planner_draft_assignments_admin_select on public.planner_draft_assignments;
drop policy if exists planner_draft_assignments_admin_insert on public.planner_draft_assignments;
drop policy if exists planner_draft_assignments_admin_update on public.planner_draft_assignments;
drop policy if exists planner_draft_assignments_admin_delete on public.planner_draft_assignments;

create policy planner_draft_assignments_admin_select on public.planner_draft_assignments
    for select to authenticated using (public.is_active_admin_for_department(department_id));
create policy planner_draft_assignments_admin_insert on public.planner_draft_assignments
    for insert to authenticated with check (public.is_active_admin_for_department(department_id));
create policy planner_draft_assignments_admin_update on public.planner_draft_assignments
    for update to authenticated
    using (public.is_active_admin_for_department(department_id))
    with check (public.is_active_admin_for_department(department_id));
create policy planner_draft_assignments_admin_delete on public.planner_draft_assignments
    for delete to authenticated using (public.is_active_admin_for_department(department_id));


-- ---- assignment_segments: admins only --------------------------------------
alter table public.assignment_segments enable row level security;

drop policy if exists assignment_segments_admin_select on public.assignment_segments;
drop policy if exists assignment_segments_admin_insert on public.assignment_segments;
drop policy if exists assignment_segments_admin_update on public.assignment_segments;
drop policy if exists assignment_segments_admin_delete on public.assignment_segments;

create policy assignment_segments_admin_select on public.assignment_segments
    for select to authenticated using (public.is_active_admin_for_department(department_id));
create policy assignment_segments_admin_insert on public.assignment_segments
    for insert to authenticated with check (public.is_active_admin_for_department(department_id));
create policy assignment_segments_admin_update on public.assignment_segments
    for update to authenticated
    using (public.is_active_admin_for_department(department_id))
    with check (public.is_active_admin_for_department(department_id));
create policy assignment_segments_admin_delete on public.assignment_segments
    for delete to authenticated using (public.is_active_admin_for_department(department_id));


-- ---- leaves -----------------------------------------------------------------
-- Own leave requests, plus everything in your department if you are an admin
-- or the designated leave approver.
alter table public.leaves enable row level security;

drop policy if exists leaves_select_scoped on public.leaves;
create policy leaves_select_scoped on public.leaves
    for select to authenticated
    using (
        auth.uid()::text = user_id
        or public.is_active_admin_for_department(department_id)
        or exists (
            select 1 from public.users u
            where u.id = auth.uid()::text
              and u.status = 'ACTIVE'
              and u.is_primary_leave_approver
              and u.department_id = public.leaves.department_id
        )
    );

drop policy if exists leaves_insert_self on public.leaves;
create policy leaves_insert_self on public.leaves
    for insert to authenticated with check (auth.uid()::text = user_id);

drop policy if exists leaves_update_approver on public.leaves;
create policy leaves_update_approver on public.leaves
    for update to authenticated
    using (
        auth.uid()::text = user_id
        or public.is_active_admin_for_department(department_id)
        or exists (
            select 1 from public.users u
            where u.id = auth.uid()::text
              and u.status = 'ACTIVE'
              and u.is_primary_leave_approver
              and u.department_id = public.leaves.department_id
        )
    )
    with check (true);

drop policy if exists leaves_delete_self on public.leaves;
create policy leaves_delete_self on public.leaves
    for delete to authenticated
    using (auth.uid()::text = user_id or public.is_active_admin_for_department(department_id));


-- ---- logs: append-only audit trail -----------------------------------------
alter table public.logs enable row level security;

drop policy if exists logs_select_scoped on public.logs;
create policy logs_select_scoped on public.logs
    for select using (
        auth.uid()::text = user_id
        or exists (
            select 1 from public.users u
            where u.id = auth.uid()::text
              and (
                  u.role in ('ADMIN', 'SUPER_ADMIN')
                  or (
                      u.department_id is not null
                      and public.logs.department_id is not null
                      and u.department_id = public.logs.department_id
                  )
              )
        )
    );

drop policy if exists logs_insert_self on public.logs;
create policy logs_insert_self on public.logs
    for insert with check (user_id is null or auth.uid()::text = user_id);

drop policy if exists logs_no_update on public.logs;
create policy logs_no_update on public.logs for update using (false);

drop policy if exists logs_no_delete on public.logs;
create policy logs_no_delete on public.logs for delete using (false);


-- ---- notifications: own feed only ------------------------------------------
alter table public.notifications enable row level security;

drop policy if exists notifications_select_own on public.notifications;
create policy notifications_select_own on public.notifications
    for select to authenticated using (auth.uid() = user_id);

drop policy if exists notifications_update_own on public.notifications;
create policy notifications_update_own on public.notifications
    for update to authenticated using (auth.uid() = user_id) with check (auth.uid() = user_id);

drop policy if exists notifications_delete_own on public.notifications;
create policy notifications_delete_own on public.notifications
    for delete to authenticated using (auth.uid() = user_id);

-- Insert has to be open to any active user, not just own-row: the app notifies
-- OTHER people from the browser (storage.addNotification, e.g. when publishing
-- crew assignments), so a `auth.uid() = user_id` check here would break it.
--
-- Consequence to be aware of: a signed-in user could hand-craft a notification
-- addressed to a colleague. Low impact — it writes a feed row, nothing more —
-- but if that matters to you, move addNotification() behind a service-role API
-- route under /api and drop this policy.
drop policy if exists notifications_insert_active on public.notifications;
create policy notifications_insert_active on public.notifications
    for insert to authenticated with check (public.is_active_user());


-- ---- user_sessions: own devices only ---------------------------------------
alter table public.user_sessions enable row level security;

drop policy if exists user_sessions_all_own on public.user_sessions;
create policy user_sessions_all_own on public.user_sessions
    for all to authenticated using (auth.uid() = user_id) with check (auth.uid() = user_id);


-- ---- push_tokens: own tokens only ------------------------------------------
alter table public.push_tokens enable row level security;

drop policy if exists push_tokens_select_own on public.push_tokens;
create policy push_tokens_select_own on public.push_tokens
    for select to authenticated using (auth.uid()::text = user_id);

drop policy if exists push_tokens_delete_own on public.push_tokens;
create policy push_tokens_delete_own on public.push_tokens
    for delete to authenticated using (auth.uid()::text = user_id);

-- Token registration goes through /api/notifications/register-token
-- (service role), so no insert policy for authenticated users.


-- Tell PostgREST to pick all of this up immediately.
notify pgrst, 'reload schema';
