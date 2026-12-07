-- Run in a disposable database with BookFort migrations installed.
begin;
set local role supabase_auth_admin;
do $$
declare
  address text;
  result jsonb;
begin
  foreach address in array array['test@example.com', ' TEST@Example.COM '] loop
    result := public.bookfort_before_user_created(
      jsonb_build_object('user', jsonb_build_object('email', address)));
    if result #>> '{error,http_code}' is distinct from '422' then
      raise exception 'Expected rejection of placeholder';
    end if;
  end loop;

  foreach address in array array['demo@bookfort.app', 'test@example.com.org',
                                 'other@example.com', 'parent@bookfort.app', null] loop
    result := public.bookfort_before_user_created(
      jsonb_build_object('user', jsonb_build_object('email', address)));
    if result is distinct from '{}'::jsonb then
      raise exception 'Unexpected rejection of unrelated identity';
    end if;
  end loop;

  if has_function_privilege('anon', 'public.bookfort_before_user_created(jsonb)', 'EXECUTE')
     or has_function_privilege('authenticated', 'public.bookfort_before_user_created(jsonb)', 'EXECUTE') then
    raise exception 'Clients should not have EXECUTE permission';
  end if;
end;
$$;
rollback;
