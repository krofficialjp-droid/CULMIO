-- CULMIO quality hardening migration
-- Adds atomic group shopping additions, member display-name RPC, profile
-- visibility enforcement, invite invalidation, immutable-column grants, and
-- bounded text/quantity constraints. Existing rows are not deleted.
-- Apply only to the CULMIO Supabase project, not NOVI or Craft.

-- ------------------------------------------------------------
-- Atomic group shopping additions
-- ------------------------------------------------------------

create or replace function public.add_group_shopping_items(
  p_group_id uuid,
  p_items jsonb
)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_item record;
  v_existing_id uuid;
  v_existing_quantity numeric;
  v_count integer := 0;
begin
  if auth.uid() is null then
    raise exception 'ログインが必要です';
  end if;

  if p_group_id is null or not public.is_group_member(p_group_id) then
    raise exception 'このグループのメンバーではありません';
  end if;

  if p_items is null
     or jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items) < 1
     or jsonb_array_length(p_items) > 500 then
    raise exception '買い物リストの内容が正しくありません';
  end if;

  if exists (
    select 1
    from jsonb_array_elements(p_items) as item(value)
    where jsonb_typeof(item.value) <> 'object'
       or nullif(trim(coalesce(item.value ->> 'ingredient_id', '')), '') is null
       or char_length(trim(item.value ->> 'ingredient_id')) > 80
       or nullif(trim(coalesce(item.value ->> 'ingredient_name', '')), '') is null
       or char_length(trim(item.value ->> 'ingredient_name')) > 80
       or coalesce(item.value ->> 'quantity', '') !~ '^[0-9]+(\.[0-9]+)?$'
       or (item.value ->> 'quantity')::numeric <= 0
       or (item.value ->> 'quantity')::numeric > 100000
  ) then
    raise exception '買い物リストの内容が正しくありません';
  end if;

  for v_item in
    select
      trim(item.value ->> 'ingredient_id') as ingredient_id,
      min(trim(item.value ->> 'ingredient_name')) as ingredient_name,
      sum((item.value ->> 'quantity')::numeric) as quantity
    from jsonb_array_elements(p_items) as item(value)
    group by trim(item.value ->> 'ingredient_id')
    order by trim(item.value ->> 'ingredient_id')
  loop
    if v_item.quantity > 500000 then
      raise exception '買い物リストの量が多すぎます';
    end if;

    perform pg_advisory_xact_lock(
      hashtextextended(p_group_id::text || ':' || v_item.ingredient_id, 0)
    );

    select id, coalesce(quantity, 0)
      into v_existing_id, v_existing_quantity
    from public.shopping_items
    where group_id = p_group_id
      and ingredient_id = v_item.ingredient_id
    order by created_at asc, id asc
    limit 1
    for update;

    if v_existing_id is not null then
      if v_existing_quantity + v_item.quantity > 1000000 then
        raise exception '買い物リストの量が多すぎます';
      end if;

      update public.shopping_items
         set ingredient_name = v_item.ingredient_name,
             quantity = v_existing_quantity + v_item.quantity,
             unit = 'g',
             checked = false,
             updated_by = auth.uid()
       where id = v_existing_id;
    else
      insert into public.shopping_items (
        group_id,
        ingredient_id,
        ingredient_name,
        quantity,
        unit,
        checked,
        created_by,
        updated_by
      ) values (
        p_group_id,
        v_item.ingredient_id,
        v_item.ingredient_name,
        v_item.quantity,
        'g',
        false,
        auth.uid(),
        auth.uid()
      );
    end if;

    v_count := v_count + 1;
    v_existing_id := null;
    v_existing_quantity := null;
  end loop;

  return v_count;
end;
$$;

revoke all on function public.add_group_shopping_items(uuid, jsonb)
  from public, anon;
grant execute on function public.add_group_shopping_items(uuid, jsonb)
  to authenticated;

-- ------------------------------------------------------------
-- Group member display names without exposing full profiles
-- ------------------------------------------------------------

create or replace function public.get_group_member_profiles(p_group_id uuid)
returns table (
  user_id uuid,
  role text,
  joined_at timestamptz,
  display_name text
)
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if auth.uid() is null then
    raise exception 'ログインが必要です';
  end if;

  if p_group_id is null or not public.is_group_member(p_group_id) then
    raise exception 'このグループのメンバーではありません';
  end if;

  return query
  select
    gm.user_id,
    gm.role,
    gm.joined_at,
    coalesce(nullif(trim(p.display_name), ''), 'メンバー') as display_name
  from public.group_members gm
  left join public.profiles p on p.id = gm.user_id
  where gm.group_id = p_group_id
  order by gm.joined_at asc, gm.user_id asc;
end;
$$;

revoke all on function public.get_group_member_profiles(uuid)
  from public, anon;
grant execute on function public.get_group_member_profiles(uuid)
  to authenticated;

-- ------------------------------------------------------------
-- Profile visibility
-- private: self only; group: shared-group members; public: authenticated.
-- Member lists use get_group_member_profiles for display names only.
-- ------------------------------------------------------------

drop policy if exists profiles_select_self_or_group on public.profiles;
create policy profiles_select_self_or_group on public.profiles
for select to authenticated
using (
  id = auth.uid()
  or profile_visibility = 'public'
  or (
    profile_visibility = 'group'
    and public.shares_group_with(id)
  )
);

-- ------------------------------------------------------------
-- Invite lifecycle
-- ------------------------------------------------------------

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

  if not found then
    raise exception 'この招待は使えません';
  end if;

  select name
    into v_group_name
  from public.groups
  where id = v_invite.group_id;

  -- An existing member does not consume another use, even if the code has
  -- since expired, been revoked, or reached its limit.
  if public.is_group_member(v_invite.group_id) then
    return query select v_invite.group_id, v_group_name;
    return;
  end if;

  if v_invite.revoked_at is not null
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

  return query select v_invite.group_id, v_group_name;
end;
$$;

revoke all on function public.join_group_by_invite(text, text)
  from public, anon;
grant execute on function public.join_group_by_invite(text, text)
  to authenticated;

create or replace function public.revoke_invites_on_member_delete()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  update public.group_invites
     set revoked_at = coalesce(revoked_at, now())
   where group_id = old.group_id
     and created_by = old.user_id
     and revoked_at is null;
  return old;
end;
$$;

drop trigger if exists group_members_revoke_invites_on_delete
  on public.group_members;
create trigger group_members_revoke_invites_on_delete
after delete on public.group_members
for each row execute function public.revoke_invites_on_member_delete();

create or replace function public.revoke_invites_on_group_owner_change()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.created_by is distinct from old.created_by then
    update public.group_invites
       set revoked_at = coalesce(revoked_at, now())
     where group_id = old.id
       and revoked_at is null;
  end if;
  return new;
end;
$$;

drop trigger if exists groups_revoke_invites_on_owner_change
  on public.groups;
create trigger groups_revoke_invites_on_owner_change
after update of created_by on public.groups
for each row execute function public.revoke_invites_on_group_owner_change();

-- ------------------------------------------------------------
-- Recipe review update visibility
-- ------------------------------------------------------------

drop policy if exists recipe_reviews_update_own on public.recipe_reviews;
create policy recipe_reviews_update_own on public.recipe_reviews
for update to authenticated
using (user_id = auth.uid())
with check (
  user_id = auth.uid()
  and (
    user_recipe_id is null
    or exists (
      select 1
      from public.user_recipes ur
      where ur.id = recipe_reviews.user_recipe_id
        and (
          ur.visibility = 'public'
          or ur.owner_id = auth.uid()
          or (
            ur.visibility = 'group'
            and ur.group_id is not null
            and public.is_group_member(ur.group_id)
          )
        )
    )
  )
);

-- ------------------------------------------------------------
-- Column grants: immutable and secret-bearing columns are not directly
-- writable/readable by authenticated clients. Security-definer RPCs used for
-- account deletion and shopping additions retain their server-side access.
-- ------------------------------------------------------------

revoke select, insert, update on public.profiles from authenticated;
grant select (
  id, display_name, bio, avatar_url, profile_visibility, created_at, updated_at
) on public.profiles to authenticated;
grant insert (
  id, display_name, bio, avatar_url, profile_visibility
) on public.profiles to authenticated;
grant update (
  display_name, bio, avatar_url, profile_visibility
) on public.profiles to authenticated;

revoke select, update on public.groups from authenticated;
grant select (
  id, name, created_by, created_at, updated_at
) on public.groups to authenticated;
grant update (name) on public.groups to authenticated;

revoke select on public.group_invites from authenticated;
grant select (
  id, group_id, created_by, expires_at, revoked_at, max_uses, use_count,
  created_at
) on public.group_invites to authenticated;

revoke select, insert, update on public.menu_items from authenticated;
grant select (
  id, group_id, menu_date, meal_slot, recipe_id, dish_name, servings,
  requested, memo, created_by, updated_by, created_at, updated_at, version
) on public.menu_items to authenticated;
grant insert (
  id, group_id, menu_date, meal_slot, recipe_id, dish_name, servings,
  requested, memo, created_by, updated_by
) on public.menu_items to authenticated;
grant update (
  menu_date, meal_slot, recipe_id, dish_name, servings, requested, memo,
  updated_by
) on public.menu_items to authenticated;

revoke select, insert, update on public.shopping_items from authenticated;
grant select (
  id, group_id, ingredient_id, ingredient_name, quantity, unit, checked,
  created_by, updated_by, created_at, updated_at, version
) on public.shopping_items to authenticated;
grant insert (
  id, group_id, ingredient_id, ingredient_name, quantity, unit, checked,
  created_by, updated_by
) on public.shopping_items to authenticated;
grant update (
  ingredient_id, ingredient_name, quantity, unit, checked, updated_by
) on public.shopping_items to authenticated;

revoke select, insert, update on public.user_recipes from authenticated;
grant select (
  id, owner_id, group_id, name, genre, servings, ingredients_text, steps_text,
  visibility, created_at, updated_at, version
) on public.user_recipes to authenticated;
grant insert (
  id, owner_id, group_id, name, genre, servings, ingredients_text, steps_text,
  visibility
) on public.user_recipes to authenticated;
grant update (
  group_id, name, genre, servings, ingredients_text, steps_text, visibility
) on public.user_recipes to authenticated;

revoke select, insert, update on public.recipe_reviews from authenticated;
grant select (
  id, user_id, recipe_id, user_recipe_id, recipe_name, stars, comment,
  created_at
) on public.recipe_reviews to authenticated;
grant insert (
  id, user_id, recipe_id, user_recipe_id, recipe_name, stars, comment
) on public.recipe_reviews to authenticated;
grant update (
  recipe_name, stars, comment
) on public.recipe_reviews to authenticated;

-- ------------------------------------------------------------
-- Bounded fields. NOT VALID preserves any existing violating rows while
-- enforcing the limits for new and updated rows.
-- ------------------------------------------------------------

do $$
declare
  v_constraint record;
begin
  for v_constraint in
    select *
    from (values
      ('profiles', 'profiles_bio_length_check',
       'char_length(bio) <= 300'),
      ('profiles', 'profiles_avatar_url_length_check',
       'avatar_url is null or char_length(avatar_url) <= 2048'),
      ('menu_items', 'menu_items_recipe_id_length_check',
       'recipe_id is null or char_length(recipe_id) <= 80'),
      ('shopping_items', 'shopping_items_ingredient_id_length_check',
       'ingredient_id is null or char_length(ingredient_id) <= 80'),
      ('shopping_items', 'shopping_items_quantity_upper_check',
       'quantity is null or quantity <= 1000000'),
      ('favorite_recipes', 'favorite_recipes_recipe_id_length_check',
       'char_length(recipe_id) between 1 and 80'),
      ('user_recipes', 'user_recipes_genre_length_check',
       'char_length(genre) between 1 and 30'),
      ('user_recipes', 'user_recipes_ingredients_text_length_check',
       'char_length(ingredients_text) <= 2000'),
      ('user_recipes', 'user_recipes_steps_text_length_check',
       'char_length(steps_text) <= 5000'),
      ('cooking_history', 'cooking_history_recipe_id_length_check',
       'recipe_id is null or char_length(recipe_id) <= 80'),
      ('cooking_history', 'cooking_history_recipe_name_length_check',
       'char_length(trim(recipe_name)) between 1 and 100'),
      ('recipe_reviews', 'recipe_reviews_recipe_id_length_check',
       'recipe_id is null or char_length(recipe_id) <= 80'),
      ('recipe_reviews', 'recipe_reviews_recipe_name_length_check',
       'char_length(trim(recipe_name)) between 1 and 100'),
      ('notifications', 'notifications_kind_length_check',
       'char_length(kind) between 1 and 50'),
      ('notifications', 'notifications_title_length_check',
       'char_length(title) between 1 and 200'),
      ('notifications', 'notifications_body_length_check',
       'char_length(body) <= 1000')
    ) as constraints(table_name, constraint_name, check_sql)
  loop
    if not exists (
      select 1
      from pg_constraint
      where conname = v_constraint.constraint_name
        and conrelid = ('public.' || v_constraint.table_name)::regclass
    ) then
      execute format(
        'alter table public.%I add constraint %I check (%s) not valid',
        v_constraint.table_name,
        v_constraint.constraint_name,
        v_constraint.check_sql
      );
    end if;
  end loop;
end;
$$;
