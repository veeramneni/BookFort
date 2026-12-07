-- Enable this function as Authentication > Hooks > Before User Created
-- after applying the migration. It does not run for existing accounts.
-- See supabase/test-email-block.md for the order of operations.
create function public.bookfort_before_user_created(event jsonb)
returns jsonb
language sql
immutable
security invoker
set search_path = ''
as $$
  select case
    when lower(btrim(event #>> '{user,email}')) = 'test@example.com' then
      '{"error":{"http_code":422,"message":"Please use an email address that can receive a sign-in code."}}'::jsonb
    else '{}'::jsonb
  end;
$$;

revoke execute on function public.bookfort_before_user_created(jsonb)
  from public, anon, authenticated, service_role;
grant usage on schema public to supabase_auth_admin;
grant execute on function public.bookfort_before_user_created(jsonb)
  to supabase_auth_admin;
