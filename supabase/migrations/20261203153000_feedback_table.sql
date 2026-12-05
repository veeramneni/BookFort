-- BookFort: parent feedback table with strict per-parent RLS.
-- Review carefully, then apply manually (e.g., via `supabase db push` or SQL Editor).

create table if not exists public.feedback (
  id uuid primary key default gen_random_uuid(),
  parent_id uuid not null default auth.uid() references public.parents(id) on delete cascade,
  category text not null default 'general'
    check (category in ('bug', 'idea', 'praise', 'question', 'general')),
  rating smallint check (rating is null or rating between 1 and 5),
  message text not null check (char_length(btrim(message)) between 3 and 2000),
  app_version text not null default '' check (char_length(app_version) <= 64),
  platform text not null default '' check (char_length(platform) <= 32),
  created_at timestamptz not null default now()
);

create index if not exists feedback_parent_id_created_at_idx
  on public.feedback (parent_id, created_at desc);

alter table public.feedback enable row level security;

revoke all on public.feedback from public, anon;
grant select, insert on public.feedback to authenticated;

drop policy if exists "feedback_insert_own" on public.feedback;
create policy "feedback_insert_own" on public.feedback
  for insert
  to authenticated
  with check (parent_id = auth.uid());

drop policy if exists "feedback_select_own" on public.feedback;
create policy "feedback_select_own" on public.feedback
  for select
  to authenticated
  using (parent_id = auth.uid());
