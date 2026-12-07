create or replace function public.consume_ai_quota(
  p_user_id uuid,
  p_limit integer default 10000
)
returns table(allowed boolean, used integer, remaining integer)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_limit integer := least(10000, greatest(1, coalesce(p_limit, 10000)));
  v_date date := (now() at time zone 'Asia/Tokyo')::date;
  v_used integer;
begin
  if p_user_id is null then
    raise exception 'user id is required';
  end if;

  insert into public.ai_usage(user_id, usage_date, request_count, updated_at)
  values (p_user_id, v_date, 1, now())
  on conflict (user_id, usage_date) do update
    set request_count = public.ai_usage.request_count + 1,
        updated_at = now()
    where public.ai_usage.request_count < v_limit
  returning request_count into v_used;

  if v_used is null then
    select request_count
      into v_used
    from public.ai_usage
    where user_id = p_user_id
      and usage_date = v_date;

    return query select false, coalesce(v_used, v_limit), 0;
    return;
  end if;

  return query select true, v_used, greatest(0, v_limit - v_used);
end;
$$;

revoke all on function public.consume_ai_quota(uuid, integer)
  from public, anon, authenticated;
grant execute on function public.consume_ai_quota(uuid, integer)
  to service_role;
