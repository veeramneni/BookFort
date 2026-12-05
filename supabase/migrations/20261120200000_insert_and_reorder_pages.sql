-- StoryPals: Transactional Page Insertion & Page Reordering
-- Review, then apply with `supabase db push`.

-- ============================================================================
-- 1. INSERT A NEW MAIN PAGE AT ANY POSITION (1..N+1)
-- ============================================================================

create or replace function public.insert_page_at(
  p_book_id uuid,
  p_page_id uuid,
  p_author_child_id uuid,
  p_position int
)
returns int
language plpgsql
security definer
set search_path = public
as $$
declare
  caller_id uuid := auth.uid();
  book_row public.books;
  main_count int;
  target_pos int;
begin
  if caller_id is null then
    raise exception 'Authentication required';
  end if;

  if not public.can_access_book(p_book_id) then
    raise exception 'Access denied for this book';
  end if;

  select * into book_row
  from public.books
  where id = p_book_id
  for update;

  if not found then
    raise exception 'Book not found';
  end if;

  if book_row.status <> 'draft' then
    raise exception 'Reopen the book before adding pages';
  end if;

  if not exists (
    select 1
    from public.children c
    join public.book_members bm on bm.child_id = c.id and bm.book_id = p_book_id
    where c.id = p_author_child_id
      and c.parent_id = caller_id
      and c.deleted_at is null
  ) then
    raise exception 'Author must be a child profile in your family who belongs to this book';
  end if;

  if book_row.collab_mode <> 'solo'
     and book_row.turn_mode = 'page'
     and book_row.current_turn_child_id is not null
     and book_row.current_turn_child_id <> p_author_child_id then
    raise exception 'It is currently another author''s turn';
  end if;

  -- Lock all main pages for this book to serialize page numbering changes.
  perform id
  from public.pages
  where book_id = p_book_id
    and is_alternate_ending = false
  for update;

  select count(*) into main_count
  from public.pages
  where book_id = p_book_id
    and is_alternate_ending = false;

  if main_count >= 20 then
    raise exception 'Maximum page limit reached for this book';
  end if;

  target_pos := greatest(1, least(coalesce(p_position, main_count + 1), main_count + 1));

  -- Normalize existing main pages and open a gap at target_pos in two steps
  -- to avoid transient unique-key collisions on (book_id, page_number).
  with ordered as (
    select id, row_number() over (order by page_number, created_at) as rn
    from public.pages
    where book_id = p_book_id
      and is_alternate_ending = false
  )
  update public.pages p
     set page_number = 1000 + case when o.rn >= target_pos then o.rn + 1 else o.rn end
    from ordered o
   where p.id = o.id;

  update public.pages
     set page_number = page_number - 1000
   where book_id = p_book_id
     and is_alternate_ending = false
     and page_number > 1000;

  insert into public.pages (
    id,
    book_id,
    author_child_id,
    page_number,
    text,
    is_alternate_ending,
    moderation_status
  )
  values (
    p_page_id,
    p_book_id,
    p_author_child_id,
    target_pos,
    '',
    false,
    'pending'
  );

  update public.books
     set updated_at = now()
   where id = p_book_id;

  return target_pos;
end;
$$;

revoke all on function public.insert_page_at(uuid, uuid, uuid, int) from public, anon;
grant execute on function public.insert_page_at(uuid, uuid, uuid, int) to authenticated;

-- ============================================================================
-- 2. REORDER MAIN PAGES ATOMICALLY BY EXACT PERMUTATION OF PAGE IDS
-- ============================================================================

create or replace function public.reorder_book_pages(
  p_book_id uuid,
  p_page_ids uuid[]
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  caller_id uuid := auth.uid();
  book_row public.books;
  expected_count int;
  supplied_count int;
  distinct_count int;
  matched_count int;
begin
  if caller_id is null then
    raise exception 'Authentication required';
  end if;

  if not public.can_access_book(p_book_id) then
    raise exception 'Access denied for this book';
  end if;

  select * into book_row
  from public.books
  where id = p_book_id
  for update;

  if not found then
    raise exception 'Book not found';
  end if;

  if book_row.status <> 'draft' then
    raise exception 'Reopen the book before rearranging pages';
  end if;

  if not exists (
    select 1
    from public.children c
    join public.book_members bm on bm.child_id = c.id and bm.book_id = p_book_id
    where c.parent_id = caller_id
      and c.deleted_at is null
  ) then
    raise exception 'Only a family member on this book can rearrange pages';
  end if;

  if book_row.collab_mode <> 'solo'
     and book_row.turn_mode = 'page'
     and book_row.current_turn_child_id is not null
     and not exists (
       select 1
       from public.children c
       where c.id = book_row.current_turn_child_id
         and c.parent_id = caller_id
         and c.deleted_at is null
     ) then
    raise exception 'Wait for your turn before rearranging pages';
  end if;

  supplied_count := coalesce(array_length(p_page_ids, 1), 0);
  if supplied_count = 0 then
    raise exception 'Page order cannot be empty';
  end if;

  -- Lock all main pages for this book before verifying the permutation.
  perform id
  from public.pages
  where book_id = p_book_id
    and is_alternate_ending = false
  for update;

  select count(*) into expected_count
  from public.pages
  where book_id = p_book_id
    and is_alternate_ending = false;

  select count(distinct id) into distinct_count
  from unnest(p_page_ids) as t(id);

  select count(*) into matched_count
  from public.pages p
  where p.book_id = p_book_id
    and p.is_alternate_ending = false
    and p.id = any (p_page_ids);

  if supplied_count <> expected_count
     or distinct_count <> expected_count
     or matched_count <> expected_count then
    raise exception 'Page order must include every main page in this book exactly once';
  end if;

  -- Two-step renumber avoids transient unique-key collisions on (book_id, page_number).
  update public.pages p
     set page_number = 1000 + t.ord::int
    from unnest(p_page_ids) with ordinality as t(id, ord)
   where p.id = t.id
     and p.book_id = p_book_id
     and p.is_alternate_ending = false;

  update public.pages
     set page_number = page_number - 1000
   where book_id = p_book_id
     and is_alternate_ending = false
     and page_number > 1000;

  update public.books
     set updated_at = now()
   where id = p_book_id;
end;
$$;

revoke all on function public.reorder_book_pages(uuid, uuid[]) from public, anon;
grant execute on function public.reorder_book_pages(uuid, uuid[]) to authenticated;
