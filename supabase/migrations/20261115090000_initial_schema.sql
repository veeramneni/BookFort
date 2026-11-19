-- StoryPals initial schema & Row-Level Security (Phases 1-4)
-- Review carefully before applying manually (e.g., via `supabase db push` or SQL Editor).

-- Enable required extensions
create extension if not exists "pgcrypto";

-- ============================================================================
-- 1. ENUMS
-- ============================================================================
create type public.consent_status as enum ('pending', 'verified', 'revoked');
create type public.consent_method as enum ('signed_form', 'card_purchase', 'provider_kid', 'dev_bypass');
create type public.age_band as enum ('5-7', '8-10', '11-13');
create type public.book_status as enum ('draft', 'in_progress', 'awaiting_approval', 'published');
create type public.collab_mode as enum ('solo', 'async', 'realtime');
create type public.turn_mode as enum ('page', 'chapter', 'alternate_ending');
create type public.member_role as enum ('owner', 'coauthor');
create type public.moderation_status as enum ('pending', 'clean', 'flagged', 'hidden_by_parent');
create type public.job_status as enum ('queued', 'running', 'succeeded', 'failed');

-- ============================================================================
-- 2. TABLES
-- ============================================================================

-- Parents: 1-to-1 with Supabase auth.users
create table public.parents (
  id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null,
  consent_status public.consent_status not null default 'pending',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Verifiable Parental Consent records (COPPA)
create table public.consent_records (
  id uuid primary key default gen_random_uuid(),
  parent_id uuid not null references public.parents(id) on delete cascade,
  method public.consent_method not null,
  scopes text[] not null default array['ai_processing', 'friend_collab'],
  artifact_storage_path text, -- e.g. signed consent form scan in private bucket
  verified_at timestamptz,
  revoked_at timestamptz,
  created_at timestamptz not null default now()
);

-- Child profiles (no email, no auth.users row; PIN is convenience UI lock only)
create table public.children (
  id uuid primary key default gen_random_uuid(),
  parent_id uuid not null references public.parents(id) on delete cascade,
  nickname text not null check (char_length(nickname) between 1 and 24),
  avatar_key text not null default 'dragon',
  age_band public.age_band not null default '8-10',
  pin_hash text not null,
  deleted_at timestamptz,
  created_at timestamptz not null default now()
);

create index children_parent_id_idx on public.children(parent_id) where deleted_at is null;

-- Parent-approved friendships between two children
create table public.friendships (
  id uuid primary key default gen_random_uuid(),
  child_a uuid not null references public.children(id) on delete cascade,
  child_b uuid not null references public.children(id) on delete cascade,
  approved_by_parent_a boolean not null default false,
  approved_by_parent_b boolean not null default false,
  status text not null default 'pending' check (status in ('pending', 'active', 'ended')),
  created_at timestamptz not null default now(),
  constraint friendships_distinct_children check (child_a <> child_b)
);

-- Books (8x8 square format)
create table public.books (
  id uuid primary key default gen_random_uuid(),
  title text not null check (char_length(title) between 1 and 80),
  story_idea text,
  art_style text not null default 'watercolor',
  age_band public.age_band not null default '8-10',
  status public.book_status not null default 'draft',
  collab_mode public.collab_mode not null default 'solo',
  turn_mode public.turn_mode not null default 'page',
  current_turn_child_id uuid references public.children(id) on delete set null,
  cover_image_path text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Book members (max 2 co-authors in MVP)
create table public.book_members (
  book_id uuid not null references public.books(id) on delete cascade,
  child_id uuid not null references public.children(id) on delete cascade,
  role public.member_role not null default 'owner',
  joined_at timestamptz not null default now(),
  primary key (book_id, child_id)
);

create index book_members_child_id_idx on public.book_members(child_id);

-- Book-scoped expiring friend invites
create table public.invites (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  inviter_child_id uuid not null references public.children(id) on delete cascade,
  book_id uuid not null references public.books(id) on delete cascade,
  accepted_by_child_id uuid references public.children(id) on delete set null,
  status text not null default 'pending' check (status in ('pending', 'accepted', 'approved', 'expired', 'revoked')),
  expires_at timestamptz not null,
  created_at timestamptz not null default now()
);

-- Characters with locked visual specs and reference sheets
create table public.characters (
  id uuid primary key default gen_random_uuid(),
  book_id uuid not null references public.books(id) on delete cascade,
  created_by_child_id uuid not null references public.children(id) on delete restrict,
  coauthor_detail text, -- optional "add one detail" from friend
  name text not null check (char_length(name) between 1 and 40),
  species text not null default '',
  kid_description text not null,
  locked_description jsonb, -- written by Edge Function only
  reference_image_path text, -- written by Edge Function only
  status public.job_status not null default 'queued',
  created_at timestamptz not null default now()
);

-- Story pages (kids remain the authors: AI never writes `text`)
create table public.pages (
  id uuid primary key default gen_random_uuid(),
  book_id uuid not null references public.books(id) on delete cascade,
  page_number int not null check (page_number >= 1 and page_number <= 30),
  is_alternate_ending boolean not null default false,
  author_child_id uuid not null references public.children(id) on delete restrict,
  text text not null default '' check (char_length(text) <= 2000),
  scene_prompt jsonb, -- service_role only
  image_path text, -- service_role only
  image_status public.job_status not null default 'queued',
  moderation_status public.moderation_status not null default 'pending',
  version int not null default 1,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (book_id, page_number, author_child_id, is_alternate_ending)
);

-- Characters appearing on a page
create table public.page_characters (
  page_id uuid not null references public.pages(id) on delete cascade,
  character_id uuid not null references public.characters(id) on delete cascade,
  primary key (page_id, character_id)
);

-- Async turn history
create table public.turns (
  id uuid primary key default gen_random_uuid(),
  book_id uuid not null references public.books(id) on delete cascade,
  child_id uuid not null references public.children(id) on delete cascade,
  page_from int not null,
  page_to int not null,
  status text not null default 'open' check (status in ('open', 'submitted')),
  submitted_at timestamptz,
  created_at timestamptz not null default now()
);

-- AI image generation job queue (service_role managed, Realtime readable)
create table public.generation_jobs (
  id uuid primary key default gen_random_uuid(),
  book_id uuid not null references public.books(id) on delete cascade,
  job_type text not null check (job_type in ('character', 'page', 'cover')),
  target_id uuid not null,
  status public.job_status not null default 'queued',
  attempts int not null default 0,
  cost_units int not null default 1,
  error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Moderation audit log (service_role only)
create table public.moderation_events (
  id uuid primary key default gen_random_uuid(),
  subject_type text not null check (subject_type in ('page', 'character', 'helper')),
  subject_id uuid not null,
  verdict text not null check (verdict in ('allow', 'block')),
  categories text[] not null default '{}',
  created_at timestamptz not null default now()
);

-- Dual-parent share approvals before a collaborative book can be shared
create table public.share_approvals (
  book_id uuid not null references public.books(id) on delete cascade,
  parent_id uuid not null references public.parents(id) on delete cascade,
  approved_at timestamptz not null default now(),
  primary key (book_id, parent_id)
);

-- Per-parent monthly AI generation quotas
create table public.usage_quotas (
  parent_id uuid not null references public.parents(id) on delete cascade,
  period text not null, -- e.g. '2026-11'
  images_used int not null default 0,
  images_limit int not null default 60,
  primary key (parent_id, period)
);

-- ============================================================================
-- 3. RLS HELPER FUNCTIONS
-- ============================================================================

create or replace function public.my_child_ids()
returns setof uuid
language sql
security definer
stable
set search_path = public
as $$
  select id from public.children
  where parent_id = auth.uid() and deleted_at is null;
$$;

create or replace function public.can_access_book(target_book_id uuid)
returns boolean
language sql
security definer
stable
set search_path = public
as $$
  select exists (
    select 1
    from public.book_members bm
    where bm.book_id = target_book_id
      and bm.child_id in (select public.my_child_ids())
  );
$$;

-- ============================================================================
-- 4. ROW-LEVEL SECURITY POLICIES
-- ============================================================================

alter table public.parents enable row level security;
alter table public.consent_records enable row level security;
alter table public.children enable row level security;
alter table public.friendships enable row level security;
alter table public.books enable row level security;
alter table public.book_members enable row level security;
alter table public.invites enable row level security;
alter table public.characters enable row level security;
alter table public.pages enable row level security;
alter table public.page_characters enable row level security;
alter table public.turns enable row level security;
alter table public.generation_jobs enable row level security;
alter table public.moderation_events enable row level security;
alter table public.share_approvals enable row level security;
alter table public.usage_quotas enable row level security;

-- Parents
create policy "parents_select_own" on public.parents
  for select using (id = auth.uid());
create policy "parents_insert_own" on public.parents
  for insert with check (id = auth.uid());
create policy "parents_update_own" on public.parents
  for update using (id = auth.uid()) with check (id = auth.uid());

-- Consent records
create policy "consent_select_own" on public.consent_records
  for select using (parent_id = auth.uid());

-- Children (parent must have verified consent to insert via Edge Function or policy)
create policy "children_select_own_or_coauthor" on public.children
  for select using (
    parent_id = auth.uid()
    or id in (
      select bm.child_id from public.book_members bm
      where public.can_access_book(bm.book_id)
    )
  );
create policy "children_insert_own_verified" on public.children
  for insert with check (
    parent_id = auth.uid()
    and exists (
      select 1 from public.parents p
      where p.id = auth.uid() and p.consent_status = 'verified'
    )
  );
create policy "children_update_own" on public.children
  for update using (parent_id = auth.uid()) with check (parent_id = auth.uid());

-- Friendships
create policy "friendships_select_involved" on public.friendships
  for select using (
    child_a in (select public.my_child_ids())
    or child_b in (select public.my_child_ids())
  );

-- Books & book_members
create policy "books_select_member" on public.books
  for select using (public.can_access_book(id));
create policy "books_insert_authenticated" on public.books
  for insert with check (auth.uid() is not null);
create policy "books_update_member" on public.books
  for update using (public.can_access_book(id));

create policy "book_members_select_member" on public.book_members
  for select using (public.can_access_book(book_id));
create policy "book_members_insert_own_child" on public.book_members
  for insert with check (
    child_id in (select public.my_child_ids())
    and role = 'owner'
  );

-- Invites
create policy "invites_select_member" on public.invites
  for select using (public.can_access_book(book_id));

-- Characters
create policy "characters_select_member" on public.characters
  for select using (public.can_access_book(book_id));
create policy "characters_insert_member" on public.characters
  for insert with check (
    public.can_access_book(book_id)
    and created_by_child_id in (select public.my_child_ids())
  );

-- Pages: co-authors only see clean pages from their friend (parents of author see all)
create policy "pages_select_member" on public.pages
  for select using (
    public.can_access_book(book_id)
    and (
      author_child_id in (select public.my_child_ids())
      or moderation_status = 'clean'
    )
  );
create policy "pages_insert_turn_author" on public.pages
  for insert with check (
    public.can_access_book(book_id)
    and author_child_id in (select public.my_child_ids())
    and exists (
      select 1 from public.books b
      where b.id = book_id
        and (b.collab_mode = 'solo' or b.current_turn_child_id = author_child_id)
    )
  );
create policy "pages_update_turn_author" on public.pages
  for update using (
    public.can_access_book(book_id)
    and author_child_id in (select public.my_child_ids())
  );

-- Page characters, turns, generation_jobs, share_approvals, usage_quotas
create policy "page_characters_select_member" on public.page_characters
  for select using (
    exists (
      select 1 from public.pages pg
      where pg.id = page_id and public.can_access_book(pg.book_id)
    )
  );

create policy "turns_select_member" on public.turns
  for select using (public.can_access_book(book_id));

create policy "generation_jobs_select_member" on public.generation_jobs
  for select using (public.can_access_book(book_id));

create policy "share_approvals_select_member" on public.share_approvals
  for select using (public.can_access_book(book_id));
create policy "share_approvals_insert_own" on public.share_approvals
  for insert with check (
    parent_id = auth.uid() and public.can_access_book(book_id)
  );

create policy "usage_quotas_select_own" on public.usage_quotas
  for select using (parent_id = auth.uid());
