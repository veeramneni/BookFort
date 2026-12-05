-- StoryPals: Story Activity Timeline & Page Snapshots
-- Review, then apply with `supabase db push`.
--
-- Powers:
-- 1. Kid-friendly "Story Log" inside each book (who wrote/painted what & when,
--    plus 1-tap restore for previous page text/illustration snapshots).
-- 2. Parent Studio "Recent Activity" feed across all of the family's books.

create table if not exists public.book_activity (
  id uuid primary key default gen_random_uuid(),
  book_id uuid not null references public.books(id) on delete cascade,
  actor_child_id uuid references public.children(id) on delete set null,
  event_type text not null check (
    event_type in (
      'book_created',
      'book_updated',
      'character_added',
      'character_updated',
      'page_added',
      'page_painted',
      'page_restored',
      'turn_passed',
      'book_published'
    )
  ),
  summary text not null check (char_length(summary) between 1 and 240),
  snapshot jsonb,
  created_at timestamptz not null default now()
);

create index if not exists book_activity_book_created_idx
  on public.book_activity(book_id, created_at desc);

create index if not exists book_activity_created_idx
  on public.book_activity(created_at desc);

alter table public.book_activity enable row level security;

drop policy if exists "book_activity_select_member" on public.book_activity;
create policy "book_activity_select_member" on public.book_activity
  for select
  using (public.can_access_book(book_id));

drop policy if exists "book_activity_insert_member" on public.book_activity;
create policy "book_activity_insert_member" on public.book_activity
  for insert
  with check (
    public.can_access_book(book_id)
    and (
      actor_child_id is null
      or actor_child_id in (select public.my_child_ids())
    )
  );

grant select, insert on public.book_activity to authenticated;
grant all on public.book_activity to service_role;
