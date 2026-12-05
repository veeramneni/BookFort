-- BookFort: Revoke Co-Author Access & Cancel Pending Book Invites
-- Allows:
-- 1. The book owner's parent to remove a co-author (immediately revoking all
--    RLS access to the book, pages, characters, activity, and storage images,
--    returning the book to solo mode, revoking open invites, and transferring
--    ownership of any pages/characters created by the removed co-author to
--    the book owner so the owner retains full edit/delete control).
-- 2. A co-author's parent to leave a shared book themselves.
-- 3. The book owner's parent to cancel/revoke any pending invite codes before
--    they are redeemed.
--
-- Review, then apply manually (e.g. `supabase db push` or Supabase SQL Editor).

-- ============================================================================
-- 1. ALLOW `coauthor_removed` IN `book_activity` EVENT TYPE CHECK CONSTRAINT
-- ============================================================================

alter table public.book_activity
  drop constraint if exists book_activity_event_type_check;

alter table public.book_activity
  add constraint book_activity_event_type_check check (
    event_type in (
      'book_created',
      'book_updated',
      'character_added',
      'character_updated',
      'page_added',
      'page_painted',
      'page_restored',
      'turn_passed',
      'book_published',
      'coauthor_joined',
      'coauthor_removed'
    )
  );

-- ============================================================================
-- 2. REMOVE CO-AUTHOR / LEAVE SHARED BOOK RPC
-- ============================================================================

create or replace function public.remove_book_coauthor(
  p_book_id uuid,
  p_coauthor_child_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  caller_id uuid := auth.uid();
  owner_child_id uuid;
  owner_parent_id uuid;
  coauthor_parent_id uuid;
  coauthor_name text;
  caller_is_owner boolean;
  caller_is_coauthor boolean;
  remaining_members int;
begin
  if caller_id is null then
    raise exception 'Authentication required';
  end if;

  -- Lock the book row to serialize concurrent membership/turn mutations.
  perform 1 from public.books where id = p_book_id for update;
  if not found then
    raise exception 'Book not found';
  end if;

  -- Identify the book owner and their parent.
  select bm.child_id, c.parent_id
    into owner_child_id, owner_parent_id
  from public.book_members bm
  join public.children c on c.id = bm.child_id
  where bm.book_id = p_book_id
    and bm.role = 'owner'
  limit 1;

  if owner_child_id is null then
    raise exception 'Book owner not found';
  end if;

  -- Verify target child is actually a co-author (owners cannot be removed).
  select c.parent_id, c.nickname
    into coauthor_parent_id, coauthor_name
  from public.book_members bm
  join public.children c on c.id = bm.child_id
  where bm.book_id = p_book_id
    and bm.child_id = p_coauthor_child_id
    and bm.role = 'coauthor'
  limit 1;

  if coauthor_parent_id is null then
    raise exception 'That child is not a co-author on this book';
  end if;

  caller_is_owner := (owner_parent_id = caller_id);
  caller_is_coauthor := (coauthor_parent_id = caller_id);

  if not caller_is_owner and not caller_is_coauthor then
    raise exception 'Only the book owner''s parent or the co-author''s parent can revoke access';
  end if;

  -- Bypass client-role column locks safely inside this trusted RPC so we can
  -- transfer ownership of pages/characters written by the departing co-author
  -- back to the book owner (preserving moderation status & artwork while
  -- giving the owner full edit/delete control and avoiding FK deadlocks).
  perform set_config('request.jwt.claim.role', 'service_role', true);

  update public.pages
     set author_child_id = owner_child_id
   where book_id = p_book_id
     and author_child_id = p_coauthor_child_id;

  update public.characters
     set created_by_child_id = owner_child_id
   where book_id = p_book_id
     and created_by_child_id = p_coauthor_child_id;

  -- Remove co-author membership: immediately revokes all RLS access to the
  -- book, pages, characters, activity, and private storage images.
  delete from public.book_members
   where book_id = p_book_id
     and child_id = p_coauthor_child_id
     and role = 'coauthor';

  -- Revoke any open invites for this book so old codes cannot be reused.
  update public.invites
     set status = 'revoked'
   where book_id = p_book_id
     and status in ('pending', 'accepted');

  -- Clear any prior share approval from the departing family.
  if coauthor_parent_id <> owner_parent_id then
    delete from public.share_approvals
     where book_id = p_book_id
       and parent_id = coauthor_parent_id;
  end if;

  -- Return book to solo mode (or reset turn to owner if still multi-member).
  select count(*) into remaining_members
  from public.book_members
  where book_id = p_book_id;

  if remaining_members <= 1 then
    update public.books
       set collab_mode = 'solo',
           current_turn_child_id = owner_child_id,
           updated_at = now()
     where id = p_book_id;
  else
    update public.books
       set current_turn_child_id = case
             when current_turn_child_id = p_coauthor_child_id then owner_child_id
             else current_turn_child_id
           end,
           updated_at = now()
     where id = p_book_id;
  end if;

  -- Record the change in the book's Story Log.
  insert into public.book_activity (
    book_id,
    actor_child_id,
    event_type,
    summary
  )
  values (
    p_book_id,
    case when caller_is_owner then owner_child_id else null end,
    'coauthor_removed',
    case
      when caller_is_owner then coalesce(coauthor_name, 'Co-author') || ' was removed as co-author'
      else coalesce(coauthor_name, 'Co-author') || ' left the shared book'
    end
  );

  return jsonb_build_object(
    'removed', true,
    'left_book', (caller_is_coauthor and not caller_is_owner),
    'owner_child_id', owner_child_id
  );
end;
$$;

revoke all on function public.remove_book_coauthor(uuid, uuid) from public, anon;
grant execute on function public.remove_book_coauthor(uuid, uuid) to authenticated;

-- ============================================================================
-- 3. REVOKE PENDING INVITE CODES RPC
-- ============================================================================

create or replace function public.revoke_book_invites(
  p_book_id uuid
)
returns int
language plpgsql
security definer
set search_path = public
as $$
declare
  caller_id uuid := auth.uid();
  revoked_count int;
begin
  if caller_id is null then
    raise exception 'Authentication required';
  end if;

  if not exists (
    select 1
    from public.book_members bm
    join public.children c on c.id = bm.child_id
    where bm.book_id = p_book_id
      and bm.role = 'owner'
      and c.parent_id = caller_id
  ) then
    raise exception 'Only the book owner''s parent can revoke invite codes';
  end if;

  update public.invites
     set status = 'revoked'
   where book_id = p_book_id
     and status in ('pending', 'accepted');

  get diagnostics revoked_count = row_count;
  return revoked_count;
end;
$$;

revoke all on function public.revoke_book_invites(uuid) from public, anon;
grant execute on function public.revoke_book_invites(uuid) to authenticated;
