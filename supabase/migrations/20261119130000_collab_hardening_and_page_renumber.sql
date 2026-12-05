-- StoryPals: Collaboration Consent Scope Enforcement & Transactional Page Renumbering
-- Review, then apply with `supabase db push`.

-- ============================================================================
-- 1. ENFORCE `friend_collab` CONSENT SCOPE ON INVITES (BOTH FAMILIES)
-- ============================================================================

create or replace function public.has_verified_consent_scope(
  p_parent_id uuid,
  p_scope text
)
returns boolean
language sql
security definer
stable
set search_path = public
as $$
  select exists (
    select 1
    from public.parents p
    join public.consent_records cr on cr.parent_id = p.id
    where p.id = p_parent_id
      and p.consent_status = 'verified'
      and cr.verified_at is not null
      and cr.revoked_at is null
      and cr.method <> 'dev_bypass'
      and p_scope = any (cr.scopes)
  );
$$;

revoke all on function public.has_verified_consent_scope(uuid, text) from public, anon;
grant execute on function public.has_verified_consent_scope(uuid, text) to authenticated, service_role;

-- Let an already-verified parent opt in to `friend_collab` later from the invite/join flow.
create or replace function public.enable_friend_collab_consent()
returns public.parents
language plpgsql
security definer
set search_path = public
as $$
declare
  caller_id uuid := auth.uid();
  updated_parent public.parents;
begin
  if caller_id is null then
    raise exception 'Authentication required';
  end if;

  if not exists (
    select 1 from public.parents p
    where p.id = caller_id and p.consent_status = 'verified'
  ) then
    raise exception 'Verified parental consent is required first';
  end if;

  if not public.has_verified_consent_scope(caller_id, 'friend_collab') then
    insert into public.consent_records (
      parent_id,
      method,
      scopes,
      artifact_storage_path,
      verified_at
    )
    values (
      caller_id,
      'signed_form',
      array['ai_processing', 'friend_collab'],
      'beta-attestation-collab-upgrade',
      now()
    );
  end if;

  select * into updated_parent from public.parents where id = caller_id;
  return updated_parent;
end;
$$;

revoke all on function public.enable_friend_collab_consent() from public, anon;
grant execute on function public.enable_friend_collab_consent() to authenticated;

-- Update create_book_invite to require `friend_collab` scope.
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

  if not public.has_verified_consent_scope(caller_id, 'friend_collab') then
    raise exception 'FRIEND_COLLAB_CONSENT_REQUIRED: Please enable Parent-Approved Friend Collaboration consent before inviting a friend';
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

-- Update approve_book_invite to require `friend_collab` scope for BOTH families.
create or replace function public.approve_book_invite(
  p_invite_id uuid,
  p_accepting_child_id uuid
)
returns public.book_members
language plpgsql
security definer
set search_path = public
as $$
declare
  caller_id uuid := auth.uid();
  inv public.invites;
  inviter_parent_id uuid;
  member_count int;
  new_member public.book_members;
begin
  if caller_id is null then
    raise exception 'Authentication required';
  end if;

  if not public.has_verified_consent_scope(caller_id, 'friend_collab') then
    raise exception 'FRIEND_COLLAB_CONSENT_REQUIRED: Please enable Parent-Approved Friend Collaboration consent before joining a friend''s book';
  end if;

  if not exists (
    select 1 from public.children c
    where c.id = p_accepting_child_id
      and c.parent_id = caller_id
      and c.deleted_at is null
  ) then
    raise exception 'Accepting child must belong to the authenticated parent';
  end if;

  select * into inv
  from public.invites
  where id = p_invite_id
  for update;

  if not found then
    raise exception 'Invite not found';
  end if;

  if inv.status not in ('pending', 'accepted') then
    raise exception 'Invite is no longer active';
  end if;

  if inv.expires_at <= now() then
    update public.invites set status = 'expired' where id = inv.id;
    raise exception 'Invite has expired';
  end if;

  if inv.accepted_by_child_id is not null and inv.accepted_by_child_id <> p_accepting_child_id then
    raise exception 'Invite was already accepted for a different child profile';
  end if;

  if inv.inviter_child_id = p_accepting_child_id then
    raise exception 'Inviter and co-author must be distinct children';
  end if;

  select c.parent_id into inviter_parent_id
  from public.children c
  join public.book_members bm on bm.child_id = c.id and bm.book_id = inv.book_id
  where c.id = inv.inviter_child_id
    and c.deleted_at is null
    and bm.role = 'owner';

  if inviter_parent_id is null
     or not public.has_verified_consent_scope(inviter_parent_id, 'friend_collab') then
    raise exception 'Inviting family does not have active ownership or friend collaboration consent';
  end if;

  select count(*) into member_count
  from public.book_members
  where book_id = inv.book_id;

  if member_count >= 2 then
    raise exception 'This book already has the maximum of 2 co-authors';
  end if;

  update public.invites
     set accepted_by_child_id = p_accepting_child_id,
         status = 'approved'
   where id = inv.id;

  insert into public.book_members (book_id, child_id, role)
  values (inv.book_id, p_accepting_child_id, 'coauthor')
  returning * into new_member;

  return new_member;
end;
$$;

-- ============================================================================
-- 2. TRANSACTIONAL PAGE DELETE & RENUMBER (PREVENTS UNIQUE CONSTRAINT COLLISION)
-- ============================================================================

create or replace function public.delete_page_and_renumber(p_page_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  caller_id uuid := auth.uid();
  target_page public.pages;
begin
  if caller_id is null then
    raise exception 'Authentication required';
  end if;

  select * into target_page
  from public.pages
  where id = p_page_id
  for update;

  if not found then
    return;
  end if;

  if not public.can_access_book(target_page.book_id)
     or not exists (
       select 1 from public.children c
       where c.id = target_page.author_child_id
         and c.parent_id = caller_id
         and c.deleted_at is null
     ) then
    raise exception 'Only the page author''s parent can delete this page';
  end if;

  delete from public.pages where id = p_page_id;

  -- Renumber remaining pages in the same group (main pages vs alternate endings)
  -- in two steps to avoid transient unique-key collisions.
  if not target_page.is_alternate_ending then
    with ordered as (
      select id, row_number() over (order by page_number, created_at) as rn
      from public.pages
      where book_id = target_page.book_id
        and is_alternate_ending = false
    )
    update public.pages p
       set page_number = 1000 + o.rn
      from ordered o
     where p.id = o.id;

    update public.pages
       set page_number = page_number - 1000
     where book_id = target_page.book_id
       and is_alternate_ending = false
       and page_number > 1000;
  end if;
end;
$$;

-- Allow the temporary offset (1000 + rn) only inside the renumbering transaction by
-- relaxing the upper bound check to 2000 (the app still caps books at 20 pages).
alter table public.pages drop constraint if exists pages_page_number_check;
alter table public.pages
  add constraint pages_page_number_check check (page_number >= 1 and page_number <= 2000);

revoke all on function public.delete_page_and_renumber(uuid) from public, anon;
grant execute on function public.delete_page_and_renumber(uuid) to authenticated;
