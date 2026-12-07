-- CULMIO additional hardening migration
-- Safe to re-run on the existing CULMIO project.
-- Adds optimistic-concurrency versions, reasserts RLS/grants, and provides
-- a self-only account deletion RPC. Do not apply to NOVI or Craft.

-- ------------------------------------------------------------
-- Optimistic concurrency versions
-- ------------------------------------------------------------

alter table public.menu_items
  add column if not exists version bigint not null default 1;
alter table public.shopping_items
  add column if not exists version bigint not null default 1;
alter table public.user_recipes
  add column if not exists version bigint not null default 1;
alter table public.user_recipes
  add column if not exists group_id uuid references public.groups(id) on delete set null;
alter table public.user_recipes
  add column if not exists visibility text not null default 'private';

create or replace function public.bump_version_and_updated_at()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  new.version = coalesce(old.version, 1) + 1;
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists menu_items_bump_version on public.menu_items;
create trigger menu_items_bump_version
before update on public.menu_items
for each row execute function public.bump_version_and_updated_at();

drop trigger if exists shopping_items_bump_version on public.shopping_items;
create trigger shopping_items_bump_version
before update on public.shopping_items
for each row execute function public.bump_version_and_updated_at();

drop trigger if exists user_recipes_bump_version on public.user_recipes;
create trigger user_recipes_bump_version
before update on public.user_recipes
for each row execute function public.bump_version_and_updated_at();

create index if not exists menu_items_group_updated_idx
  on public.menu_items(group_id, updated_at, id);
create index if not exists shopping_items_group_updated_idx
  on public.shopping_items(group_id, updated_at, id);
create index if not exists user_recipes_visibility_updated_idx
  on public.user_recipes(visibility, updated_at desc, id);
create index if not exists user_recipes_group_visibility_idx
  on public.user_recipes(group_id, visibility, updated_at desc);

-- ------------------------------------------------------------
-- RLS and grants reassertion
-- ------------------------------------------------------------

alter table public.profiles enable row level security;
alter table public.groups enable row level security;
alter table public.group_members enable row level security;
alter table public.group_invites enable row level security;
alter table public.menu_items enable row level security;
alter table public.shopping_items enable row level security;
alter table public.user_preferences enable row level security;
alter table public.favorite_recipes enable row level security;
alter table public.user_recipes enable row level security;
alter table public.cooking_history enable row level security;
alter table public.recipe_reviews enable row level security;
alter table public.notifications enable row level security;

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

-- Profiles/groups/members/invites/reviews are reasserted too, so this file
-- does not depend on remembering which older policy version is live.
drop policy if exists profiles_select_self_or_group on public.profiles;
create policy profiles_select_self_or_group on public.profiles
for select to authenticated using (public.shares_group_with(id));
drop policy if exists profiles_insert_self on public.profiles;
create policy profiles_insert_self on public.profiles
for insert to authenticated with check (id = auth.uid());
drop policy if exists profiles_update_self on public.profiles;
create policy profiles_update_self on public.profiles
for update to authenticated using (id = auth.uid()) with check (id = auth.uid());

drop policy if exists groups_select_member on public.groups;
create policy groups_select_member on public.groups
for select to authenticated using (public.is_group_member(id));
drop policy if exists groups_update_owner on public.groups;
create policy groups_update_owner on public.groups
for update to authenticated
using (public.is_group_owner(id)) with check (public.is_group_owner(id));
drop policy if exists groups_delete_owner on public.groups;
create policy groups_delete_owner on public.groups
for delete to authenticated using (public.is_group_owner(id));

drop policy if exists group_members_select_member on public.group_members;
create policy group_members_select_member on public.group_members
for select to authenticated using (public.is_group_member(group_id));

drop policy if exists group_invites_select_creator_or_owner on public.group_invites;
create policy group_invites_select_creator_or_owner on public.group_invites
for select to authenticated
using (created_by = auth.uid() or public.is_group_owner(group_id));

drop policy if exists recipe_reviews_select on public.recipe_reviews;
create policy recipe_reviews_select on public.recipe_reviews
for select to authenticated
using (
  user_id = auth.uid()
  or exists (
    select 1 from public.user_recipes ur
    where ur.id = recipe_reviews.user_recipe_id
      and (
        ur.visibility = 'public'
        or ur.owner_id = auth.uid()
        or (ur.visibility = 'group' and ur.group_id is not null and public.is_group_member(ur.group_id))
      )
  )
);
drop policy if exists recipe_reviews_insert_own on public.recipe_reviews;
create policy recipe_reviews_insert_own on public.recipe_reviews
for insert to authenticated
with check (
  user_id = auth.uid()
  and (
    user_recipe_id is null
    or exists (
      select 1 from public.user_recipes ur
      where ur.id = recipe_reviews.user_recipe_id
        and (
          ur.visibility = 'public'
          or ur.owner_id = auth.uid()
          or (ur.visibility = 'group' and ur.group_id is not null and public.is_group_member(ur.group_id))
        )
    )
  )
);
drop policy if exists recipe_reviews_update_own on public.recipe_reviews;
create policy recipe_reviews_update_own on public.recipe_reviews
for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
drop policy if exists recipe_reviews_delete_own on public.recipe_reviews;
create policy recipe_reviews_delete_own on public.recipe_reviews
for delete to authenticated using (user_id = auth.uid());

-- Group rows are visible/changeable only by members. Updater spoofing is denied.
drop policy if exists menu_items_select_member on public.menu_items;
create policy menu_items_select_member on public.menu_items
for select to authenticated
using (public.is_group_member(group_id));

drop policy if exists menu_items_insert_member on public.menu_items;
create policy menu_items_insert_member on public.menu_items
for insert to authenticated
with check (
  public.is_group_member(group_id)
  and created_by = auth.uid()
  and (updated_by is null or updated_by = auth.uid())
);

drop policy if exists menu_items_update_member on public.menu_items;
create policy menu_items_update_member on public.menu_items
for update to authenticated
using (public.is_group_member(group_id))
with check (
  public.is_group_member(group_id)
  and (updated_by is null or updated_by = auth.uid())
);

drop policy if exists menu_items_delete_member on public.menu_items;
create policy menu_items_delete_member on public.menu_items
for delete to authenticated
using (public.is_group_member(group_id));

drop policy if exists shopping_items_select_member on public.shopping_items;
create policy shopping_items_select_member on public.shopping_items
for select to authenticated
using (public.is_group_member(group_id));

drop policy if exists shopping_items_insert_member on public.shopping_items;
create policy shopping_items_insert_member on public.shopping_items
for insert to authenticated
with check (
  public.is_group_member(group_id)
  and created_by = auth.uid()
  and (updated_by is null or updated_by = auth.uid())
);

drop policy if exists shopping_items_update_member on public.shopping_items;
create policy shopping_items_update_member on public.shopping_items
for update to authenticated
using (public.is_group_member(group_id))
with check (
  public.is_group_member(group_id)
  and (updated_by is null or updated_by = auth.uid())
);

drop policy if exists shopping_items_delete_member on public.shopping_items;
create policy shopping_items_delete_member on public.shopping_items
for delete to authenticated
using (public.is_group_member(group_id));

-- Recipe visibility: private = owner, group = members of that group,
-- public = any authenticated user. Guests/anon have no table grant.
drop policy if exists user_recipes_select_visible on public.user_recipes;
create policy user_recipes_select_visible on public.user_recipes
for select to authenticated
using (
  owner_id = auth.uid()
  or visibility = 'public'
  or (
    visibility = 'group'
    and group_id is not null
    and public.is_group_member(group_id)
  )
);

drop policy if exists user_recipes_insert_own on public.user_recipes;
create policy user_recipes_insert_own on public.user_recipes
for insert to authenticated
with check (
  owner_id = auth.uid()
  and (
    (visibility = 'group' and group_id is not null and public.is_group_member(group_id))
    or (visibility in ('private', 'public') and group_id is null)
  )
);

drop policy if exists user_recipes_update_own on public.user_recipes;
create policy user_recipes_update_own on public.user_recipes
for update to authenticated
using (owner_id = auth.uid())
with check (
  owner_id = auth.uid()
  and (
    (visibility = 'group' and group_id is not null and public.is_group_member(group_id))
    or (visibility in ('private', 'public') and group_id is null)
  )
);

drop policy if exists user_recipes_delete_own on public.user_recipes;
create policy user_recipes_delete_own on public.user_recipes
for delete to authenticated
using (owner_id = auth.uid());

-- Personal tables remain owner-only.
drop policy if exists user_preferences_own on public.user_preferences;
create policy user_preferences_own on public.user_preferences
for all to authenticated
using (user_id = auth.uid()) with check (user_id = auth.uid());

drop policy if exists favorite_recipes_own on public.favorite_recipes;
create policy favorite_recipes_own on public.favorite_recipes
for all to authenticated
using (user_id = auth.uid()) with check (user_id = auth.uid());

drop policy if exists cooking_history_own on public.cooking_history;
create policy cooking_history_own on public.cooking_history
for all to authenticated
using (user_id = auth.uid()) with check (user_id = auth.uid());

drop policy if exists notifications_own on public.notifications;
create policy notifications_own on public.notifications
for all to authenticated
using (user_id = auth.uid()) with check (user_id = auth.uid());

-- ------------------------------------------------------------
-- Self-only account deletion
-- ------------------------------------------------------------
-- The client re-authenticates with the current password and requires the
-- confirmation text before calling this RPC. The RPC itself only deletes
-- auth.uid(); it accepts no target user id.
--
-- Owned groups:
--   * if another member exists, ownership moves to the earliest-joined
--     remaining member and shared menu/shopping rows are preserved;
--   * if the deleting user is alone, the group and its shared rows are deleted.
-- Shared rows created by the deleting user in other groups are transferred
-- to that group's owner so the group does not lose its menu/shopping data.
-- The deleting user's profile, preferences, favorites, recipes, reviews,
-- cooking history, notifications, invites, memberships, and auth user are deleted.

create or replace function public.delete_my_account(p_confirmation text)
returns jsonb
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_user_id uuid := auth.uid();
  v_group record;
  v_successor uuid;
  v_transferred_groups integer := 0;
  v_deleted_groups integer := 0;
begin
  if v_user_id is null then
    raise exception 'ログインが必要です';
  end if;
  if p_confirmation is distinct from '削除する' then
    raise exception '確認文字が一致しません';
  end if;

  -- Handle every group the user owns or created.
  for v_group in
    select distinct g.id
    from public.groups g
    left join public.group_members gm
      on gm.group_id = g.id and gm.user_id = v_user_id
    where g.created_by = v_user_id or gm.role = 'owner'
    for update of g
  loop
    select gm.user_id
      into v_successor
    from public.group_members gm
    where gm.group_id = v_group.id
      and gm.user_id <> v_user_id
    order by gm.joined_at asc, gm.user_id asc
    limit 1;

    if v_successor is null then
      delete from public.groups where id = v_group.id;
      v_deleted_groups := v_deleted_groups + 1;
    else
      update public.group_members
         set role = 'member'
       where group_id = v_group.id
         and role = 'owner'
         and user_id <> v_successor;

      update public.group_members
         set role = 'owner'
       where group_id = v_group.id
         and user_id = v_successor;

      update public.groups
         set created_by = v_successor
       where id = v_group.id;

      update public.menu_items
         set created_by = v_successor
       where group_id = v_group.id
         and created_by = v_user_id;

      update public.shopping_items
         set created_by = v_successor
       where group_id = v_group.id
         and created_by = v_user_id;

      update public.menu_items
         set updated_by = null
       where group_id = v_group.id
         and updated_by = v_user_id;

      update public.shopping_items
         set updated_by = null
       where group_id = v_group.id
         and updated_by = v_user_id;

      delete from public.group_invites
       where group_id = v_group.id
         and created_by = v_user_id;

      delete from public.group_members
       where group_id = v_group.id
         and user_id = v_user_id;

      v_transferred_groups := v_transferred_groups + 1;
    end if;
    v_successor := null;
  end loop;

  -- Preserve shared rows the user created in groups owned by someone else.
  update public.menu_items mi
     set created_by = owner_member.user_id
    from public.group_members owner_member
   where owner_member.group_id = mi.group_id
     and owner_member.role = 'owner'
     and mi.created_by = v_user_id;

  update public.shopping_items si
     set created_by = owner_member.user_id
    from public.group_members owner_member
   where owner_member.group_id = si.group_id
     and owner_member.role = 'owner'
     and si.created_by = v_user_id;

  update public.menu_items
     set updated_by = null
   where updated_by = v_user_id;

  update public.shopping_items
     set updated_by = null
   where updated_by = v_user_id;

  -- Delete personal/server data owned by the user.
  delete from public.group_invites where created_by = v_user_id;
  delete from public.recipe_reviews where user_id = v_user_id;
  delete from public.user_recipes where owner_id = v_user_id;
  delete from public.favorite_recipes where user_id = v_user_id;
  delete from public.cooking_history where user_id = v_user_id;
  delete from public.notifications where user_id = v_user_id;
  delete from public.user_preferences where user_id = v_user_id;
  delete from public.group_members where user_id = v_user_id;
  delete from public.profiles where id = v_user_id;

  delete from auth.users where id = v_user_id;
  if not found then
    raise exception 'アカウントが見つかりません';
  end if;

  return jsonb_build_object(
    'deleted', true,
    'transferred_groups', v_transferred_groups,
    'deleted_groups', v_deleted_groups
  );
end;
$$;

revoke all on function public.delete_my_account(text) from public, anon;
grant execute on function public.delete_my_account(text) to authenticated;

-- Keep helper RPCs authenticated-only as well.
revoke all on function public.is_group_member(uuid) from public, anon;
revoke all on function public.is_group_owner(uuid) from public, anon;
revoke all on function public.shares_group_with(uuid) from public, anon;
revoke all on function public.ensure_profile(text) from public, anon;
revoke all on function public.create_group(text, text) from public, anon;
revoke all on function public.create_group_invite(uuid, integer, integer) from public, anon;
revoke all on function public.join_group_by_invite(text, text) from public, anon;
revoke all on function public.revoke_group_invite(uuid) from public, anon;
revoke all on function public.leave_group(uuid) from public, anon;
revoke all on function public.remove_group_member(uuid, uuid) from public, anon;

grant execute on function public.is_group_member(uuid) to authenticated;
grant execute on function public.is_group_owner(uuid) to authenticated;
grant execute on function public.shares_group_with(uuid) to authenticated;
grant execute on function public.ensure_profile(text) to authenticated;
grant execute on function public.create_group(text, text) to authenticated;
grant execute on function public.create_group_invite(uuid, integer, integer) to authenticated;
grant execute on function public.join_group_by_invite(text, text) to authenticated;
grant execute on function public.revoke_group_invite(uuid) to authenticated;
grant execute on function public.leave_group(uuid) to authenticated;
grant execute on function public.remove_group_member(uuid, uuid) to authenticated;
