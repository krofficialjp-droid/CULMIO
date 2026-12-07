-- CULMIO PHASE G-14: AI usage global-control infrastructure (DESIGN ONLY).
--
-- This migration adds the tables/function needed for a future global cap,
-- but it does NOT change current behavior:
--   * The Edge Function still calls consume_ai_quota (per-user, default
--     limit 10000/day, unchanged by owner decision).
--   * consume_ai_quota_v2 is not wired into the Edge Function yet.
--   * The global limit value is intentionally NOT decided here: callers
--     pass p_global_limit, and NULL means "no global cap". No guessed
--     Gemini free-tier capacity is baked in.
-- Switching to v2 must be done atomically (do not mix v1/v2 counting:
-- v1 increments request_count only, v2 also tracks weighted/image counts).

alter table public.ai_usage
  add column if not exists weighted_count integer not null default 0
    check (weighted_count >= 0);
alter table public.ai_usage
  add column if not exists image_count integer not null default 0
    check (image_count >= 0);

create table if not exists public.ai_global_usage (
  usage_date date primary key,
  weighted_count integer not null default 0 check (weighted_count >= 0),
  request_count integer not null default 0 check (request_count >= 0),
  image_count integer not null default 0 check (image_count >= 0),
  updated_at timestamptz not null default now()
);

alter table public.ai_global_usage enable row level security;
revoke all on table public.ai_global_usage from public, anon, authenticated;
grant select, insert, update on table public.ai_global_usage to service_role;

-- Atomic per-user + global quota consumption.
-- Lock order is always global row first, then user row, so concurrent
-- requests cannot deadlock or overshoot either cap. The date boundary is
-- Asia/Tokyo, matching consume_ai_quota; a new date simply starts new
-- rows (old rows are kept for audit and can be pruned separately).
create or replace function public.consume_ai_quota_v2(
  p_user_id uuid,
  p_limit integer default 10000,
  p_weight integer default 1,
  p_global_limit integer default null,
  p_is_image boolean default false
)
returns table(
  allowed boolean,
  reason text,
  used integer,
  remaining integer,
  global_used integer,
  global_remaining integer
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_limit integer := least(10000, greatest(1, coalesce(p_limit, 10000)));
  v_weight integer := least(100, greatest(1, coalesce(p_weight, 1)));
  v_date date := (now() at time zone 'Asia/Tokyo')::date;
  v_user_weighted integer;
  v_global_weighted integer;
begin
  if p_user_id is null then
    raise exception 'user id is required';
  end if;
  if p_global_limit is not null and p_global_limit < 1 then
    raise exception 'global limit must be positive or null';
  end if;

  insert into public.ai_global_usage(usage_date)
  values (v_date)
  on conflict (usage_date) do nothing;
  select weighted_count into v_global_weighted
  from public.ai_global_usage
  where usage_date = v_date
  for update;

  insert into public.ai_usage(user_id, usage_date)
  values (p_user_id, v_date)
  on conflict (user_id, usage_date) do nothing;
  select weighted_count into v_user_weighted
  from public.ai_usage
  where user_id = p_user_id and usage_date = v_date
  for update;

  if v_user_weighted + v_weight > v_limit then
    return query select false, 'user_limit', v_user_weighted,
      greatest(0, v_limit - v_user_weighted), v_global_weighted,
      case when p_global_limit is null then null
           else greatest(0, p_global_limit - v_global_weighted) end;
    return;
  end if;
  if p_global_limit is not null
     and v_global_weighted + v_weight > p_global_limit then
    return query select false, 'global_limit', v_user_weighted,
      greatest(0, v_limit - v_user_weighted), v_global_weighted, 0;
    return;
  end if;

  update public.ai_usage
  set request_count = request_count + 1,
      weighted_count = weighted_count + v_weight,
      image_count = image_count + (case when p_is_image then 1 else 0 end),
      updated_at = now()
  where user_id = p_user_id and usage_date = v_date;

  update public.ai_global_usage
  set request_count = request_count + 1,
      weighted_count = weighted_count + v_weight,
      image_count = image_count + (case when p_is_image then 1 else 0 end),
      updated_at = now()
  where usage_date = v_date;

  return query select true, 'ok', v_user_weighted + v_weight,
    greatest(0, v_limit - v_user_weighted - v_weight),
    v_global_weighted + v_weight,
    case when p_global_limit is null then null
         else greatest(0, p_global_limit - v_global_weighted - v_weight) end;
end;
$$;

revoke all on function public.consume_ai_quota_v2(uuid, integer, integer, integer, boolean)
  from public, anon, authenticated;
grant execute on function public.consume_ai_quota_v2(uuid, integer, integer, integer, boolean)
  to service_role;
