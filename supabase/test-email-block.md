# Block test@example.com in BookFort Auth

The Before User Created hook rejects only this exact email, ignoring case and
surrounding spaces. It leaves the reviewer login demo@bookfort.app and ordinary
OTP requests unchanged. It does not replace SMTP delivery or filter every
outgoing email.

## Hosted rollout

1. Review and apply `20261215121056_block_test_example_otp.sql` through the
   normal migration process. The local config does not enable a hosted hook.
2. In BookFort → Authentication → Hooks, select **Before User Created**,
   choose Postgres, then `public.bookfort_before_user_created`. If there is
   already a hook, combine the checks before changing the configuration.
3. Verify the enabled hook on a disposable environment with local mail capture.
   A fresh OTP request for test@example.com should return the validation error
   with no new user or email. Run `tests/test_email_block.sql` in a disposable
   migrated database to test matching and role grants.
4. **Existing unconfirmed account** — Supabase skips this hook when a user
   already exists. Check the exact address in Authentication → Users, confirm
   it has never signed in, is unverified, and has no linked parent, child,
   storage or other application data. If approved, retire only that placeholder
   using Supabase Auth user management after the hook is active. Deleting an
   Auth user can cascade to application data. Stop if any checks fail. The
   migration deliberately does not delete or modify any accounts.
5. Check Auth and Zoho logs on the next request. Keep the real reviewer login
   enabled. Do not send an OTP to the placeholder to test production.

To roll back the filter, disable the hosted hook before removing the SQL
function. This does not restore a deleted user.

[Supabase hook documentation](https://supabase.com/docs/guides/auth/auth-hooks/before-user-created-hook)
and [signup behavior](https://github.com/supabase/auth/blob/v2.197.0/internal/api/signup.go#L166-L177).
