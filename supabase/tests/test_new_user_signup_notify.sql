-- Synthetic sign-up trigger tests. pg_net dispatches only on commit, so ALWAYS
-- roll back this transaction to avoid sending real emails or creating users.
begin;
do $$
declare
  v_otp_id uuid := '00000000-0000-4000-8000-000000000101';
  v_apple_id uuid := '00000000-0000-4000-8000-000000000102';
  v_anon_id uuid := '00000000-0000-4000-8000-000000000103';
  v_base_queue_id bigint;
  v_queued_count int;
  v_payload jsonb;
begin
  select coalesce(max(id), 0) into v_base_queue_id from net.http_request_queue;

  -- 1. Unconfirmed email OTP insert should NOT queue an alert email.
  insert into auth.users (
    instance_id, id, aud, role, email, raw_app_meta_data, created_at, updated_at, is_anonymous
  )
  values (
    '00000000-0000-0000-0000-000000000000',
    v_otp_id,
    'authenticated',
    'authenticated',
    'otp-test+tag<1>@example.com',
    '{"provider":"email","providers":["email"]}'::jsonb,
    now(),
    now(),
    false
  );

  -- Ordinary updates while unconfirmed should NOT queue an alert email.
  update auth.users
     set updated_at = now() + interval '5 seconds'
   where id = v_otp_id;

  select count(*) into v_queued_count
    from net.http_request_queue
   where id > v_base_queue_id;
  if v_queued_count <> 0 then
    raise exception 'Expected 0 queued emails for unconfirmed user, got %', v_queued_count;
  end if;

  -- 2. Confirming the OTP user should queue exactly 1 alert email.
  update auth.users
     set email_confirmed_at = now(),
         last_sign_in_at = now()
   where id = v_otp_id;

  -- Subsequent login / re-confirm updates should NOT queue another email.
  update auth.users
     set email_confirmed_at = now() + interval '1 minute',
         last_sign_in_at = now() + interval '1 minute'
   where id = v_otp_id;

  select count(*) into v_queued_count
    from net.http_request_queue
   where id > v_base_queue_id;
  if v_queued_count <> 1 then
    raise exception 'Expected 1 queued email after OTP confirmation, got %', v_queued_count;
  end if;

  select convert_from(body, 'UTF8')::jsonb into v_payload
    from net.http_request_queue
   where id > v_base_queue_id
   order by id desc
   limit 1;

  if v_payload ->> 'client_reference' is distinct from ('signup-' || v_otp_id::text) then
    raise exception 'Unexpected client_reference: %', v_payload ->> 'client_reference';
  end if;
  if position('&lt;1&gt;' in coalesce(v_payload ->> 'htmlbody', '')) = 0 then
    raise exception 'Expected HTML-escaped email in htmlbody: %', v_payload ->> 'htmlbody';
  end if;

  -- 3. Pre-confirmed Sign in with Apple insert should queue 1 email immediately.
  insert into auth.users (
    instance_id, id, aud, role, email, email_confirmed_at, last_sign_in_at,
    raw_app_meta_data, created_at, updated_at, is_anonymous
  )
  values (
    '00000000-0000-0000-0000-000000000000',
    v_apple_id,
    'authenticated',
    'authenticated',
    'apple-test@privaterelay.appleid.com',
    now(),
    now(),
    '{"provider":"apple","providers":["apple"]}'::jsonb,
    now(),
    now(),
    false
  );

  -- 4. Anonymous confirmed insert should NOT queue an alert email.
  insert into auth.users (
    instance_id, id, aud, role, email, email_confirmed_at,
    raw_app_meta_data, created_at, updated_at, is_anonymous
  )
  values (
    '00000000-0000-0000-0000-000000000000',
    v_anon_id,
    'authenticated',
    'authenticated',
    null,
    now(),
    '{"provider":"anonymous"}'::jsonb,
    now(),
    now(),
    true
  );

  select count(*) into v_queued_count
    from net.http_request_queue
   where id > v_base_queue_id;
  if v_queued_count <> 2 then
    raise exception 'Expected 2 total queued emails (OTP + Apple, not anon), got %', v_queued_count;
  end if;

  select convert_from(body, 'UTF8')::jsonb into v_payload
    from net.http_request_queue
   where id > v_base_queue_id
   order by id desc
   limit 1;
  if v_payload ->> 'subject' is distinct from '[BookFort] New user sign-up (apple)' then
    raise exception 'Unexpected Apple subject: %', v_payload ->> 'subject';
  end if;

  -- 5. Clients must not be able to execute the trigger function directly.
  if has_function_privilege('anon', 'public.notify_new_user_signup()', 'EXECUTE')
     or has_function_privilege('authenticated', 'public.notify_new_user_signup()', 'EXECUTE') then
    raise exception 'Clients should not have EXECUTE permission on notify_new_user_signup()';
  end if;
end;
$$;
rollback;
