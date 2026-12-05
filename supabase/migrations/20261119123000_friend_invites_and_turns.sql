-- StoryPals: Two-Device Friend Collaboration (Parent-Approved Book Invites & Async Turns)
-- Review, then apply with `supabase db push`.

-- 1. Allow 'coauthor_joined' in book_activity event_type check constraint.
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
      'coauthor_joined'
    )
  );

-- 2. Create a short, expiring (72h), book-scoped invite code for a parent's own book.
create or replace function public.create_book_invite(
  p_book_id uuid,
  p_inviter_child_id uuid
)
returns public.invites
language plpgsql
security definer
set search_path = public
as $$
declare
  caller_id uuid := auth.uid();
  member_count int;
  words text[] := array[
    'DRAGON', 'STAR', 'OWL', 'MOON', 'CLOUD', 'COMET',
    'FOX', 'CORGI', 'CASTLE', 'FOREST', 'SPARK', 'ROCKET'
  ];
  candidate text;
  attempt int := 0;
  created_invite public.invites;
begin
  if caller_id is null then
    raise exception 'Authentication required';
  end if;

  if not exists (
    select 1 from public.parents p
    where p.id = caller_id and p.consent_status = 'verified'
  ) then
    raise exception 'Verified parental consent is required to invite a friend';
  end if;

  if not exists (
    select 1
    from public.children c
    join public.book_members bm on bm.child_id = c.id and bm.book_id = p_book_id
    where c.id = p_inviter_child_id
      and c.parent_id = caller_id
      and c.deleted_at is null
      and bm.role = 'owner'
  ) then
    raise exception 'Only the book owner''s parent can create an invite';
  end if;

  select count(*) into member_count
  from public.book_members
  where book_id = p_book_id;

  if member_count >= 2 then
    raise exception 'This book already has 2 co-authors';
  end if;

  -- Reuse an existing unexpired pending invite for this book if one exists.
  select * into created_invite
  from public.invites
  where book_id = p_book_id
    and status = 'pending'
    and expires_at > now()
  order by created_at desc
  limit 1;

  if found then
    return created_invite;
  end if;

  loop
    attempt := attempt + 1;
    candidate := words[1 + floor(random() * array_length(words, 1))::int]
      || '-' || lpad(floor(random() * 900 + 100)::int::text, 3, '0');
    begin
      insert into public.invites (code, inviter_child_id, book_id, status, expires_at)
      values (candidate, p_inviter_child_id, p_book_id, 'pending', now() + interval '72 hours')
      returning * into created_invite;
      return created_invite;
    exception when unique_violation then
      if attempt >= 10 then
        raise exception 'Could not generate a unique invite code; please try again';
      end if;
    end;
  end loop;
end;
$$;

revoke all on function public.create_book_invite(uuid, uuid) from public, anon;
grant execute on function public.create_book_invite(uuid, uuid) to authenticated;

-- 3. Safe preview of an invite code so Parent B sees the book title & inviter before approving.
create or replace function public.lookup_book_invite(p_code text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  caller_id uuid := auth.uid();
  clean_code text := upper(trim(coalesce(p_code, '')));
  inv public.invites;
  bk public.books;
  ch public.children;
begin
  if caller_id is null then
    raise exception 'Authentication required';
  end if;

  select * into inv
  from public.invites
  where upper(code) = clean_code;

  if not found then
    raise exception 'Invite code not found. Double-check the spelling!';
  end if;

  if inv.status not in ('pending', 'accepted') then
    raise exception 'This invite code has already been used or revoked';
  end if;

  if inv.expires_at <= now() then
    update public.invites set status = 'expired' where id = inv.id;
    raise exception 'This invite code has expired. Ask the other parent for a new one';
  end if;

  select * into bk from public.books where id = inv.book_id;
  select * into ch from public.children where id = inv.inviter_child_id;

  return jsonb_build_object(
    'invite_id', inv.id,
    'code', inv.code,
    'book_id', bk.id,
    'book_title', bk.title,
    'art_style', bk.art_style,
    'inviter_nickname', ch.nickname,
    'inviter_avatar_key', ch.avatar_key,
    'expires_at', inv.expires_at
  );
end;
$$;

revoke all on function public.lookup_book_invite(text) from public, anon;
grant execute on function public.lookup_book_invite(text) to authenticated;

-- 4. Parent B accepts & approves a book invite by code, attaching their child as co-author.
create or replace function public.accept_book_invite_by_code(
  p_code text,
  p_accepting_child_id uuid
)
returns public.books
language plpgsql
security definer
set search_path = public
as $$
declare
  caller_id uuid := auth.uid();
  clean_code text := upper(trim(coalesce(p_code, '')));
  inv public.invites;
  accepting_child public.children;
  updated_book public.books;
begin
  if caller_id is null then
    raise exception 'Authentication required';
  end if;

  select * into inv
  from public.invites
  where upper(code) = clean_code;

  if not found then
    raise exception 'Invite code not found';
  end if;

  -- Delegate membership & consent validation to the hardened approve_book_invite RPC.
  perform public.approve_book_invite(inv.id, p_accepting_child_id);

  -- Upgrade the book to async collaborative mode so both families can take turns.
  update public.books
     set collab_mode = 'async',
         updated_at = now()
   where id = inv.book_id
  returning * into updated_book;

  select * into accepting_child
  from public.children
  where id = p_accepting_child_id;

  insert into public.book_activity (book_id, actor_child_id, event_type, summary)
  values (
    inv.book_id,
    p_accepting_child_id,
    'coauthor_joined',
    coalesce(accepting_child.nickname, 'A friend') || ' joined as co-author!'
  );

  return updated_book;
end;
$$;

revoke all on function public.accept_book_invite_by_code(text, uuid) from public, anon;
grant execute on function public.accept_book_invite_by_code(text, uuid) to authenticated;

-- 5. Atomically pass the active turn to the co-author on a collaborative book.
create or replace function public.pass_book_turn(
  p_book_id uuid,
  p_from_child_id uuid
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  caller_id uuid := auth.uid();
  next_child_id uuid;
  from_name text;
  to_name text;
begin
  if caller_id is null then
    raise exception 'Authentication required';
  end if;

  if not exists (
    select 1 from public.children c
    where c.id = p_from_child_id
      and c.parent_id = caller_id
      and c.deleted_at is null
  ) then
    raise exception 'You can only pass a turn from your own child profile';
  end if;

  if not public.can_access_book(p_book_id) then
    raise exception 'You do not have access to this book';
  end if;

  select bm.child_id into next_child_id
  from public.book_members bm
  where bm.book_id = p_book_id
    and bm.child_id <> p_from_child_id
  limit 1;

  if next_child_id is null then
    raise exception 'Invite a co-author before passing turns';
  end if;

  update public.books
     set current_turn_child_id = next_child_id,
         updated_at = now()
   where id = p_book_id;

  select nickname into from_name from public.children where id = p_from_child_id;
  select nickname into to_name from public.children where id = next_child_id;

  insert into public.book_activity (book_id, actor_child_id, event_type, summary)
  values (
    p_book_id,
    p_from_child_id,
    'turn_passed',
    coalesce(from_name, 'Author') || ' passed the turn to ' || coalesce(to_name, 'Friend')
  );

  return next_child_id;
end;
$$;

revoke all on function public.pass_book_turn(uuid, uuid) from public, anon;
grant execute on function public.pass_book_turn(uuid, uuid) to authenticated;
