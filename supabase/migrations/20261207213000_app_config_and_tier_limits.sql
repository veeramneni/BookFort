-- BookFort: Centralized, tier-aware app_config table & server-side limit enforcement.
-- Review carefully, then apply manually (e.g., via `supabase db push` or SQL Editor).
--
-- Design:
--   - `public.app_config` stores any global or tier-scoped app configuration as
--     `(key, plan_tier) -> jsonb value`.
--   - `plan_tier` supports:
--       * 'default' : global app-level config & fallback when a tier override is absent
--       * 'free'    : Free plan override
--       * 'pro'     : BookFort Plus (pro) plan override
--   - `is_public = true` entries are safe to expose to authenticated clients via
--     `get_my_app_config()`; `is_public = false` entries stay server-only.
--   - Enforces `max_main_pages_per_book` server-side for BOTH direct page inserts
--     (via BEFORE INSERT/UPDATE trigger on `public.pages`) and `public.insert_page_at`.
--   - Also moves `monthly_image_limit` (`effective_image_limit` / `get_my_quota_status`)
--     onto `public.app_config` so Free vs Plus quotas share the same source of truth.

-- ============================================================================
-- 1. APP_CONFIG TABLE & RLS
-- ============================================================================

create table if not exists public.app_config (
  key text not null
    check (key ~ '^[a-z][a-z0-9_]{1,63}$'),
  plan_tier text not null default 'default'
    check (plan_tier in ('default', 'free', 'pro')),
  value jsonb not null,
  description text,
  is_public boolean not null default true,
  updated_at timestamptz not null default now(),
  primary key (key, plan_tier)
);

create or replace function public.touch_app_config_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

drop trigger if exists trg_touch_app_config_updated_at on public.app_config;
create trigger trg_touch_app_config_updated_at
  before update on public.app_config
  for each row execute function public.touch_app_config_updated_at();

alter table public.app_config enable row level security;

-- Authenticated clients may only read public config keys; writes are strictly
-- restricted to service_role / database admins.
revoke all on public.app_config from public, anon;
grant select on public.app_config to authenticated;
grant all on public.app_config to service_role;

drop policy if exists "app_config_select_public" on public.app_config;
create policy "app_config_select_public" on public.app_config
  for select
  to authenticated
  using (is_public = true);

-- ============================================================================
-- 2. INITIAL SEED CONFIGURATION (ON CONFLICT DO NOTHING preserves operator edits)
-- ============================================================================

insert into public.app_config (key, plan_tier, value, description, is_public)
values
  (
    'max_main_pages_per_book',
    'default',
    '16'::jsonb,
    'Fallback maximum main story pages per book when no tier override applies. Set value to JSON null for unlimited.',
    true
  ),
  (
    'max_main_pages_per_book',
    'free',
    '16'::jsonb,
    'Maximum main story pages per book for Free plan families. Set value to JSON null for unlimited.',
    true
  ),
  (
    'max_main_pages_per_book',
    'pro',
    '32'::jsonb,
    'Maximum main story pages per book for BookFort Plus (pro) families. Set value to JSON null for unlimited.',
    true
  ),
  (
    'monthly_image_limit',
    'default',
    '15'::jsonb,
    'Fallback monthly AI illustration allowance when no tier override applies.',
    true
  ),
  (
    'monthly_image_limit',
    'free',
    '15'::jsonb,
    'Monthly AI illustration allowance for Free plan families.',
    true
  ),
  (
    'monthly_image_limit',
    'pro',
    '100'::jsonb,
    'Monthly AI illustration allowance for BookFort Plus (pro) families.',
    true
  )
on conflict (key, plan_tier) do nothing;

-- ============================================================================
-- 3. TIER RESOLUTION & GENERIC APP_CONFIG LOOKUP HELPERS
-- ============================================================================

-- Resolves a parent's active plan tier ('pro' for BookFort Plus, else 'free').
create or replace function public.parent_plan_tier(p_parent_id uuid)
returns text
language sql
stable
security definer
set search_path = public
as $$
  select case when public.is_parent_pro(p_parent_id) then 'pro' else 'free' end;
$$;

revoke all on function public.parent_plan_tier(uuid) from public, anon, authenticated;
grant execute on function public.parent_plan_tier(uuid) to service_role;

-- Resolves a book's effective plan tier: if any non-deleted author on the book
-- belongs to an active BookFort Plus family, the book receives Plus limits so
-- co-authors can collaborate smoothly without hitting Free caps.
create or replace function public.book_plan_tier(p_book_id uuid)
returns text
language sql
stable
security definer
set search_path = public
as $$
  select case
    when exists (
      select 1
      from public.book_members bm
      join public.children c on c.id = bm.child_id
      where bm.book_id = p_book_id
        and c.deleted_at is null
        and public.is_parent_pro(c.parent_id)
    ) then 'pro'
    else 'free'
  end;
$$;

revoke all on function public.book_plan_tier(uuid) from public, anon, authenticated;
grant execute on function public.book_plan_tier(uuid) to service_role;

-- Raw JSONB lookup: prefers exact (key, plan_tier), falling back to (key, 'default').
-- Returns SQL NULL only when no matching row exists. (A row with value = 'null'::jsonb
-- returns JSONB null, which is IS NOT NULL in SQL and jsonb_typeof(...) = 'null'.)
create or replace function public.get_app_config(
  p_key text,
  p_plan_tier text default 'default'
)
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  select ac.value
  from public.app_config ac
  where ac.key = p_key
    and ac.plan_tier in (coalesce(p_plan_tier, 'default'), 'default')
  order by case when ac.plan_tier = coalesce(p_plan_tier, 'default') then 0 else 1 end
  limit 1;
$$;

revoke all on function public.get_app_config(text, text) from public, anon, authenticated;
grant execute on function public.get_app_config(text, text) to service_role;

-- Raw JSONB lookup resolved for a specific parent's active plan tier.
create or replace function public.get_app_config_for_parent(
  p_key text,
  p_parent_id uuid
)
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  select public.get_app_config(p_key, public.parent_plan_tier(p_parent_id));
$$;

revoke all on function public.get_app_config_for_parent(text, uuid) from public, anon, authenticated;
grant execute on function public.get_app_config_for_parent(text, uuid) to service_role;

-- Typed integer lookup. Preserves JSON `null` as SQL NULL (useful for "unlimited"),
-- and falls back to `p_fallback` only if the key is missing or not a valid integer.
create or replace function public.get_app_config_int(
  p_key text,
  p_plan_tier text default 'default',
  p_fallback int default null
)
returns int
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  raw_val jsonb := public.get_app_config(p_key, p_plan_tier);
  val_type text;
  parsed numeric;
begin
  if raw_val is null then
    return p_fallback;
  end if;
  val_type := jsonb_typeof(raw_val);
  if val_type = 'null' then
    return null;
  end if;
  if val_type = 'number' then
    parsed := (raw_val #>> '{}')::numeric;
    if parsed = trunc(parsed) then
      return parsed::int;
    end if;
  end if;
  return p_fallback;
exception
  when others then
    return p_fallback;
end;
$$;

revoke all on function public.get_app_config_int(text, text, int) from public, anon, authenticated;
grant execute on function public.get_app_config_int(text, text, int) to service_role;

-- Typed boolean lookup for future feature flags & toggles.
create or replace function public.get_app_config_bool(
  p_key text,
  p_plan_tier text default 'default',
  p_fallback boolean default null
)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  raw_val jsonb := public.get_app_config(p_key, p_plan_tier);
  val_type text;
begin
  if raw_val is null then
    return p_fallback;
  end if;
  val_type := jsonb_typeof(raw_val);
  if val_type = 'null' then
    return null;
  end if;
  if val_type = 'boolean' then
    return (raw_val #>> '{}')::boolean;
  end if;
  return p_fallback;
exception
  when others then
    return p_fallback;
end;
$$;

revoke all on function public.get_app_config_bool(text, text, boolean) from public, anon, authenticated;
grant execute on function public.get_app_config_bool(text, text, boolean) to service_role;

-- Typed text lookup for future string settings (e.g., min_app_version, prompts).
create or replace function public.get_app_config_text(
  p_key text,
  p_plan_tier text default 'default',
  p_fallback text default null
)
returns text
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  raw_val jsonb := public.get_app_config(p_key, p_plan_tier);
  val_type text;
begin
  if raw_val is null then
    return p_fallback;
  end if;
  val_type := jsonb_typeof(raw_val);
  if val_type = 'null' then
    return null;
  end if;
  if val_type = 'string' then
    return raw_val #>> '{}';
  end if;
  return p_fallback;
end;
$$;

revoke all on function public.get_app_config_text(text, text, text) from public, anon, authenticated;
grant execute on function public.get_app_config_text(text, text, text) to service_role;

-- ============================================================================
-- 4. EFFECTIVE LIMITS BACKED BY APP_CONFIG
-- ============================================================================

-- Effective max main pages for a given book (returns NULL if configured as unlimited).
create or replace function public.effective_max_main_pages(p_book_id uuid)
returns int
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  tier text := public.book_plan_tier(p_book_id);
  configured int;
begin
  configured := public.get_app_config_int('max_main_pages_per_book', tier, 16);
  if configured is null then
    return null;
  end if;
  return greatest(1, configured);
end;
$$;

revoke all on function public.effective_max_main_pages(uuid) from public, anon, authenticated;
grant execute on function public.effective_max_main_pages(uuid) to service_role;

-- Batch lookup of server-resolved effective page caps for accessible books.
-- Uses `book_plan_tier(b.id)` so a Free co-author on a BookFort Plus book sees
-- the book's Plus cap (and `null` when configured as unlimited) without exposing
-- another parent's subscription details.
create or replace function public.get_books_effective_limits(
  p_book_ids uuid[]
)
returns table (
  book_id uuid,
  max_main_pages int
)
language sql
stable
security definer
set search_path = public
as $$
  select
    b.id as book_id,
    public.effective_max_main_pages(b.id) as max_main_pages
  from public.books b
  where b.id = any (coalesce(p_book_ids, '{}'::uuid[]))
    and public.can_access_book(b.id);
$$;

revoke all on function public.get_books_effective_limits(uuid[]) from public, anon;
grant execute on function public.get_books_effective_limits(uuid[]) to authenticated;

-- Monthly AI illustration allowance backed by app_config (always >= 1).
create or replace function public.effective_image_limit(p_parent_id uuid)
returns int
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  tier text := public.parent_plan_tier(p_parent_id);
  fallback int := case when tier = 'pro' then 100 else 15 end;
  configured int;
begin
  configured := public.get_app_config_int('monthly_image_limit', tier, fallback);
  return greatest(1, coalesce(configured, fallback));
end;
$$;

revoke all on function public.effective_image_limit(uuid) from public, anon;
grant execute on function public.effective_image_limit(uuid) to authenticated, service_role;

-- Keep get_my_quota_status() aligned with app_config via effective_image_limit().
create or replace function public.get_my_quota_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  caller_id uuid := auth.uid();
  current_period text := to_char(now() at time zone 'utc', 'YYYY-MM');
  is_pro boolean;
  target_limit int;
  used_count int := 0;
  sub_row public.subscriptions;
begin
  if caller_id is null then
    raise exception 'Authentication required';
  end if;

  select * into sub_row
  from public.subscriptions
  where parent_id = caller_id;

  is_pro := public.is_parent_pro(caller_id);
  target_limit := public.effective_image_limit(caller_id);

  select coalesce(u.images_used, 0)
    into used_count
  from public.usage_quotas u
  where u.parent_id = caller_id
    and u.period = current_period;

  return jsonb_build_object(
    'plan_tier', case when is_pro then 'pro' else 'free' end,
    'status', coalesce(sub_row.status, 'inactive'),
    'is_pro', is_pro,
    'images_used', coalesce(used_count, 0),
    'images_limit', target_limit,
    'period', current_period,
    'will_renew', coalesce(sub_row.will_renew, false),
    'current_period_ends_at', sub_row.current_period_ends_at,
    'product_id', sub_row.product_id,
    'store', sub_row.store
  );
end;
$$;

revoke all on function public.get_my_quota_status() from public, anon;
grant execute on function public.get_my_quota_status() to authenticated;

-- ============================================================================
-- 5. CLIENT RPC: GET EFFECTIVE PUBLIC APP_CONFIG FOR CALLER'S TIER
-- ============================================================================

-- Returns all `is_public = true` config keys resolved for the caller's active
-- subscription tier ('free' vs 'pro'), plus resolved tier maps ('default', 'free',
-- 'pro') so the client can render accurate Free vs Plus comparisons without
-- hardcoding any limits.
create or replace function public.get_my_app_config()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  caller_id uuid := auth.uid();
  is_pro boolean;
  tier text;
  resolved_values jsonb;
  default_tier jsonb;
  free_tier jsonb;
  pro_tier jsonb;
begin
  if caller_id is null then
    raise exception 'Authentication required';
  end if;

  is_pro := public.is_parent_pro(caller_id);
  tier := case when is_pro then 'pro' else 'free' end;

  select coalesce(jsonb_object_agg(k.key, k.value), '{}'::jsonb)
    into resolved_values
  from (
    select distinct on (ac.key) ac.key, ac.value
    from public.app_config ac
    where ac.is_public = true
      and ac.plan_tier in (tier, 'default')
    order by ac.key, case when ac.plan_tier = tier then 0 else 1 end
  ) k;

  select coalesce(jsonb_object_agg(ac.key, ac.value), '{}'::jsonb)
    into default_tier
  from public.app_config ac
  where ac.is_public = true
    and ac.plan_tier = 'default';

  select coalesce(jsonb_object_agg(k.key, k.value), '{}'::jsonb)
    into free_tier
  from (
    select distinct on (ac.key) ac.key, ac.value
    from public.app_config ac
    where ac.is_public = true
      and ac.plan_tier in ('free', 'default')
    order by ac.key, case when ac.plan_tier = 'free' then 0 else 1 end
  ) k;

  select coalesce(jsonb_object_agg(k.key, k.value), '{}'::jsonb)
    into pro_tier
  from (
    select distinct on (ac.key) ac.key, ac.value
    from public.app_config ac
    where ac.is_public = true
      and ac.plan_tier in ('pro', 'default')
    order by ac.key, case when ac.plan_tier = 'pro' then 0 else 1 end
  ) k;

  return jsonb_build_object(
    'plan_tier', tier,
    'is_pro', is_pro,
    'values', resolved_values,
    'tiers', jsonb_build_object(
      'default', default_tier,
      'free', free_tier,
      'pro', pro_tier
    )
  );
end;
$$;

revoke all on function public.get_my_app_config() from public, anon;
grant execute on function public.get_my_app_config() to authenticated;

-- ============================================================================
-- 6. SERVER-SIDE ENFORCEMENT OF MAX_MAIN_PAGES_PER_BOOK
-- ============================================================================

-- Enforces `max_main_pages_per_book` on ALL non-service-role page inserts,
-- blocks moving an existing page to another book (keeping `book_id` immutable
-- for client updates), and prevents flipping an alternate ending into a main
-- page past the book's configured cap.
create or replace function public.enforce_book_page_limit()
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
  max_pages int;
  main_count int;
begin
  if jwt_role = 'service_role' then
    return new;
  end if;

  if tg_op = 'UPDATE' and new.book_id is distinct from old.book_id then
    raise exception 'book_id cannot be changed on an existing page'
      using errcode = '42501';
  end if;

  if new.is_alternate_ending = true then
    return new;
  end if;

  if tg_op = 'UPDATE'
     and old.is_alternate_ending = false
     and new.book_id is not distinct from old.book_id then
    return new;
  end if;

  -- Lock parent book row first (same lock order as insert_page_at) to prevent
  -- concurrent inserts from racing past the configured page cap.
  perform 1
  from public.books
  where id = new.book_id
  for update;

  max_pages := public.effective_max_main_pages(new.book_id);
  if max_pages is null then
    return new;
  end if;

  select count(*) into main_count
  from public.pages
  where book_id = new.book_id
    and is_alternate_ending = false
    and id is distinct from new.id;

  if main_count >= max_pages then
    raise exception 'Maximum page limit (% pages) reached for this book', max_pages
      using errcode = 'P0001';
  end if;

  return new;
end;
$$;

drop trigger if exists trg_enforce_book_page_limit on public.pages;
create trigger trg_enforce_book_page_limit
  before insert or update of is_alternate_ending, book_id on public.pages
  for each row execute function public.enforce_book_page_limit();

-- Update insert_page_at to enforce the same app_config limit before renumbering.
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
  max_pages int;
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

  max_pages := public.effective_max_main_pages(p_book_id);
  if max_pages is not null and main_count >= max_pages then
    raise exception 'Maximum page limit (% pages) reached for this book', max_pages
      using errcode = 'P0001';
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
