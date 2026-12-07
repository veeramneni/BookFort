-- BookFort: in-app AI content reporting table with strict per-parent RLS
-- (satisfies Google Play's AI-generated content reporting requirement).
-- Review carefully, then apply manually (e.g., via `supabase db push` or SQL Editor).

create table if not exists public.content_reports (
  id uuid primary key default gen_random_uuid(),
  parent_id uuid not null default auth.uid() references public.parents(id) on delete cascade,
  content_type text not null
    check (
      content_type in (
        'page_illustration',
        'character_portrait',
        'book_cover',
        'hoot_response',
        'hoot_polish'
      )
    ),
  reason text not null
    check (
      reason in (
        'inappropriate',
        'scary',
        'hate_or_harassment',
        'wrong_or_broken',
        'other'
      )
    ),
  book_id uuid references public.books(id) on delete set null,
  target_id text not null default '' check (char_length(target_id) <= 128),
  output_excerpt text not null default '' check (char_length(output_excerpt) <= 1000),
  details text not null default '' check (char_length(details) <= 2000),
  app_version text not null default '' check (char_length(app_version) <= 64),
  platform text not null default '' check (char_length(platform) <= 32),
  created_at timestamptz not null default now()
);

create index if not exists content_reports_parent_id_created_at_idx
  on public.content_reports (parent_id, created_at desc);

create index if not exists content_reports_created_at_idx
  on public.content_reports (created_at desc);

alter table public.content_reports enable row level security;

revoke all on public.content_reports from public, anon;
grant select, insert on public.content_reports to authenticated;

drop policy if exists "content_reports_insert_own" on public.content_reports;
create policy "content_reports_insert_own" on public.content_reports
  for insert
  to authenticated
  with check (parent_id = auth.uid());

drop policy if exists "content_reports_select_own" on public.content_reports;
create policy "content_reports_select_own" on public.content_reports
  for select
  to authenticated
  using (parent_id = auth.uid());
