-- BookFort: atomic monthly quota refund RPC for failed illustration persistence.
-- Review carefully, then apply manually (e.g., via `supabase db push` or SQL Editor).

create or replace function public.refund_usage_quota(
  p_parent_id uuid,
  p_cost int default 1
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  current_period text := to_char(now() at time zone 'utc', 'YYYY-MM');
begin
  if p_cost <= 0 then
    return;
  end if;

  update public.usage_quotas
     set images_used = greatest(0, images_used - p_cost)
   where parent_id = p_parent_id
     and period = current_period;
end;
$$;

revoke all on function public.refund_usage_quota(uuid, int) from public, anon, authenticated;
grant execute on function public.refund_usage_quota(uuid, int) to service_role;
