-- BookFort: remove family-beta allowlist gate, track subscriptions server-side,
-- and enforce Pro vs Free monthly illustration quotas.
-- Review carefully, then apply manually (e.g., via `supabase db push` or SQL Editor).

-- ============================================================================
-- 1. SERVER-SIDE SUBSCRIPTION TRACKING (RevenueCat source of truth)
-- ============================================================================

create table if not exists public.subscriptions (
  parent_id uuid primary key references public.parents(id) on delete cascade,
  plan_tier text not null default 'free'
    check (plan_tier in ('free', 'pro')),
  status text not null default 'inactive'
    check (status in (
      'inactive',
      'trialing',
      'active',
      'grace_period',
      'billing_issue',
      'expired',
      'canceled'
    )),
  entitlement_id text,
  product_id text,
  store text,
  will_renew boolean not null default false,
  current_period_ends_at timestamptz,
  revenuecat_app_user_id text,
  last_event_id text,
  last_event_at timestamptz,
  updated_at timestamptz not null default now()
);

create index if not exists subscriptions_tier_status_idx
  on public.subscriptions (plan_tier, status);

alter table public.subscriptions enable row level security;

-- Clients may ONLY read their own subscription row; only service_role
-- (RevenueCat webhook & sync-subscription Edge Function) may write it.
revoke all on public.subscriptions from public, anon;
grant select on public.subscriptions to authenticated;
grant all on public.subscriptions to service_role;

drop policy if exists "subscriptions_select_own" on public.subscriptions;
create policy "subscriptions_select_own" on public.subscriptions
  for select
  to authenticated
  using (parent_id = auth.uid());

-- ============================================================================
-- 2. PRO VS FREE MONTHLY ILLUSTRATION QUOTA ENFORCEMENT
-- ============================================================================

-- Returns true if the parent currently has an active Pro entitlement.
create or replace function public.is_parent_pro(p_parent_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.subscriptions s
    where s.parent_id = p_parent_id
      and s.plan_tier = 'pro'
      and s.status in ('active', 'trialing', 'grace_period')
      and (s.current_period_ends_at is null or s.current_period_ends_at > now())
  );
$$;

revoke all on function public.is_parent_pro(uuid) from public, anon;
grant execute on function public.is_parent_pro(uuid) to authenticated, service_role;

-- Monthly AI illustration allowance: Free = 15/month, BookFort Plus (Pro) = 100/month.
create or replace function public.effective_image_limit(p_parent_id uuid)
returns int
language sql
stable
security definer
set search_path = public
as $$
  select case when public.is_parent_pro(p_parent_id) then 100 else 15 end;
$$;

revoke all on function public.effective_image_limit(uuid) from public, anon;
grant execute on function public.effective_image_limit(uuid) to authenticated, service_role;

-- Adjust table default for new periods to the Free limit (15).
alter table public.usage_quotas
  alter column images_limit set default 15;

-- Atomic quota consumption that dynamically syncs the parent's current-month
-- limit with their Pro vs Free subscription tier.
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
  target_limit int := public.effective_image_limit(p_parent_id);
  new_used int;
begin
  if p_cost <= 0 then
    return true;
  end if;

  insert into public.usage_quotas (parent_id, period, images_used, images_limit)
  values (p_parent_id, current_period, 0, target_limit)
  on conflict (parent_id, period) do update
    set images_limit = target_limit;

  update public.usage_quotas
     set images_used = images_used + p_cost,
         images_limit = target_limit
   where parent_id = p_parent_id
     and period = current_period
     and images_used + p_cost <= target_limit
  returning images_used into new_used;

  return found;
end;
$$;

revoke all on function public.consume_usage_quota(uuid, int) from public, anon, authenticated;
grant execute on function public.consume_usage_quota(uuid, int) to service_role;

-- Read-only helper for the Flutter Settings UI to show accurate plan + usage.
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
  target_limit := case when is_pro then 100 else 15 end;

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
-- 3. OPEN PARENTAL CONSENT (REMOVE FAMILY BETA ALLOWLIST GATE)
-- ============================================================================

create or replace function public.grant_parent_consent(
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
  meta_name text := btrim(coalesce(auth.jwt() -> 'user_metadata' ->> 'full_name', ''));
  fallback_name text;
  clean_scopes text[];
  result public.parents;
begin
  if caller_id is null then
    raise exception 'Authentication required';
  end if;

  select coalesce(array_agg(distinct s), '{}')
    into clean_scopes
  from unnest(p_scopes) as s
  where s in ('ai_processing', 'friend_collab');

  if not ('ai_processing' = any (clean_scopes)) then
    raise exception 'ai_processing consent is required';
  end if;

  if meta_name <> '' then
    fallback_name := meta_name;
  elsif caller_email <> ''
    and caller_email not like '%@privaterelay.appleid.com'
    and position('@' in caller_email) > 1 then
    fallback_name := split_part(caller_email, '@', 1);
  else
    fallback_name := 'Grown-up';
  end if;

  insert into public.parents (id, display_name)
  values (caller_id, fallback_name)
  on conflict (id) do nothing;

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
    clean_scopes,
    'in-app-consent',
    now()
  );
  -- trg_sync_parent_consent_from_records flips parents.consent_status to 'verified'.

  select * into result from public.parents where id = caller_id;
  return result;
end;
$$;

revoke all on function public.grant_parent_consent(text[]) from public, anon;
grant execute on function public.grant_parent_consent(text[]) to authenticated;

-- Keep grant_beta_consent as a backward-compatible alias (without allowlist gate)
-- so any existing builds continue working seamlessly.
create or replace function public.grant_beta_consent(
  p_scopes text[] default array['ai_processing', 'friend_collab']
)
returns public.parents
language sql
security definer
set search_path = public
as $$
  select public.grant_parent_consent(p_scopes);
$$;

revoke all on function public.grant_beta_consent(text[]) from public, anon;
grant execute on function public.grant_beta_consent(text[]) to authenticated;
