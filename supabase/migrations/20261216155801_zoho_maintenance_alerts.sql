-- BookFort Zoho CPaaS. Store the agent API key in zoho_cpaas_api_key
-- and the destination in maintenance_alert_email in Supabase Vault.
-- Existing cron schedules and maintenance authentication remain unchanged.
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
  v_zoho_cpaas_api_key text;
  v_alert_email_raw text;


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
          v_err := case when v_resp.timed_out then 'Zoho timeout'
                        else 'Zoho HTTP ' || coalesce(v_resp.status_code::text, 'network error') end;
        elsif v_run.alert_attempted_at > now() - interval '3 minutes' then
          continue;
        else
          v_err := 'Missing Zoho response';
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
          into v_zoho_cpaas_api_key
          from vault.decrypted_secrets
         where name = 'zoho_cpaas_api_key'
         limit 1;

        select nullif(btrim(decrypted_secret), '')
          into v_alert_email_raw
          from vault.decrypted_secrets
         where name = 'maintenance_alert_email'
         limit 1;

        select coalesce(jsonb_agg(jsonb_build_object('email_address', jsonb_build_object('address', e))), '[]'::jsonb)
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

      if v_zoho_cpaas_api_key is null or jsonb_array_length(v_recipients) = 0 then
        update public.maintenance_job_runs
           set alert_error = 'Missing zoho_cpaas_api_key or maintenance_alert_email'
         where id = v_run.id and alert_error is distinct from 'Missing zoho_cpaas_api_key or maintenance_alert_email';
        raise warning
          '[storage-maintenance] Run % failed but alert email could not be sent: missing Vault secret zoho_cpaas_api_key or maintenance_alert_email',
          v_run.id;
        continue;
      end if;

      v_subject :=
        '[BookFort] Daily storage maintenance failed (run #' || v_run.id::text || ')';

      -- Keep response bodies and error details in the restricted run log.
      v_email_text := format(
        '<p>Storage maintenance failed for run #%s at %s UTC.</p>'
        '<p>HTTP status: %s. See public.maintenance_job_runs in Supabase for details.</p>',
        v_run.id, to_char(v_run.started_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI:SS'),
        coalesce(v_http_status::text, 'unavailable')
      );

      begin
        v_alert_req_id := net.http_post(
          url := 'https://cpaas.zoho.com/v1.1/email',
          headers := jsonb_build_object(
            'Content-Type', 'application/json',
            'Accept', 'application/json',
            'Authorization', 'Zoho-enczapikey ' ||
              regexp_replace(v_zoho_cpaas_api_key, '^Zoho-enczapikey +', '')
          ),
          body := jsonb_build_object(
            'from', jsonb_build_object('address', 'alerts@bookfort.app', 'name', 'BookFort Maintenance'),
            'to', v_recipients,
            'subject', v_subject,
            'client_reference', 'maintenance-' || v_run.id::text,
            'htmlbody', v_email_text
          ),
          timeout_milliseconds := 15000
        );
      exception when others then
        update public.maintenance_job_runs
           set alert_attempts = alert_attempts + 1, alert_attempted_at = now(),
               alert_error = 'Zoho dispatch failed (SQLSTATE ' || sqlstate || ')'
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
