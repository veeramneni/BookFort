-- BookFort: AI Rate Limits, Narration Audio Cache & RPC Privilege Hardening
-- Combines the 2 pending migrations cleanly into one script:
--   1. Private `book-audio` Storage bucket for server-side narration caching
--   2. Per-parent atomic AI rate limits (`public.ai_rate_limits` + `consume_ai_rate_limit`)
--   3. Lock down arbitrary-UUID helper functions to `service_role` only
--   4. Explicit `REVOKE ... FROM public, anon` on legacy RPCs, RLS helpers & triggers
--
-- Review, then apply manually (e.g. `supabase db push` or Supabase SQL Editor).

-- ============================================================================
-- 1. PRIVATE STORAGE BUCKET FOR CACHED NARRATION AUDIO
-- ============================================================================
-- Accessed exclusively via service_role from the `page-narrate` Edge Function
-- after authenticating the caller, verifying book membership, and checking
-- text moderation. No direct client Storage policies are granted.

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'book-audio',
  'book-audio',
  false,
  10485760,
  array['audio/wav', 'audio/mpeg', 'audio/mp4']
)
on conflict (id) do nothing;

-- ============================================================================
-- 2. SERVER-OWNED PER-PARENT AI RATE LIMIT COUNTERS & ATOMIC RPC
-- ============================================================================

create table if not exists public.ai_rate_limits (
  parent_id uuid not null references public.parents(id) on delete cascade,
  endpoint text not null check (char_length(endpoint) between 1 and 48),
  window_key text not null check (char_length(window_key) between 1 and 32),
  request_count int not null default 0 check (request_count >= 0),
  expires_at timestamptz not null,
  updated_at timestamptz not null default now(),
  primary key (parent_id, endpoint, window_key)
);

create index if not exists ai_rate_limits_expires_at_idx
  on public.ai_rate_limits (expires_at);

alter table public.ai_rate_limits enable row level security;

-- Strictly server-owned: clients cannot read or modify rate-limit counters.
revoke all on table public.ai_rate_limits from public, anon, authenticated;
grant all on table public.ai_rate_limits to service_role;

create or replace function public.consume_ai_rate_limit(
  p_parent_id uuid,
  p_endpoint text,
  p_per_minute int,
  p_per_day int
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_now timestamptz := now();
  v_now_utc timestamp := v_now at time zone 'UTC';
  v_min_key text := 'm:' || to_char(v_now_utc, 'YYYY-MM-DD"T"HH24:MI');
  v_day_key text := 'd:' || to_char(v_now_utc, 'YYYY-MM-DD');
  v_min_count int := 0;
  v_day_count int := 0;
  v_retry_after int := 60;
begin
  perform pg_advisory_xact_lock(
    hashtext('ai_rate_limit:' || p_parent_id::text || ':' || p_endpoint)
  );

  delete from public.ai_rate_limits
   where parent_id = p_parent_id
     and endpoint = p_endpoint
     and expires_at <= v_now;

  select coalesce(request_count, 0)
    into v_min_count
  from public.ai_rate_limits
  where parent_id = p_parent_id
    and endpoint = p_endpoint
    and window_key = v_min_key;
  v_min_count := coalesce(v_min_count, 0);

  select coalesce(request_count, 0)
    into v_day_count
  from public.ai_rate_limits
  where parent_id = p_parent_id
    and endpoint = p_endpoint
    and window_key = v_day_key;
  v_day_count := coalesce(v_day_count, 0);

  if p_per_minute > 0 and v_min_count >= p_per_minute then
    v_retry_after := greatest(1, 60 - extract(second from v_now_utc)::int);
    return jsonb_build_object(
      'allowed', false,
      'window', 'minute',
      'limit', p_per_minute,
      'used', v_min_count,
      'retry_after_seconds', v_retry_after
    );
  end if;

  if p_per_day > 0 and v_day_count >= p_per_day then
    v_retry_after := greatest(
      60,
      extract(
        epoch from (date_trunc('day', v_now_utc) + interval '1 day' - v_now_utc)
      )::int
    );
    return jsonb_build_object(
      'allowed', false,
      'window', 'day',
      'limit', p_per_day,
      'used', v_day_count,
      'retry_after_seconds', v_retry_after
    );
  end if;

  if p_per_minute > 0 then
    insert into public.ai_rate_limits (
      parent_id,
      endpoint,
      window_key,
      request_count,
      expires_at,
      updated_at
    )
    values (
      p_parent_id,
      p_endpoint,
      v_min_key,
      1,
      v_now + interval '2 minutes',
      v_now
    )
    on conflict (parent_id, endpoint, window_key)
    do update set
      request_count = public.ai_rate_limits.request_count + 1,
      expires_at = excluded.expires_at,
      updated_at = v_now;
  end if;

  if p_per_day > 0 then
    insert into public.ai_rate_limits (
      parent_id,
      endpoint,
      window_key,
      request_count,
      expires_at,
      updated_at
    )
    values (
      p_parent_id,
      p_endpoint,
      v_day_key,
      1,
      v_now + interval '26 hours',
      v_now
    )
    on conflict (parent_id, endpoint, window_key)
    do update set
      request_count = public.ai_rate_limits.request_count + 1,
      expires_at = excluded.expires_at,
      updated_at = v_now;
  end if;

  return jsonb_build_object(
    'allowed', true,
    'minute_used', v_min_count + 1,
    'day_used', v_day_count + 1
  );
end;
$$;

revoke all on function public.consume_ai_rate_limit(uuid, text, int, int) from public, anon, authenticated;
grant execute on function public.consume_ai_rate_limit(uuid, text, int, int) to service_role;

-- ============================================================================
-- 3. LOCK DOWN ARBITRARY-UUID HELPER FUNCTIONS TO `service_role` ONLY
-- ============================================================================

revoke all on function public.is_parent_pro(uuid)
  from public, anon, authenticated;
grant execute on function public.is_parent_pro(uuid)
  to service_role;

revoke all on function public.effective_image_limit(uuid)
  from public, anon, authenticated;
grant execute on function public.effective_image_limit(uuid)
  to service_role;

revoke all on function public.has_verified_consent_scope(uuid, text)
  from public, anon, authenticated;
grant execute on function public.has_verified_consent_scope(uuid, text)
  to service_role;

-- ============================================================================
-- 4. REVOKE `public, anon` FROM LEGACY RPCs, RLS HELPERS & TRIGGER FUNCTIONS
-- ============================================================================

revoke all on function public.revoke_my_consent()
  from public, anon;
grant execute on function public.revoke_my_consent()
  to authenticated;

revoke all on function public.create_book_with_owner(
  text, text, text, public.age_band, public.collab_mode, public.turn_mode, uuid, uuid
) from public, anon;
grant execute on function public.create_book_with_owner(
  text, text, text, public.age_band, public.collab_mode, public.turn_mode, uuid, uuid
) to authenticated;

revoke all on function public.approve_book_invite(uuid, uuid)
  from public, anon;
grant execute on function public.approve_book_invite(uuid, uuid)
  to authenticated;

revoke all on function public.restore_page_snapshot(uuid, uuid)
  from public, anon;
grant execute on function public.restore_page_snapshot(uuid, uuid)
  to authenticated;

revoke all on function public.my_child_ids()
  from public, anon;
grant execute on function public.my_child_ids()
  to authenticated, service_role;

revoke all on function public.can_access_book(uuid)
  from public, anon;
grant execute on function public.can_access_book(uuid)
  to authenticated, service_role;

revoke all on function public.enforce_server_owned_consent_status()
  from public, anon, authenticated;

revoke all on function public.sync_parent_consent_from_records()
  from public, anon, authenticated;

revoke all on function public.enforce_page_moderation_integrity()
  from public, anon, authenticated;

revoke all on function public.enforce_character_server_fields()
  from public, anon, authenticated;
