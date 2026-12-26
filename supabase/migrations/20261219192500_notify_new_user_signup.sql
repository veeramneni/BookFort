-- BookFort: Asynchronous new-user sign-up email alerts via Zoho CPaaS + pg_net.
--
-- Fires once per confirmed non-anonymous user in `auth.users`:
--   1. On INSERT when already confirmed (e.g., Sign in with Apple).
--   2. On UPDATE when `email_confirmed_at` / `phone_confirmed_at` first becomes
--      non-null (e.g., Email OTP verification), ignoring unconfirmed/abandoned
--      OTP requests and subsequent logins/token refreshes.
--
-- Uses existing Supabase Vault secrets:
--   - `zoho_cpaas_api_key`       (required)
--   - `signup_alert_email`       (optional override; comma-separated addresses)
--   - `maintenance_alert_email`  (fallback when `signup_alert_email` is unset)
--
-- Dispatches via `pg_net` (non-blocking) and swallows dispatch errors so a
-- notification failure can never block or roll back user sign-up.

create extension if not exists pg_net;

create or replace function public.notify_new_user_signup()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_zoho_cpaas_api_key text;
  v_alert_email_raw text;
  v_recipients jsonb := '[]'::jsonb;
  v_provider text;
  v_provider_html text;
  v_email text;
  v_email_html text;
  v_subject text;
  v_html_body text;
  v_signed_up_at timestamptz;
begin
  begin
    select
      max(case when name = 'zoho_cpaas_api_key' then nullif(btrim(decrypted_secret), '') end),
      coalesce(
        max(case when name = 'signup_alert_email' then nullif(btrim(decrypted_secret), '') end),
        max(case when name = 'maintenance_alert_email' then nullif(btrim(decrypted_secret), '') end)
      )
      into v_zoho_cpaas_api_key, v_alert_email_raw
      from vault.decrypted_secrets
     where name in ('zoho_cpaas_api_key', 'signup_alert_email', 'maintenance_alert_email');

    select coalesce(
      jsonb_agg(jsonb_build_object('email_address', jsonb_build_object('address', e))),
      '[]'::jsonb
    )
      into v_recipients
      from (
        select btrim(addr) as e
          from unnest(string_to_array(coalesce(v_alert_email_raw, ''), ',')) as addr
         where btrim(addr) <> ''
      ) s;

    if v_zoho_cpaas_api_key is null or jsonb_array_length(v_recipients) = 0 then
      raise warning
        '[signup-alert] User % confirmed but alert email skipped: missing Vault secret zoho_cpaas_api_key or signup_alert_email/maintenance_alert_email',
        new.id;
      return new;
    end if;

    v_provider := regexp_replace(
      coalesce(nullif(btrim(new.raw_app_meta_data ->> 'provider'), ''), 'email'),
      '[\r\n\t]+',
      ' ',
      'g'
    );
    v_email := coalesce(nullif(btrim(new.email), ''), '(not provided)');
    v_signed_up_at := coalesce(
      new.email_confirmed_at,
      new.phone_confirmed_at,
      new.created_at,
      now()
    );

    v_provider_html := replace(
      replace(
        replace(
          replace(replace(v_provider, '&', '&amp;'), '<', '&lt;'),
          '>', '&gt;'
        ),
        '"', '&quot;'
      ),
      '''', '&#39;'
    );
    v_email_html := replace(
      replace(
        replace(
          replace(replace(v_email, '&', '&amp;'), '<', '&lt;'),
          '>', '&gt;'
        ),
        '"', '&quot;'
      ),
      '''', '&#39;'
    );

    v_subject := '[BookFort] New user sign-up (' || v_provider || ')';
    v_html_body := format(
      '<p>A new user signed up for BookFort.</p>'
      '<ul>'
      '<li><strong>Email:</strong> %s</li>'
      '<li><strong>Provider:</strong> %s</li>'
      '<li><strong>User ID:</strong> %s</li>'
      '<li><strong>Confirmed:</strong> %s UTC</li>'
      '</ul>',
      v_email_html,
      v_provider_html,
      new.id::text,
      to_char(v_signed_up_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI:SS')
    );

    perform net.http_post(
      url := 'https://cpaas.zoho.com/v1.1/email',
      headers := jsonb_build_object(
        'Content-Type', 'application/json',
        'Accept', 'application/json',
        'Authorization', 'Zoho-enczapikey ' ||
          regexp_replace(v_zoho_cpaas_api_key, '^Zoho-enczapikey +', '')
      ),
      body := jsonb_build_object(
        'from', jsonb_build_object('address', 'alerts@bookfort.app', 'name', 'BookFort Sign-Ups'),
        'to', v_recipients,
        'subject', v_subject,
        'client_reference', 'signup-' || new.id::text,
        'htmlbody', v_html_body
      ),
      timeout_milliseconds := 10000
    );
  exception when others then
    raise warning
      '[signup-alert] Failed to queue sign-up email for user % (SQLSTATE %): %',
      new.id, sqlstate, sqlerrm;
  end;

  return new;
end;
$$;

revoke all on function public.notify_new_user_signup()
  from public, anon, authenticated;
grant execute on function public.notify_new_user_signup()
  to service_role;

drop trigger if exists trg_notify_new_user_signup_insert on auth.users;
create trigger trg_notify_new_user_signup_insert
  after insert on auth.users
  for each row
  when (
    not coalesce(new.is_anonymous, false)
    and coalesce(new.email_confirmed_at, new.phone_confirmed_at) is not null
  )
  execute function public.notify_new_user_signup();

drop trigger if exists trg_notify_new_user_signup_confirm on auth.users;
create trigger trg_notify_new_user_signup_confirm
  after update of email_confirmed_at, phone_confirmed_at on auth.users
  for each row
  when (
    not coalesce(new.is_anonymous, false)
    and coalesce(old.email_confirmed_at, old.phone_confirmed_at) is null
    and coalesce(new.email_confirmed_at, new.phone_confirmed_at) is not null
  )
  execute function public.notify_new_user_signup();
