-- BookFort: Restrict public.children SELECT to owning parent only
-- Prevents co-authoring families from reading another family's children.pin_hash,
-- parent_id, or age_band via PostgREST, while exposing a minimal RPC for
-- co-author display metadata (child_id, nickname, avatar_key) on shared books.
--
-- Review, then apply manually (e.g. `supabase db push` or Supabase SQL Editor).

-- ============================================================================
-- 1. TIGHTEN `public.children` SELECT RLS TO OWNING PARENT ONLY
-- ============================================================================

drop policy if exists "children_select_own_or_coauthor" on public.children;
drop policy if exists "children_select_own" on public.children;

create policy "children_select_own" on public.children
  for select using (parent_id = auth.uid());

-- ============================================================================
-- 2. MINIMAL CO-AUTHOR PROFILE RPC (child_id, nickname, avatar_key ONLY)
-- ============================================================================
-- Used by BookRepository.fetchBooks() when a shared book includes a co-author
-- from another family whose `children` join is hidden by RLS.

create or replace function public.list_book_coauthor_profiles(
  p_book_ids uuid[]
)
returns table (
  child_id uuid,
  nickname text,
  avatar_key text
)
language sql
security definer
stable
set search_path = public
as $$
  select distinct
    c.id as child_id,
    c.nickname,
    c.avatar_key
  from public.book_members bm
  join public.children c on c.id = bm.child_id
  where bm.book_id = any (coalesce(p_book_ids, '{}'::uuid[]))
    and public.can_access_book(bm.book_id);
$$;

revoke all on function public.list_book_coauthor_profiles(uuid[]) from public, anon;
grant execute on function public.list_book_coauthor_profiles(uuid[]) to authenticated;
