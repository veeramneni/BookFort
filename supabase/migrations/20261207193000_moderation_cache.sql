-- BookFort: Server-Owned Cross-Isolate Moderation Cache
-- Caches recent `allowed = true` text safety verdicts by
-- `(parent_id, age_band, text_hash)` (SHA-256 hex only; no raw child text stored)
-- so duplicate checks (e.g. rapid PDF export taps or repeated page-illustrate
-- character/previous-page checks) skip redundant Vertex AI calls and rate-limit
-- consumption across Edge Function isolates.
--
-- Review, then apply manually (e.g. `supabase db push` or Supabase SQL Editor).

create table if not exists public.moderation_cache (
  parent_id uuid not null references public.parents(id) on delete cascade,
  age_band text not null check (char_length(age_band) between 1 and 16),
  text_hash text not null check (char_length(text_hash) = 64),
  expires_at timestamptz not null,
  created_at timestamptz not null default now(),
  primary key (parent_id, age_band, text_hash)
);

create index if not exists moderation_cache_expires_at_idx
  on public.moderation_cache (expires_at);

alter table public.moderation_cache enable row level security;

-- Strictly server-owned: clients cannot read or modify moderation cache rows.
revoke all on table public.moderation_cache from public, anon, authenticated;
grant all on table public.moderation_cache to service_role;

create or replace function public.prune_expired_moderation_cache(
  p_batch_limit int default 1000
)
returns int
language plpgsql
security definer
set search_path = public
as $$
declare
  v_deleted int := 0;
begin
  with expired as (
    select ctid
    from public.moderation_cache
    where expires_at < now()
    order by expires_at asc
    limit greatest(1, least(coalesce(p_batch_limit, 1000), 10000))
    for update skip locked
  )
  delete from public.moderation_cache c
  using expired e
  where c.ctid = e.ctid;

  get diagnostics v_deleted = row_count;
  return v_deleted;
end;
$$;

revoke all on function public.prune_expired_moderation_cache(int)
  from public, anon, authenticated;
grant execute on function public.prune_expired_moderation_cache(int)
  to service_role;
