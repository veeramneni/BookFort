-- StoryPals: family-beta consent + client write paths for the Flutter app.
-- Review, then apply with `supabase db push`.
--
-- AFTER PUSHING, allow your own account(s) to self-attest consent:
--   insert into public.beta_allowlist (email, note) values ('you@example.com', 'owner');
--
-- NOTE: grant_beta_consent is a click-through attestation limited to allow-listed
-- emails. It is intended ONLY for the invited family beta. Before a public launch,
-- replace it with a real verifiable method (signed form / card check) writing
-- consent_records through service_role.

-- ============================================================================
-- 1. FAMILY BETA CONSENT (allow-list gated)
-- ============================================================================

create table if not exists public.beta_allowlist (
  email text primary key,
  note text,
  created_at timestamptz not null default now()
);
alter table public.beta_allowlist enable row level security;
-- Intentionally no policies: only service_role and security-definer functions read it.
revoke all on public.beta_allowlist from anon, authenticated;

create or replace function public.grant_beta_consent(
  p_scopes text[] default array['ai_processing', 'friend_collab']
)
returns public.parents
language plpgsql
security definer
set search_path = public
as $$
declare
  caller_id uuid := auth.uid();
  caller_email text := lower(coalesce(auth.jwt() ->> 'email', ''));
  clean_scopes text[];
  result public.parents;
begin
  if caller_id is null then
    raise exception 'Authentication required';
  end if;

  if not exists (
    select 1 from public.beta_allowlist b where lower(b.email) = caller_email
  ) then
    raise exception 'This account is not on the family beta allowlist';
  end if;

  select coalesce(array_agg(distinct s), '{}')
    into clean_scopes
  from unnest(p_scopes) as s
  where s in ('ai_processing', 'friend_collab');

  if not ('ai_processing' = any (clean_scopes)) then
    raise exception 'ai_processing consent is required';
  end if;

  insert into public.parents (id, display_name)
  values (caller_id, coalesce(nullif(split_part(caller_email, '@', 1), ''), 'Parent'))
  on conflict (id) do nothing;

  insert into public.consent_records (parent_id, method, scopes, artifact_storage_path, verified_at)
  values (caller_id, 'signed_form', clean_scopes, 'beta-attestation', now());
  -- trg_sync_parent_consent_from_records flips parents.consent_status to 'verified'.

  select * into result from public.parents where id = caller_id;
  return result;
end;
$$;

revoke all on function public.grant_beta_consent(text[]) from public, anon;
grant execute on function public.grant_beta_consent(text[]) to authenticated;

-- ============================================================================
-- 2. CHARACTERS: client may edit kid-authored fields, never server fields
-- ============================================================================

drop policy if exists "characters_update_member" on public.characters;
create policy "characters_update_member" on public.characters
  for update
  using (public.can_access_book(book_id))
  with check (public.can_access_book(book_id));

drop policy if exists "characters_delete_creator" on public.characters;
create policy "characters_delete_creator" on public.characters
  for delete
  using (
    public.can_access_book(book_id)
    and created_by_child_id in (select public.my_child_ids())
  );

create or replace function public.enforce_character_server_fields()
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
      new.locked_description := null;
      new.reference_image_path := null;
      new.status := 'queued';
    elsif tg_op = 'UPDATE' then
      if new.locked_description is distinct from old.locked_description
         or new.reference_image_path is distinct from old.reference_image_path
         or new.status is distinct from old.status
         or new.book_id is distinct from old.book_id
         or new.created_by_child_id is distinct from old.created_by_child_id then
        raise exception 'locked_description, reference_image_path and status are server-managed fields';
      end if;
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_enforce_character_server_fields on public.characters;
create trigger trg_enforce_character_server_fields
  before insert or update on public.characters
  for each row execute function public.enforce_character_server_fields();

-- ============================================================================
-- 3. PAGES, PAGE_CHARACTERS, BOOKS: delete + scene-cast writes
-- ============================================================================

drop policy if exists "pages_delete_author" on public.pages;
create policy "pages_delete_author" on public.pages
  for delete
  using (
    public.can_access_book(book_id)
    and author_child_id in (select public.my_child_ids())
  );

drop policy if exists "page_characters_insert_author" on public.page_characters;
create policy "page_characters_insert_author" on public.page_characters
  for insert
  with check (
    exists (
      select 1
      from public.pages pg
      join public.characters ch on ch.book_id = pg.book_id
      where pg.id = page_characters.page_id
        and ch.id = page_characters.character_id
        and public.can_access_book(pg.book_id)
        and pg.author_child_id in (select public.my_child_ids())
    )
  );

drop policy if exists "page_characters_delete_author" on public.page_characters;
create policy "page_characters_delete_author" on public.page_characters
  for delete
  using (
    exists (
      select 1 from public.pages pg
      where pg.id = page_characters.page_id
        and pg.author_child_id in (select public.my_child_ids())
    )
  );

drop policy if exists "books_delete_owner" on public.books;
create policy "books_delete_owner" on public.books
  for delete
  using (
    exists (
      select 1 from public.book_members bm
      where bm.book_id = books.id
        and bm.role = 'owner'
        and bm.child_id in (select public.my_child_ids())
    )
  );

-- ============================================================================
-- 4. EXPLICIT GRANTS (new Supabase projects do not auto-expose public tables)
-- RLS above still decides which rows each caller can touch.
-- ============================================================================

grant usage on schema public to anon, authenticated, service_role;

grant select, insert, update on public.parents to authenticated;
grant select on public.consent_records to authenticated;
grant select, insert, update on public.children to authenticated;
grant select on public.friendships to authenticated;
grant select, update, delete on public.books to authenticated;
grant select on public.book_members to authenticated;
grant select on public.invites to authenticated;
grant select, insert, update, delete on public.characters to authenticated;
grant select, insert, update, delete on public.pages to authenticated;
grant select, insert, delete on public.page_characters to authenticated;
grant select on public.turns to authenticated;
grant select on public.generation_jobs to authenticated;
grant select, insert on public.share_approvals to authenticated;
grant select on public.usage_quotas to authenticated;

grant all on all tables in schema public to service_role;
grant all on all sequences in schema public to service_role;

grant execute on function public.my_child_ids() to authenticated, service_role;
grant execute on function public.can_access_book(uuid) to authenticated, service_role;
