-- CULMIO completion: personal sync, support inbox, Web Push subscriptions.
-- All user-owned rows cascade-delete with the auth account.

create table if not exists public.personal_data_snapshots (
  user_id uuid primary key references auth.users(id) on delete cascade,
  data jsonb not null default '{}'::jsonb,
  schema_version integer not null default 3 check (schema_version between 1 and 100),
  client_updated_at timestamptz not null default now(),
  version bigint not null default 1 check (version > 0),
  updated_at timestamptz not null default now(),
  check (jsonb_typeof(data) = 'object'),
  check (octet_length(data::text) <= 4500000)
);

alter table public.personal_data_snapshots enable row level security;
revoke all on table public.personal_data_snapshots from public, anon, authenticated;
grant select, insert, update, delete on table public.personal_data_snapshots to authenticated;
grant select, insert, update, delete on table public.personal_data_snapshots to service_role;

drop policy if exists personal_data_snapshots_select_own on public.personal_data_snapshots;
create policy personal_data_snapshots_select_own
  on public.personal_data_snapshots for select to authenticated
  using (user_id = auth.uid());
drop policy if exists personal_data_snapshots_insert_own on public.personal_data_snapshots;
create policy personal_data_snapshots_insert_own
  on public.personal_data_snapshots for insert to authenticated
  with check (user_id = auth.uid());
drop policy if exists personal_data_snapshots_update_own on public.personal_data_snapshots;
create policy personal_data_snapshots_update_own
  on public.personal_data_snapshots for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
drop policy if exists personal_data_snapshots_delete_own on public.personal_data_snapshots;
create policy personal_data_snapshots_delete_own
  on public.personal_data_snapshots for delete to authenticated
  using (user_id = auth.uid());

create or replace function public.save_personal_snapshot(
  p_data jsonb,
  p_schema_version integer,
  p_client_updated_at timestamptz,
  p_expected_version bigint default null
)
returns table(version bigint, updated_at timestamptz, client_updated_at timestamptz)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_user_id uuid := auth.uid();
  v_row public.personal_data_snapshots%rowtype;
begin
  if v_user_id is null then raise exception 'ログインが必要です'; end if;
  if p_data is null or jsonb_typeof(p_data) <> 'object' then
    raise exception '個人データの形式が正しくありません';
  end if;
  if octet_length(p_data::text) > 4500000 then
    raise exception '個人データが大きすぎます';
  end if;
  if p_data ?| array['access_token','refresh_token','password','groupConfig','api_key','apikey','secret_key'] then
    raise exception '認証情報は保存できません';
  end if;

  select * into v_row
    from public.personal_data_snapshots
   where user_id = v_user_id
   for update;

  if not found then
    if p_expected_version is not null and p_expected_version <> 0 then
      raise exception 'personal snapshot conflict' using errcode = '40001';
    end if;
    insert into public.personal_data_snapshots(
      user_id, data, schema_version, client_updated_at, version, updated_at
    ) values (
      v_user_id, p_data, least(100, greatest(1, coalesce(p_schema_version, 3))),
      coalesce(p_client_updated_at, now()), 1, now()
    ) returning * into v_row;
  else
    if p_expected_version is null or p_expected_version <> v_row.version then
      raise exception 'personal snapshot conflict' using errcode = '40001';
    end if;
    update public.personal_data_snapshots
       set data = p_data,
           schema_version = least(100, greatest(1, coalesce(p_schema_version, 3))),
           client_updated_at = coalesce(p_client_updated_at, now()),
           version = v_row.version + 1,
           updated_at = now()
     where user_id = v_user_id
     returning * into v_row;
  end if;

  return query select v_row.version, v_row.updated_at, v_row.client_updated_at;
end;
$$;

revoke all on function public.save_personal_snapshot(jsonb, integer, timestamptz, bigint)
  from public, anon;
grant execute on function public.save_personal_snapshot(jsonb, integer, timestamptz, bigint)
  to authenticated;

create table if not exists public.support_messages (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  kind text not null check (kind in ('お問い合わせ','不具合報告','要望')),
  body text not null check (char_length(body) between 1 and 2000),
  app_version text not null default '' check (char_length(app_version) <= 40),
  app_build text not null default '' check (char_length(app_build) <= 80),
  status text not null default 'new' check (status in ('new','read','closed')),
  created_at timestamptz not null default now()
);
create index if not exists support_messages_user_created_idx
  on public.support_messages(user_id, created_at desc);

alter table public.support_messages enable row level security;
revoke all on table public.support_messages from public, anon, authenticated;
grant select, insert on table public.support_messages to authenticated;
grant select, insert, update, delete on table public.support_messages to service_role;

drop policy if exists support_messages_select_own on public.support_messages;
create policy support_messages_select_own
  on public.support_messages for select to authenticated
  using (user_id = auth.uid());
drop policy if exists support_messages_insert_own on public.support_messages;
create policy support_messages_insert_own
  on public.support_messages for insert to authenticated
  with check (user_id = auth.uid() and status = 'new');

create or replace function public.enforce_support_message_limit()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if (
    select count(*) from public.support_messages
     where user_id = new.user_id
       and created_at >= now() - interval '1 day'
  ) >= 5 then
    raise exception 'お問い合わせは1日5件までです';
  end if;
  return new;
end;
$$;
revoke all on function public.enforce_support_message_limit() from public, anon, authenticated;
drop trigger if exists support_messages_limit on public.support_messages;
create trigger support_messages_limit
  before insert on public.support_messages
  for each row execute function public.enforce_support_message_limit();

create table if not exists public.push_subscriptions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  endpoint text not null check (char_length(endpoint) between 20 and 2048),
  p256dh text not null check (char_length(p256dh) between 20 and 512),
  auth text not null check (char_length(auth) between 10 and 512),
  user_agent text not null default '' check (char_length(user_agent) <= 300),
  enabled boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(user_id, endpoint)
);
create index if not exists push_subscriptions_user_idx
  on public.push_subscriptions(user_id) where enabled;

alter table public.push_subscriptions enable row level security;
revoke all on table public.push_subscriptions from public, anon, authenticated;
grant select, insert, update, delete on table public.push_subscriptions to authenticated;
grant select, insert, update, delete on table public.push_subscriptions to service_role;

drop policy if exists push_subscriptions_select_own on public.push_subscriptions;
create policy push_subscriptions_select_own
  on public.push_subscriptions for select to authenticated
  using (user_id = auth.uid());
drop policy if exists push_subscriptions_insert_own on public.push_subscriptions;
create policy push_subscriptions_insert_own
  on public.push_subscriptions for insert to authenticated
  with check (user_id = auth.uid());
drop policy if exists push_subscriptions_update_own on public.push_subscriptions;
create policy push_subscriptions_update_own
  on public.push_subscriptions for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
drop policy if exists push_subscriptions_delete_own on public.push_subscriptions;
create policy push_subscriptions_delete_own
  on public.push_subscriptions for delete to authenticated
  using (user_id = auth.uid());

create table if not exists public.push_deliveries (
  subscription_id uuid not null references public.push_subscriptions(id) on delete cascade,
  dedupe_key text not null check (char_length(dedupe_key) between 1 and 200),
  sent_at timestamptz not null default now(),
  primary key (subscription_id, dedupe_key)
);
alter table public.push_deliveries enable row level security;
revoke all on table public.push_deliveries from public, anon, authenticated;
grant select, insert, delete on table public.push_deliveries to service_role;
