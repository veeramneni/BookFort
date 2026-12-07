-- BookFort: Native Supabase Cron Scheduling & Resend Failure Alerts for
--           `storage-maintenance`
-- Replaces `.github/workflows/storage_maintenance.yml` with two `pg_cron` jobs:
--   1. `daily-storage-maintenance`       (03:30 UTC daily): invokes the
--      `storage-maintenance` Edge Function via `pg_net` and logs the run in
--      `public.maintenance_job_runs`.
--   2. `daily-storage-maintenance-alert` (every five minutes): inspects
--      `net._http_response` for pending runs and sends a failure email via
--      Resend (`https://api.resend.com/emails`) on any non-200 status, timeout,
--      missing response, or dispatch error.
--
-- Required Vault secrets (create once in Supabase SQL Editor after applying):
--   select vault.create_secret('https://<project-ref>.supabase.co', 'project_url');
--   select vault.create_secret('<MAINTENANCE_SECRET>', 'maintenance_secret');
--   select vault.create_secret('re_...', 'resend_api_key');
--   select vault.create_secret('you@example.com', 'maintenance_alert_email');
-- Optional Vault secret (defaults to 'BookFort Maintenance <onboarding@resend.dev>'):
--   select vault.create_secret('BookFort Alerts <alerts@yourdomain.com>', 'maintenance_alert_from');
--
-- Review, then apply manually (e.g. `supabase db push` or Supabase SQL Editor).

-- ============================================================================
-- 1. ENABLE REQUIRED EXTENSIONS (`pg_cron` & `pg_net`)
-- ============================================================================

create extension if not exists pg_cron;
create extension if not exists pg_net;

-- ============================================================================
-- 2. SERVER-OWNED MAINTENANCE RUN LOG TABLE
-- ============================================================================

create table if not exists public.maintenance_job_runs (
  id bigint generated always as identity primary key,
  job_name text not null default 'storage-maintenance',
  request_id bigint,
  status text not null default 'dispatched'
    check (status in ('dispatched', 'succeeded', 'failed')),
  http_status int,
  response_body text,
  error_message text,
  alert_request_id bigint,
  alert_attempts int not null default 0,
  alert_attempted_at timestamptz,
  alert_error text,
  alerted_at timestamptz, -- Resend accepted the email
  started_at timestamptz not null default now(),
  finished_at timestamptz
);

create index if not exists maintenance_job_runs_pending_idx
  on public.maintenance_job_runs (started_at desc)
  where alerted_at is null and status in ('dispatched', 'failed');

alter table public.maintenance_job_runs enable row level security;

-- Strictly server-owned: clients cannot read or modify maintenance history.
revoke all on table public.maintenance_job_runs from public, anon, authenticated;
grant all on table public.maintenance_job_runs to service_role;

-- ============================================================================
-- 3. DISPATCH FUNCTION: INVOKE `storage-maintenance` VIA `pg_net` + VAULT
-- ============================================================================

create or replace function public.invoke_storage_maintenance()
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_project_url text;
  v_maintenance_secret text;
  v_service_role_key text;
  v_headers jsonb;
  v_request_id bigint;
begin
  select nullif(btrim(decrypted_secret), '')
    into v_project_url
    from vault.decrypted_secrets
   where name = 'project_url'
   limit 1;

  select nullif(btrim(decrypted_secret), '')
    into v_maintenance_secret
    from vault.decrypted_secrets
   where name = 'maintenance_secret'
   limit 1;

  if v_maintenance_secret is null then
    select nullif(btrim(decrypted_secret), '')
      into v_service_role_key
      from vault.decrypted_secrets
     where name = 'supabase_service_role_key'
     limit 1;
  end if;

  if v_project_url is null then
    insert into public.maintenance_job_runs (
      job_name,
      status,
      error_message,
      finished_at
    )
    values (
      'storage-maintenance',
      'failed',
      'Missing required Vault secret: project_url',
      now()
    );
    return null;
  end if;

  if v_maintenance_secret is not null then
    v_headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-maintenance-secret', v_maintenance_secret
    );
  elsif v_service_role_key is not null then
    v_headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'Authorization', 'Bearer ' || v_service_role_key
    );
  else
    insert into public.maintenance_job_runs (
      job_name,
      status,
      error_message,
      finished_at
    )
    values (
      'storage-maintenance',
      'failed',
      'Missing required Vault secret: set maintenance_secret (or supabase_service_role_key)',
      now()
    );
    return null;
  end if;

  v_request_id := net.http_post(
    url := rtrim(v_project_url, '/') || '/functions/v1/storage-maintenance',
    headers := v_headers,
    body := '{}'::jsonb,
    timeout_milliseconds := 120000
  );

  insert into public.maintenance_job_runs (job_name, request_id, status)
  values ('storage-maintenance', v_request_id, 'dispatched');

  return v_request_id;
exception when others then
  -- Avoid persisting exception details that could contain credentials.
  insert into public.maintenance_job_runs (status, error_message, finished_at)
  values ('failed', 'Maintenance dispatch failed (SQLSTATE ' || sqlstate || ')', now());
  return null;
end;
$$;

revoke all on function public.invoke_storage_maintenance()
  from public, anon, authenticated;
grant execute on function public.invoke_storage_maintenance()
  to service_role;

-- ============================================================================
-- 4. CHECK & ALERT FUNCTION: INSPECT `net._http_response` AND EMAIL VIA RESEND
-- ============================================================================

create or replace function public.check_storage_maintenance_runs()
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_run public.maintenance_job_runs%rowtype;
  v_resp record;
  v_should_alert boolean;
  v_http_status int;
  v_resp_body text;
  v_err text;
  v_finished_at timestamptz;
  v_secrets_loaded boolean := false;
  v_resend_api_key text;
  v_alert_email_raw text;
  v_alert_from text;
  v_project_url text;
  v_recipients jsonb := '[]'::jsonb;
  v_subject text;
  v_email_text text;
  v_alert_req_id bigint;
  v_alerts_sent int := 0;
begin
  delete from public.maintenance_job_runs
   where started_at < now() - interval '90 days';

  for v_run in
    select *
      from public.maintenance_job_runs
     where alerted_at is null
       and status in ('dispatched', 'failed')
       and (alert_attempts < 3 or alert_request_id is not null)
     order by id asc
     for update skip locked
  loop
    v_should_alert := false;
    v_http_status := v_run.http_status;
    v_resp_body := v_run.response_body;
    v_err := v_run.error_message;
    v_finished_at := v_run.finished_at;

    if v_run.status = 'failed' then
      v_should_alert := true;
      v_finished_at := coalesce(v_finished_at, now());
    elsif v_run.status = 'dispatched' then
      select
        r.status_code,
        r.content,
        r.timed_out,
        r.error_msg,
        r.created
        into v_resp
        from net._http_response r
       where r.id = v_run.request_id
       limit 1;

      if found then
        v_http_status := v_resp.status_code;
        v_resp_body := left(coalesce(v_resp.content, ''), 4000);
        v_finished_at := coalesce(v_resp.created, now());

        if v_resp.status_code = 200
           and not coalesce(v_resp.timed_out, false)
           and v_resp.error_msg is null then
          update public.maintenance_job_runs
             set status = 'succeeded',
                 http_status = v_http_status,
                 response_body = v_resp_body,
                 finished_at = v_finished_at
           where id = v_run.id;
          continue;
        end if;

        v_err := coalesce(
          nullif(btrim(v_resp.error_msg), ''),
          case
            when coalesce(v_resp.timed_out, false)
              then 'HTTP request timed out (120s limit)'
            else 'HTTP ' || coalesce(v_resp.status_code::text, 'unknown')
          end
        );

        update public.maintenance_job_runs
           set status = 'failed',
               http_status = v_http_status,
               response_body = v_resp_body,
               error_message = v_err,
               finished_at = v_finished_at
         where id = v_run.id;

        v_should_alert := true;
      else
        -- Give recently dispatched runs up to 3 minutes before declaring missing.
        if v_run.started_at > now() - interval '3 minutes' then
          continue;
        end if;

        v_err :=
          'No HTTP response recorded in net._http_response after 3+ minutes (request_id='
          || coalesce(v_run.request_id::text, 'null') || ')';
        v_finished_at := now();

        update public.maintenance_job_runs
           set status = 'failed',
               error_message = v_err,
               finished_at = v_finished_at
         where id = v_run.id;

        v_should_alert := true;
      end if;
    end if;

    if v_should_alert then
      -- pg_net only queues requests. Reconcile even the final attempt.
      if v_run.alert_request_id is not null then
        select status_code, timed_out, error_msg, created
          into v_resp from net._http_response
         where id = v_run.alert_request_id limit 1;

        if found then
          if v_resp.status_code between 200 and 299
             and not coalesce(v_resp.timed_out, false)
             and v_resp.error_msg is null then
            update public.maintenance_job_runs
               set alerted_at = coalesce(v_resp.created, now()), alert_error = null
             where id = v_run.id;
            v_alerts_sent := v_alerts_sent + 1;
            continue;
          end if;
          v_err := case when v_resp.timed_out then 'Resend timeout'
                        else 'Resend HTTP ' || coalesce(v_resp.status_code::text, 'network error') end;
        elsif v_run.alert_attempted_at > now() - interval '3 minutes' then
          continue;
        else
          v_err := 'Missing Resend response';
        end if;

        update public.maintenance_job_runs
           set alert_request_id = null, alert_error = v_err
         where id = v_run.id;
        v_err := v_run.error_message;
      end if;

      if v_run.alert_attempts >= 3
         or v_run.alert_attempted_at > now() - interval '5 minutes' then
        continue;
      end if;

      if not v_secrets_loaded then
        select nullif(btrim(decrypted_secret), '')
          into v_resend_api_key
          from vault.decrypted_secrets
         where name = 'resend_api_key'
         limit 1;

        select nullif(btrim(decrypted_secret), '')
          into v_alert_email_raw
          from vault.decrypted_secrets
         where name = 'maintenance_alert_email'
         limit 1;

        select nullif(btrim(decrypted_secret), '')
          into v_alert_from
          from vault.decrypted_secrets
         where name = 'maintenance_alert_from'
         limit 1;

        select nullif(btrim(decrypted_secret), '')
          into v_project_url
          from vault.decrypted_secrets
         where name = 'project_url'
         limit 1;

        select coalesce(jsonb_agg(e), '[]'::jsonb)
          into v_recipients
          from (
            select btrim(addr) as e
              from unnest(
                string_to_array(coalesce(v_alert_email_raw, ''), ',')
              ) as addr
             where btrim(addr) <> ''
          ) s;

        v_secrets_loaded := true;
      end if;

      if v_resend_api_key is null or jsonb_array_length(v_recipients) = 0 then
        update public.maintenance_job_runs
           set alert_error = 'Missing resend_api_key or maintenance_alert_email'
         where id = v_run.id and alert_error is distinct from 'Missing resend_api_key or maintenance_alert_email';
        raise warning
          '[storage-maintenance] Run % failed but alert email could not be sent: missing Vault secret resend_api_key or maintenance_alert_email',
          v_run.id;
        continue;
      end if;

      v_subject :=
        '[BookFort] Daily storage maintenance failed (run #' || v_run.id::text || ')';

      v_email_text :=
        'BookFort daily storage-maintenance job failed.' || E'\n\n'
        || 'Run ID:      ' || v_run.id::text || E'\n'
        || 'Started:     ' || to_char(v_run.started_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI:SS "UTC"') || E'\n'
        || 'Finished:    ' || to_char(v_finished_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI:SS "UTC"') || E'\n'
        || 'Project URL: ' || coalesce(v_project_url, '(not set)') || E'\n'
        || 'HTTP Status: ' || coalesce(v_http_status::text, 'n/a') || E'\n'
        || 'Error:       ' || coalesce(v_err, 'Unknown error') || E'\n\n'
        || 'Response body:' || E'\n'
        || coalesce(nullif(v_resp_body, ''), '(empty)') || E'\n\n'
        || 'Inspect details in Supabase SQL Editor:' || E'\n'
        || '  select * from public.maintenance_job_runs order by id desc limit 10;' || E'\n'
        || '  select * from net._http_response order by created desc limit 10;';

      begin
        v_alert_req_id := net.http_post(
          url := 'https://api.resend.com/emails',
          headers := jsonb_build_object(
            'Content-Type', 'application/json',
            'Idempotency-Key', 'storage-maintenance/' || v_run.id::text,
            'Authorization', 'Bearer ' || v_resend_api_key
          ),
          body := jsonb_build_object(
            'from', coalesce(v_alert_from, 'BookFort Maintenance <onboarding@resend.dev>'),
            'to', v_recipients,
            'subject', v_subject,
            'text', v_email_text
          ),
          timeout_milliseconds := 15000
        );
      exception when others then
        update public.maintenance_job_runs
           set alert_attempts = alert_attempts + 1, alert_attempted_at = now(),
               alert_error = 'Resend dispatch failed (SQLSTATE ' || sqlstate || ')'
         where id = v_run.id;
        continue;
      end;

      update public.maintenance_job_runs
         set alert_request_id = v_alert_req_id,
             alert_attempts = alert_attempts + 1,
             alert_attempted_at = now()
       where id = v_run.id;
    end if;
  end loop;

  return v_alerts_sent;
end;
$$;

revoke all on function public.check_storage_maintenance_runs()
  from public, anon, authenticated;
grant execute on function public.check_storage_maintenance_runs()
  to service_role;

-- ============================================================================
-- 5. SCHEDULE DAILY `pg_cron` JOBS (IDEMPOTENT)
-- ============================================================================

do $$
declare
  v_job_id bigint;
begin
  for v_job_id in
    select jobid
      from cron.job
     where jobname in (
       'daily-storage-maintenance',
       'daily-storage-maintenance-alert'
     )
  loop
    perform cron.unschedule(v_job_id);
  end loop;
end;
$$;

-- Run daily at 03:30 UTC.
select cron.schedule(
  'daily-storage-maintenance',
  '30 3 * * *',
  $$select public.invoke_storage_maintenance();$$
);

-- Poll both maintenance and Resend responses every five minutes.
select cron.schedule(
  'daily-storage-maintenance-alert',
  '*/5 * * * *',
  $$select public.check_storage_maintenance_runs();$$
);
