-- Synthetic responses only. pg_net dispatches at commit, so always roll back.
begin;
do $$
begin
  insert into net._http_response (id, status_code, content, timed_out, created)
  values (-101, 200, '{}', false, now()), (-102, 403, '{}', false, now());

  insert into public.maintenance_job_runs
    (id, status, request_id, started_at, alert_request_id, alert_attempts, alert_attempted_at)
  overriding system value values
    (-101, 'dispatched', -101, now(), null, 0, null),
    (-102, 'failed', null, now(), -102, 3, now()),
    (-103, 'failed', null, now(), -101, 3, now()),
    (-104, 'dispatched', -104, now() - interval '25 hours', null, 0, null),
    (-105, 'dispatched', -105, now(), null, 0, null);

  perform public.check_storage_maintenance_runs();
  perform public.check_storage_maintenance_runs();
  if (select count(*) from public.maintenance_job_runs where
      (id = -101 and status = 'succeeded') or
      (id = -102 and alerted_at is null and alert_error = 'Zoho HTTP 403'
       and alert_attempts = 3 and alert_request_id is null) or
      (id = -103 and alerted_at is not null) or
      (id = -104 and status = 'failed' and alert_attempts <= 1) or
      (id = -105 and status = 'dispatched')) <> 5 then
    raise exception 'Maintenance response checks failed';
  end if;
end;
$$;
rollback;
