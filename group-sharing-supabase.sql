-- CULMIO グループ共有用 Supabase SQL
-- NOVIとは別の、新しいSupabaseプロジェクトで実行してください。
-- 既存データを消す文は入れていません。

begin;

-- ------------------------------------------------------------
-- テーブル
-- ------------------------------------------------------------

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null default 'メンバー'
    check (char_length(trim(display_name)) between 1 and 40),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.groups (
  id uuid primary key default gen_random_uuid(),
  name text not null
    check (char_length(trim(name)) between 1 and 60),
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.group_members (
  group_id uuid not null references public.groups(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null default 'member'
    check (role in ('owner', 'member')),
  joined_at timestamptz not null default now(),
  primary key (group_id, user_id)
);

create table if not exists public.group_invites (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.groups(id) on delete cascade,
  code_hash text not null unique
    check (char_length(code_hash) = 64),
  created_by uuid not null references auth.users(id) on delete cascade,
  expires_at timestamptz not null,
  revoked_at timestamptz,
  max_uses integer
    check (max_uses is null or max_uses between 1 and 1000),
  use_count integer not null default 0
    check (use_count >= 0),
  created_at timestamptz not null default now(),
  check (max_uses is null or use_count <= max_uses)
);

create table if not exists public.menu_items (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.groups(id) on delete cascade,
  menu_date date not null,
  meal_slot text not null default 'dinner'
    check (meal_slot in ('breakfast', 'lunch', 'dinner')),
  recipe_id text,
  dish_name text not null
    check (char_length(trim(dish_name)) between 1 and 100),
  servings integer not null default 2
    check (servings between 1 and 100),
  requested boolean not null default false,
  memo text not null default ''
    check (char_length(memo) <= 500),
  created_by uuid not null references auth.users(id) on delete restrict,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.shopping_items (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.groups(id) on delete cascade,
  ingredient_id text,
  ingredient_name text not null
    check (char_length(trim(ingredient_name)) between 1 and 80),
  quantity numeric(12, 2)
    check (quantity is null or quantity >= 0),
  unit text not null default 'g'
    check (char_length(trim(unit)) between 1 and 20),
  checked boolean not null default false,
  created_by uuid not null references auth.users(id) on delete restrict,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists group_members_user_id_idx
  on public.group_members(user_id);

create index if not exists group_invites_group_id_idx
  on public.group_invites(group_id);

create index if not exists menu_items_group_date_idx
  on public.menu_items(group_id, menu_date, meal_slot);

create index if not exists shopping_items_group_checked_idx
  on public.shopping_items(group_id, checked, created_at);

-- すでにテーブルを作っていた場合にも、朝・昼・夜の区分、料理候補IDと材料IDを足す。
alter table public.menu_items
  add column if not exists meal_slot text not null default 'dinner';

alter table public.menu_items
  add column if not exists recipe_id text;

do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conname = 'menu_items_meal_slot_check'
      and conrelid = 'public.menu_items'::regclass
  ) then
    alter table public.menu_items
      add constraint menu_items_meal_slot_check
      check (meal_slot in ('breakfast', 'lunch', 'dinner'));
  end if;
end
$$;

alter table public.shopping_items
  add column if not exists ingredient_id text;

-- ------------------------------------------------------------
-- 共通処理
-- ------------------------------------------------------------

create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists profiles_set_updated_at on public.profiles;
create trigger profiles_set_updated_at
before update on public.profiles
for each row execute function public.set_updated_at();

drop trigger if exists groups_set_updated_at on public.groups;
create trigger groups_set_updated_at
before update on public.groups
for each row execute function public.set_updated_at();

drop trigger if exists menu_items_set_updated_at on public.menu_items;
create trigger menu_items_set_updated_at
before update on public.menu_items
for each row execute function public.set_updated_at();

drop trigger if exists shopping_items_set_updated_at on public.shopping_items;
create trigger shopping_items_set_updated_at
before update on public.shopping_items
for each row execute function public.set_updated_at();

-- RLS判定用。ログイン中の人が、そのグループのメンバーかどうか。
create or replace function public.is_group_member(p_group_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.group_members
    where group_id = p_group_id
      and user_id = auth.uid()
  );
$$;

create or replace function public.is_group_owner(p_group_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.group_members
    where group_id = p_group_id
      and user_id = auth.uid()
      and role = 'owner'
  );
$$;

-- 表示名を見てよい相手かどうか。
create or replace function public.shares_group_with(p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select p_user_id = auth.uid()
    or exists (
      select 1
      from public.group_members mine
      join public.group_members theirs
        on theirs.group_id = mine.group_id
      where mine.user_id = auth.uid()
        and theirs.user_id = p_user_id
    );
$$;

-- ------------------------------------------------------------
-- アプリから呼ぶ処理
-- ------------------------------------------------------------

-- ログイン後に表示名を保存する。
create or replace function public.ensure_profile(p_display_name text default null)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_name text := nullif(trim(coalesce(p_display_name, '')), '');
begin
  if auth.uid() is null then
    raise exception 'ログインが必要です';
  end if;

  insert into public.profiles(id, display_name)
  values (auth.uid(), coalesce(v_name, 'メンバー'))
  on conflict (id) do update
    set display_name = coalesce(v_name, public.profiles.display_name);

  return auth.uid();
end;
$$;

-- グループを作り、作った人を管理者として入れる。
create or replace function public.create_group(
  p_name text,
  p_display_name text default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_group_id uuid;
begin
  if auth.uid() is null then
    raise exception 'ログインが必要です';
  end if;

  if char_length(trim(coalesce(p_name, ''))) not between 1 and 60 then
    raise exception 'グループ名を入力してください';
  end if;

  perform public.ensure_profile(p_display_name);

  insert into public.groups(name, created_by)
  values (trim(p_name), auth.uid())
  returning id into v_group_id;

  insert into public.group_members(group_id, user_id, role)
  values (v_group_id, auth.uid(), 'owner');

  return v_group_id;
end;
$$;

-- 招待コードを作る。コードそのものは保存せず、ハッシュだけを保存する。
-- 戻り値のコードは、作った直後だけ画面に表示して相手へ渡す。
create or replace function public.create_group_invite(
  p_group_id uuid,
  p_expires_hours integer default 168,
  p_max_uses integer default null
)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  v_code text;
begin
  if auth.uid() is null then
    raise exception 'ログインが必要です';
  end if;

  if not public.is_group_member(p_group_id) then
    raise exception 'このグループのメンバーではありません';
  end if;

  if p_expires_hours not between 1 and 720 then
    raise exception '招待の期限が正しくありません';
  end if;

  if p_max_uses is not null and p_max_uses not between 1 and 1000 then
    raise exception '招待できる人数が正しくありません';
  end if;

  v_code :=
    replace(gen_random_uuid()::text, '-', '') ||
    substr(replace(gen_random_uuid()::text, '-', ''), 1, 16);

  insert into public.group_invites(
    group_id,
    code_hash,
    created_by,
    expires_at,
    max_uses
  )
  values (
    p_group_id,
    encode(sha256(convert_to(v_code, 'UTF8')), 'hex'),
    auth.uid(),
    now() + make_interval(hours => p_expires_hours),
    p_max_uses
  );

  return v_code;
end;
$$;

-- 招待コードで参加する。コードを知っているだけでは中身は読めず、
-- この処理を通ってメンバーになった人だけが中身を読める。
create or replace function public.join_group_by_invite(
  p_code text,
  p_display_name text default null
)
returns table(group_id uuid, group_name text)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_invite public.group_invites%rowtype;
  v_group_name text;
  v_inserted integer;
begin
  if auth.uid() is null then
    raise exception 'ログインが必要です';
  end if;

  if char_length(trim(coalesce(p_code, ''))) < 32 then
    raise exception '招待コードが正しくありません';
  end if;

  select *
  into v_invite
  from public.group_invites
  where code_hash = encode(
    sha256(convert_to(trim(p_code), 'UTF8')),
    'hex'
  )
  for update;

  if not found
     or v_invite.revoked_at is not null
     or v_invite.expires_at <= now()
     or (v_invite.max_uses is not null
         and v_invite.use_count >= v_invite.max_uses) then
    raise exception 'この招待は使えません';
  end if;

  perform public.ensure_profile(p_display_name);

  insert into public.group_members(group_id, user_id, role)
  values (v_invite.group_id, auth.uid(), 'member')
  on conflict (group_id, user_id) do nothing;

  get diagnostics v_inserted = row_count;

  if v_inserted > 0 then
    update public.group_invites
    set use_count = use_count + 1
    where id = v_invite.id;
  end if;

  select name
  into v_group_name
  from public.groups
  where id = v_invite.group_id;

  return query select v_invite.group_id, v_group_name;
end;
$$;

-- 招待を無効にする。作った本人か、グループ管理者だけができる。
create or replace function public.revoke_group_invite(p_invite_id uuid)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_updated integer;
begin
  if auth.uid() is null then
    raise exception 'ログインが必要です';
  end if;

  update public.group_invites
  set revoked_at = now()
  where id = p_invite_id
    and revoked_at is null
    and (
      created_by = auth.uid()
      or public.is_group_owner(group_id)
    );

  get diagnostics v_updated = row_count;
  return v_updated > 0;
end;
$$;

-- グループから抜ける。管理者は、グループを消すか管理者を移すまで抜けられない。
create or replace function public.leave_group(p_group_id uuid)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_deleted integer;
begin
  if auth.uid() is null then
    raise exception 'ログインが必要です';
  end if;

  if public.is_group_owner(p_group_id) then
    raise exception '管理者はこの方法では抜けられません';
  end if;

  delete from public.group_members
  where group_id = p_group_id
    and user_id = auth.uid();

  get diagnostics v_deleted = row_count;
  return v_deleted > 0;
end;
$$;

-- 管理者がメンバーを外す。
create or replace function public.remove_group_member(
  p_group_id uuid,
  p_user_id uuid
)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_deleted integer;
begin
  if auth.uid() is null then
    raise exception 'ログインが必要です';
  end if;

  if not public.is_group_owner(p_group_id) then
    raise exception '管理者だけがメンバーを外せます';
  end if;

  if p_user_id = auth.uid() then
    raise exception '自分は外せません';
  end if;

  delete from public.group_members
  where group_id = p_group_id
    and user_id = p_user_id
    and role <> 'owner';

  get diagnostics v_deleted = row_count;
  return v_deleted > 0;
end;
$$;

-- ------------------------------------------------------------
-- RLS
-- ------------------------------------------------------------

alter table public.profiles enable row level security;
alter table public.groups enable row level security;
alter table public.group_members enable row level security;
alter table public.group_invites enable row level security;
alter table public.menu_items enable row level security;
alter table public.shopping_items enable row level security;

drop policy if exists profiles_select_self_or_group on public.profiles;
create policy profiles_select_self_or_group
on public.profiles
for select
to authenticated
using (public.shares_group_with(id));

drop policy if exists profiles_insert_self on public.profiles;
create policy profiles_insert_self
on public.profiles
for insert
to authenticated
with check (id = auth.uid());

drop policy if exists profiles_update_self on public.profiles;
create policy profiles_update_self
on public.profiles
for update
to authenticated
using (id = auth.uid())
with check (id = auth.uid());

drop policy if exists groups_select_member on public.groups;
create policy groups_select_member
on public.groups
for select
to authenticated
using (public.is_group_member(id));

drop policy if exists groups_update_owner on public.groups;
create policy groups_update_owner
on public.groups
for update
to authenticated
using (public.is_group_owner(id))
with check (public.is_group_owner(id));

drop policy if exists groups_delete_owner on public.groups;
create policy groups_delete_owner
on public.groups
for delete
to authenticated
using (public.is_group_owner(id));

drop policy if exists group_members_select_member on public.group_members;
create policy group_members_select_member
on public.group_members
for select
to authenticated
using (public.is_group_member(group_id));

drop policy if exists group_invites_select_creator_or_owner on public.group_invites;
create policy group_invites_select_creator_or_owner
on public.group_invites
for select
to authenticated
using (
  created_by = auth.uid()
  or public.is_group_owner(group_id)
);

drop policy if exists menu_items_select_member on public.menu_items;
create policy menu_items_select_member
on public.menu_items
for select
to authenticated
using (public.is_group_member(group_id));

drop policy if exists menu_items_insert_member on public.menu_items;
create policy menu_items_insert_member
on public.menu_items
for insert
to authenticated
with check (
  public.is_group_member(group_id)
  and created_by = auth.uid()
);

drop policy if exists menu_items_update_member on public.menu_items;
create policy menu_items_update_member
on public.menu_items
for update
to authenticated
using (public.is_group_member(group_id))
with check (public.is_group_member(group_id));

drop policy if exists menu_items_delete_member on public.menu_items;
create policy menu_items_delete_member
on public.menu_items
for delete
to authenticated
using (public.is_group_member(group_id));

drop policy if exists shopping_items_select_member on public.shopping_items;
create policy shopping_items_select_member
on public.shopping_items
for select
to authenticated
using (public.is_group_member(group_id));

drop policy if exists shopping_items_insert_member on public.shopping_items;
create policy shopping_items_insert_member
on public.shopping_items
for insert
to authenticated
with check (
  public.is_group_member(group_id)
  and created_by = auth.uid()
);

drop policy if exists shopping_items_update_member on public.shopping_items;
create policy shopping_items_update_member
on public.shopping_items
for update
to authenticated
using (public.is_group_member(group_id))
with check (public.is_group_member(group_id));

drop policy if exists shopping_items_delete_member on public.shopping_items;
create policy shopping_items_delete_member
on public.shopping_items
for delete
to authenticated
using (public.is_group_member(group_id));

-- ------------------------------------------------------------
-- 個人記録（クライアント同期を有効化する時に使う）
-- ------------------------------------------------------------

alter table public.profiles
  add column if not exists bio text not null default '';
alter table public.profiles
  add column if not exists avatar_url text;
alter table public.profiles
  add column if not exists profile_visibility text not null default 'private';

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'profiles_profile_visibility_check'
      and conrelid = 'public.profiles'::regclass
  ) then
    alter table public.profiles
      add constraint profiles_profile_visibility_check
      check (profile_visibility in ('private', 'group', 'public'));
  end if;
end
$$;

create table if not exists public.user_preferences (
  user_id uuid primary key references auth.users(id) on delete cascade,
  allergies text[] not null default '{}',
  dislikes text[] not null default '{}',
  favorite_genres text[] not null default '{}',
  priority text not null default 'standard'
    check (priority in ('standard', 'save', 'quick', 'nutrition')),
  spice text not null default 'standard'
    check (spice in ('standard', 'mild', 'spicy')),
  taste text not null default 'standard'
    check (taste in ('standard', 'light', 'rich', 'sweet', 'sour')),
  theme text not null default 'light' check (theme in ('light', 'dark')),
  font_size text not null default 'standard'
    check (font_size in ('small', 'standard', 'large')),
  language text not null default 'ja' check (language in ('ja', 'en')),
  recipe_visibility text not null default 'private'
    check (recipe_visibility in ('private', 'group', 'public')),
  notifications_enabled boolean not null default true,
  updated_at timestamptz not null default now()
);

create table if not exists public.favorite_recipes (
  user_id uuid not null references auth.users(id) on delete cascade,
  recipe_id text not null,
  created_at timestamptz not null default now(),
  primary key (user_id, recipe_id)
);

create table if not exists public.user_recipes (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users(id) on delete cascade,
  group_id uuid references public.groups(id) on delete set null,
  name text not null check (char_length(trim(name)) between 1 and 100),
  genre text not null default '主菜',
  servings integer not null default 2 check (servings between 1 and 20),
  ingredients_text text not null default '',
  steps_text text not null default '',
  visibility text not null default 'private'
    check (visibility in ('private', 'group', 'public')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.cooking_history (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  recipe_id text,
  recipe_name text not null,
  cooked_at timestamptz not null default now()
);

create table if not exists public.recipe_reviews (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  recipe_id text,
  user_recipe_id uuid references public.user_recipes(id) on delete cascade,
  recipe_name text not null,
  stars integer not null check (stars between 1 and 5),
  comment text not null default '' check (char_length(comment) <= 300),
  created_at timestamptz not null default now()
);

create table if not exists public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  kind text not null,
  title text not null,
  body text not null default '',
  read_at timestamptz,
  created_at timestamptz not null default now()
);

alter table public.user_preferences enable row level security;
alter table public.favorite_recipes enable row level security;
alter table public.user_recipes enable row level security;
alter table public.cooking_history enable row level security;
alter table public.recipe_reviews enable row level security;
alter table public.notifications enable row level security;

drop policy if exists user_preferences_own on public.user_preferences;
create policy user_preferences_own on public.user_preferences
for all to authenticated
using (user_id = auth.uid()) with check (user_id = auth.uid());

drop policy if exists favorite_recipes_own on public.favorite_recipes;
create policy favorite_recipes_own on public.favorite_recipes
for all to authenticated
using (user_id = auth.uid()) with check (user_id = auth.uid());

drop policy if exists user_recipes_select_visible on public.user_recipes;
create policy user_recipes_select_visible on public.user_recipes
for select to authenticated
using (
  owner_id = auth.uid()
  or visibility = 'public'
  or (visibility = 'group' and group_id is not null and public.is_group_member(group_id))
);
drop policy if exists user_recipes_insert_own on public.user_recipes;
create policy user_recipes_insert_own on public.user_recipes
for insert to authenticated with check (owner_id = auth.uid());
drop policy if exists user_recipes_update_own on public.user_recipes;
create policy user_recipes_update_own on public.user_recipes
for update to authenticated
using (owner_id = auth.uid()) with check (owner_id = auth.uid());
drop policy if exists user_recipes_delete_own on public.user_recipes;
create policy user_recipes_delete_own on public.user_recipes
for delete to authenticated using (owner_id = auth.uid());

drop policy if exists cooking_history_own on public.cooking_history;
create policy cooking_history_own on public.cooking_history
for all to authenticated
using (user_id = auth.uid()) with check (user_id = auth.uid());

drop policy if exists recipe_reviews_select on public.recipe_reviews;
create policy recipe_reviews_select on public.recipe_reviews
for select to authenticated
using (
  user_id = auth.uid()
  or exists (
    select 1 from public.user_recipes ur
    where ur.id = recipe_reviews.user_recipe_id
      and (ur.visibility = 'public' or ur.owner_id = auth.uid())
  )
);
drop policy if exists recipe_reviews_insert_own on public.recipe_reviews;
create policy recipe_reviews_insert_own on public.recipe_reviews
for insert to authenticated with check (user_id = auth.uid());
drop policy if exists recipe_reviews_update_own on public.recipe_reviews;
create policy recipe_reviews_update_own on public.recipe_reviews
for update to authenticated
using (user_id = auth.uid()) with check (user_id = auth.uid());
drop policy if exists recipe_reviews_delete_own on public.recipe_reviews;
create policy recipe_reviews_delete_own on public.recipe_reviews
for delete to authenticated using (user_id = auth.uid());

drop policy if exists notifications_own on public.notifications;
create policy notifications_own on public.notifications
for all to authenticated
using (user_id = auth.uid()) with check (user_id = auth.uid());


-- ------------------------------------------------------------
-- 権限
-- ------------------------------------------------------------

revoke all on public.profiles from public, anon;
revoke all on public.groups from public, anon;
revoke all on public.group_members from public, anon;
revoke all on public.group_invites from public, anon;
revoke all on public.menu_items from public, anon;
revoke all on public.shopping_items from public, anon;
revoke all on public.user_preferences from public, anon;
revoke all on public.favorite_recipes from public, anon;
revoke all on public.user_recipes from public, anon;
revoke all on public.cooking_history from public, anon;
revoke all on public.recipe_reviews from public, anon;
revoke all on public.notifications from public, anon;

grant select, insert, update on public.profiles to authenticated;
grant select, update, delete on public.groups to authenticated;
grant select on public.group_members to authenticated;
grant select on public.group_invites to authenticated;
grant select, insert, update, delete on public.menu_items to authenticated;
grant select, insert, update, delete on public.shopping_items to authenticated;
grant select, insert, update, delete on public.user_preferences to authenticated;
grant select, insert, update, delete on public.favorite_recipes to authenticated;
grant select, insert, update, delete on public.user_recipes to authenticated;
grant select, insert, update, delete on public.cooking_history to authenticated;
grant select, insert, update, delete on public.recipe_reviews to authenticated;
grant select, insert, update, delete on public.notifications to authenticated;

revoke all on function public.is_group_member(uuid) from public, anon;
revoke all on function public.is_group_owner(uuid) from public, anon;
revoke all on function public.shares_group_with(uuid) from public, anon;
revoke all on function public.ensure_profile(text) from public, anon;
revoke all on function public.create_group(text, text) from public, anon;
revoke all on function public.create_group_invite(uuid, integer, integer)
  from public, anon;
revoke all on function public.join_group_by_invite(text, text)
  from public, anon;
revoke all on function public.revoke_group_invite(uuid) from public, anon;
revoke all on function public.leave_group(uuid) from public, anon;
revoke all on function public.remove_group_member(uuid, uuid)
  from public, anon;

grant execute on function public.is_group_member(uuid) to authenticated;
grant execute on function public.is_group_owner(uuid) to authenticated;
grant execute on function public.shares_group_with(uuid) to authenticated;
grant execute on function public.ensure_profile(text) to authenticated;
grant execute on function public.create_group(text, text) to authenticated;
grant execute on function public.create_group_invite(uuid, integer, integer)
  to authenticated;
grant execute on function public.join_group_by_invite(text, text)
  to authenticated;
grant execute on function public.revoke_group_invite(uuid) to authenticated;
grant execute on function public.leave_group(uuid) to authenticated;
grant execute on function public.remove_group_member(uuid, uuid)
  to authenticated;

-- ------------------------------------------------------------
-- リアルタイム更新
-- ------------------------------------------------------------

do $$
declare
  v_table text;
begin
  if exists (
    select 1 from pg_publication where pubname = 'supabase_realtime'
  ) then
    foreach v_table in array array[
      'groups',
      'group_members',
      'menu_items',
      'shopping_items'
    ]
    loop
      if not exists (
        select 1
        from pg_publication_tables
        where pubname = 'supabase_realtime'
          and schemaname = 'public'
          and tablename = v_table
      ) then
        execute format(
          'alter publication supabase_realtime add table public.%I',
          v_table
        );
      end if;
    end loop;
  end if;
end;
$$;

commit;
