-- StoryPals Security, Consent & Membership Hardening Migration
-- Review carefully before applying manually (e.g., via `supabase db push` or SQL Editor).

-- ============================================================================
-- 1. SERVER-OWNED PARENTAL CONSENT (COPPA)
-- ============================================================================

-- Replace permissive parent policies so clients cannot self-verify consent_status.
drop policy if exists "parents_insert_own" on public.parents;
create policy "parents_insert_own" on public.parents
  for insert with check (
    id = auth.uid()
    and consent_status = 'pending'
  );

drop policy if exists "parents_update_own" on public.parents;
create policy "parents_update_own" on public.parents
  for update
  using (id = auth.uid())
  with check (
    id = auth.uid()
    and consent_status = (
      select p.consent_status from public.parents p where p.id = auth.uid()
    )
  );

-- Block any direct client mutation of `parents.consent_status`; only service_role
-- or the server-owned `consent_records` trigger may transition consent_status.
create or replace function public.enforce_server_owned_consent_status()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  jwt_role text := coalesce(
    current_setting('request.jwt.claim.role', true),
    (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role'),
    ''
  );
  sync_bypass text := coalesce(current_setting('storypals.consent_sync', true), '');
begin
  if tg_op = 'INSERT' then
    if jwt_role <> 'service_role' and sync_bypass <> 'on' and new.consent_status <> 'pending' then
      raise exception 'consent_status is server-owned and must start as pending';
    end if;
  elsif tg_op = 'UPDATE' then
    if new.consent_status is distinct from old.consent_status
       and jwt_role <> 'service_role'
       and sync_bypass <> 'on' then
      raise exception 'consent_status cannot be modified by client; verification requires a server-owned consent_records entry';
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_enforce_server_owned_consent_status on public.parents;
create trigger trg_enforce_server_owned_consent_status
  before insert or update on public.parents
  for each row execute function public.enforce_server_owned_consent_status();

-- Derive `parents.consent_status` automatically from server-owned `consent_records`.
create or replace function public.sync_parent_consent_from_records()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  target_parent uuid := coalesce(new.parent_id, old.parent_id);
  has_active_verified boolean;
  has_any_revoked boolean;
  next_status public.consent_status;
begin
  select exists (
    select 1
    from public.consent_records cr
    where cr.parent_id = target_parent
      and cr.verified_at is not null
      and cr.revoked_at is null
      and cr.method <> 'dev_bypass'
  ) into has_active_verified;

  select exists (
    select 1
    from public.consent_records cr
    where cr.parent_id = target_parent
      and cr.revoked_at is not null
  ) into has_any_revoked;

  if has_active_verified then
    next_status := 'verified';
  elsif has_any_revoked then
    next_status := 'revoked';
  else
    next_status := 'pending';
  end if;

  perform set_config('storypals.consent_sync', 'on', true);
  update public.parents
     set consent_status = next_status,
         updated_at = now()
   where id = target_parent;
  return coalesce(new, old);
end;
$$;

drop trigger if exists trg_sync_parent_consent_from_records on public.consent_records;
create trigger trg_sync_parent_consent_from_records
  after insert or update or delete on public.consent_records
  for each row execute function public.sync_parent_consent_from_records();

-- Allow a parent to revoke their own consent at any time (COPPA right), while
-- verification remains strictly service_role-owned.
create or replace function public.revoke_my_consent()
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

  update public.consent_records
     set revoked_at = now()
   where parent_id = caller_id
     and revoked_at is null;

  perform set_config('storypals.consent_sync', 'on', true);
  update public.parents
     set consent_status = 'revoked',
         updated_at = now()
   where id = caller_id
  returning * into updated_parent;

  return updated_parent;
end;
$$;

grant execute on function public.revoke_my_consent() to authenticated;

-- ============================================================================
-- 2. TRANSACTIONAL BOOK CREATION & APPROVED INVITE CO-AUTHORING
-- ============================================================================

-- Remove direct client INSERT policies that allowed adding a child to another family's book.
drop policy if exists "book_members_insert_own_child" on public.book_members;
drop policy if exists "books_insert_authenticated" on public.books;

-- Create a book and its initial owner in a single server transaction.
create or replace function public.create_book_with_owner(
  p_title text,
  p_story_idea text default '',
  p_art_style text default 'watercolor',
  p_age_band public.age_band default '8-10',
  p_collab_mode public.collab_mode default 'solo',
  p_turn_mode public.turn_mode default 'page',
  p_owner_child_id uuid default null,
  p_coauthor_child_id uuid default null
)
returns public.books
language plpgsql
security definer
set search_path = public
as $$
declare
  caller_id uuid := auth.uid();
  created_book public.books;
begin
  if caller_id is null then
    raise exception 'Authentication required';
  end if;

  if not exists (
    select 1 from public.parents p
    where p.id = caller_id and p.consent_status = 'verified'
  ) then
    raise exception 'Verified parental consent is required to create a book';
  end if;

  if p_owner_child_id is null or not exists (
    select 1 from public.children c
    where c.id = p_owner_child_id
      and c.parent_id = caller_id
      and c.deleted_at is null
  ) then
    raise exception 'Owner child must belong to the authenticated parent';
  end if;

  if p_coauthor_child_id is not null and p_coauthor_child_id <> p_owner_child_id then
    -- At creation time, only a sibling owned by the same verified parent may be attached directly;
    -- cross-family co-authors must join through `approve_book_invite`.
    if not exists (
      select 1 from public.children c
      where c.id = p_coauthor_child_id
        and c.parent_id = caller_id
        and c.deleted_at is null
    ) then
      raise exception 'Cross-family co-authors must be added through an approved invite';
    end if;
  end if;

  insert into public.books (
    title,
    story_idea,
    art_style,
    age_band,
    status,
    collab_mode,
    turn_mode,
    current_turn_child_id
  )
  values (
     left(trim(coalesce(nullif(trim(p_title), ''), 'My Story')), 80),
    nullif(trim(coalesce(p_story_idea, '')), ''),
    coalesce(nullif(trim(p_art_style), ''), 'watercolor'),
    p_age_band,
    'draft',
    case when p_coauthor_child_id is not null and p_coauthor_child_id <> p_owner_child_id
         then p_collab_mode else 'solo'::public.collab_mode end,
    p_turn_mode,
    p_owner_child_id
  )
  returning * into created_book;

  insert into public.book_members (book_id, child_id, role)
  values (created_book.id, p_owner_child_id, 'owner');

  if p_coauthor_child_id is not null and p_coauthor_child_id <> p_owner_child_id then
    insert into public.book_members (book_id, child_id, role)
    values (created_book.id, p_coauthor_child_id, 'coauthor');
  end if;

  return created_book;
end;
$$;

grant execute on function public.create_book_with_owner(
  text, text, text, public.age_band, public.collab_mode, public.turn_mode, uuid, uuid
) to authenticated;

-- Add a co-author to an existing book exclusively through an approved, un-expired invite.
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

  if not exists (
    select 1 from public.parents p
    where p.id = caller_id and p.consent_status = 'verified'
  ) then
    raise exception 'Verified parental consent is required to approve a book invite';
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

  -- Confirm the inviter is an owner of the target book and the inviter's parent has verified consent.
  select c.parent_id into inviter_parent_id
  from public.children c
  join public.book_members bm on bm.child_id = c.id and bm.book_id = inv.book_id
  where c.id = inv.inviter_child_id
    and c.deleted_at is null
    and bm.role = 'owner';

  if inviter_parent_id is null or not exists (
    select 1 from public.parents p
    where p.id = inviter_parent_id and p.consent_status = 'verified'
  ) then
    raise exception 'Inviting family does not have active ownership or verified consent';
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

grant execute on function public.approve_book_invite(uuid, uuid) to authenticated;

-- ============================================================================
-- 3. PAGE MODERATION & SERVER-OWNED ARTWORK FIELDS
-- ============================================================================

create or replace function public.enforce_page_moderation_integrity()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  jwt_role text := coalesce(
    current_setting('request.jwt.claim.role', true),
    (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role'),
    ''
  );
begin
  if jwt_role <> 'service_role' then
    if tg_op = 'INSERT' then
      new.moderation_status := 'pending';
      new.image_path := null;
      new.scene_prompt := null;
    elsif tg_op = 'UPDATE' then
      if new.image_path is distinct from old.image_path
         or new.scene_prompt is distinct from old.scene_prompt then
        raise exception 'image_path and scene_prompt are server-managed fields';
      end if;
      if new.text is distinct from old.text then
        new.moderation_status := 'pending';
        new.version := old.version + 1;
      elsif new.moderation_status is distinct from old.moderation_status
            and new.moderation_status <> 'hidden_by_parent' then
        raise exception 'moderation_status can only be marked clean by the moderation service';
      end if;
    end if;
  end if;
  new.updated_at := now();
  return new;
end;
$$;

drop trigger if exists trg_enforce_page_moderation_integrity on public.pages;
create trigger trg_enforce_page_moderation_integrity
  before insert or update on public.pages
  for each row execute function public.enforce_page_moderation_integrity();

-- ============================================================================
-- 4. ATOMIC MONTHLY QUOTA ENFORCEMENT (SERVICE ROLE)
-- ============================================================================

create or replace function public.consume_usage_quota(
  p_parent_id uuid,
  p_cost int default 1
)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  current_period text := to_char(now() at time zone 'utc', 'YYYY-MM');
  new_used int;
begin
  if p_cost <= 0 then
    return true;
  end if;

  insert into public.usage_quotas (parent_id, period, images_used, images_limit)
  values (p_parent_id, current_period, 0, 60)
  on conflict (parent_id, period) do nothing;

  update public.usage_quotas
     set images_used = images_used + p_cost
   where parent_id = p_parent_id
     and period = current_period
     and images_used + p_cost <= images_limit
  returning images_used into new_used;

  return found;
end;
$$;

revoke all on function public.consume_usage_quota(uuid, int) from public, anon, authenticated;
grant execute on function public.consume_usage_quota(uuid, int) to service_role;

-- ============================================================================
-- 5. STORAGE ACCESS POLICY FOR BOOK ARTWORK
-- ============================================================================

drop policy if exists "book_images_select_member" on storage.objects;
create policy "book_images_select_member" on storage.objects
  for select to authenticated
  using (
    bucket_id = 'book-images'
    and (storage.foldername(name))[1] = 'books'
    and (storage.foldername(name))[2] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    and public.can_access_book(((storage.foldername(name))[2])::uuid)
  );
