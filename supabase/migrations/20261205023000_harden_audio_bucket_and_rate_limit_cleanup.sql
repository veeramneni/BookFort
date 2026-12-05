-- BookFort: Enforce Private Buckets, Deadlock-Safe Rate-Limit Pruning &
--           Durable Book Media Cleanup Queue
-- 1. Ensures `book-audio` and `book-images` are ALWAYS private (`public = false`)
--    with explicit size & MIME limits even if a bucket with that ID already existed.
-- 2. Uses `FOR UPDATE SKIP LOCKED` in rate-limit cleanup so concurrent requests
--    never deadlock, and exposes `prune_expired_ai_rate_limits(int)` for sweeps.
-- 3. Revokes direct client `DELETE` on `public.books` (forcing book deletion
--    through the `delete-book` Edge Function) and adds a durable, retryable
--    `public.storage_cleanup_jobs` queue populated atomically by a `BEFORE DELETE`
--    trigger on `public.books` so no deleted book ever orphans Storage media.
--
-- Review, then apply manually (e.g. `supabase db push` or Supabase SQL Editor).

-- ============================================================================
-- 1. ENFORCE PRIVATE SETTINGS ON `book-audio` AND `book-images` BUCKETS
-- ============================================================================

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'book-audio',
  'book-audio',
  false,
  10485760,
  array['audio/wav', 'audio/mpeg', 'audio/mp4']
)
on conflict (id) do update
  set public = false,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'book-images',
  'book-images',
  false,
  10485760,
  array['image/png', 'image/jpeg', 'image/webp']
)
on conflict (id) do update
  set public = false,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

-- ============================================================================
-- 2. DEADLOCK-SAFE EXPIRED RATE-LIMIT CLEANUP (`FOR UPDATE SKIP LOCKED`)
-- ============================================================================

create or replace function public.prune_expired_ai_rate_limits(
  p_batch_limit int default 500
)
returns int
language plpgsql
security definer
set search_path = public
as $$
declare
  v_deleted int := 0;
  v_limit int := greatest(1, least(coalesce(p_batch_limit, 500), 10000));
begin
  delete from public.ai_rate_limits
   where ctid in (
     select ctid
       from public.ai_rate_limits
      where expires_at <= now()
      order by expires_at asc
      limit v_limit
      for update skip locked
   );

  get diagnostics v_deleted = row_count;
  return v_deleted;
end;
$$;

revoke all on function public.prune_expired_ai_rate_limits(int)
  from public, anon, authenticated;
grant execute on function public.prune_expired_ai_rate_limits(int)
  to service_role;

-- Update `consume_ai_rate_limit` to prune expired buckets without lock
-- contention or deadlocks using `FOR UPDATE SKIP LOCKED`.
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

  -- Opportunistically prune a small non-blocking batch of globally expired
  -- rows via `ai_rate_limits_expires_at_idx`. `SKIP LOCKED` prevents any
  -- deadlock or wait with concurrent requests from other families.
  delete from public.ai_rate_limits
   where ctid in (
     select ctid
       from public.ai_rate_limits
      where expires_at <= v_now
      order by expires_at asc
      limit 50
      for update skip locked
   );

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

revoke all on function public.consume_ai_rate_limit(uuid, text, int, int)
  from public, anon, authenticated;
grant execute on function public.consume_ai_rate_limit(uuid, text, int, int)
  to service_role;

-- ============================================================================
-- 3. DURABLE BOOK STORAGE CLEANUP QUEUE & REVOKE DIRECT CLIENT BOOK DELETE
-- ============================================================================

create table if not exists public.storage_cleanup_jobs (
  id uuid primary key default gen_random_uuid(),
  book_id uuid not null,
  bucket text not null check (bucket in ('book-images', 'book-audio')),
  prefix text not null check (char_length(prefix) between 1 and 160),
  attempts int not null default 0 check (attempts >= 0),
  last_error text,
  next_retry_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  unique (bucket, prefix)
);

create index if not exists storage_cleanup_jobs_retry_idx
  on public.storage_cleanup_jobs (next_retry_at asc);

alter table public.storage_cleanup_jobs enable row level security;

-- Strictly server-owned: processed by `delete-book` and `storage-maintenance`.
revoke all on table public.storage_cleanup_jobs from public, anon, authenticated;
grant all on table public.storage_cleanup_jobs to service_role;

-- Atomically enqueue Storage cleanup jobs whenever a book is deleted (whether
-- via `delete-book`, cascade, or admin action) so media cleanup is durable
-- and retryable even if a Storage API call transiently fails.
create or replace function public.enqueue_book_storage_cleanup()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.storage_cleanup_jobs (book_id, bucket, prefix)
  values
    (old.id, 'book-images', 'books/' || old.id::text || '/pages'),
    (old.id, 'book-images', 'books/' || old.id::text || '/characters'),
    (old.id, 'book-audio',  'books/' || old.id::text || '/audio')
  on conflict (bucket, prefix) do update
    set next_retry_at = now(),
        last_error = null;
  return old;
end;
$$;

revoke all on function public.enqueue_book_storage_cleanup()
  from public, anon, authenticated;

drop trigger if exists trg_enqueue_book_storage_cleanup on public.books;
create trigger trg_enqueue_book_storage_cleanup
  before delete on public.books
  for each row execute function public.enqueue_book_storage_cleanup();

-- Force client book deletion through the `delete-book` Edge Function so
-- immediate Storage cleanup always runs alongside the durable trigger queue.
revoke delete on table public.books from authenticated;
