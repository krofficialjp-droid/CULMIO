-- CULMIO hardening migration
-- Safe to re-run on the existing CULMIO project. Does not delete data.
-- Applied through the existing GitHub integration when committed to main;
-- do not paste this into NOVI or Craft projects.

-- Menu/shopping updates: a group member may edit shared rows, but may not
-- spoof another user as the updater.
drop policy if exists menu_items_update_member on public.menu_items;
create policy menu_items_update_member
on public.menu_items
for update
to authenticated
using (public.is_group_member(group_id))
with check (
  public.is_group_member(group_id)
  and (updated_by is null or updated_by = auth.uid())
);

drop policy if exists shopping_items_update_member on public.shopping_items;
create policy shopping_items_update_member
on public.shopping_items
for update
to authenticated
using (public.is_group_member(group_id))
with check (
  public.is_group_member(group_id)
  and (updated_by is null or updated_by = auth.uid())
);

-- User recipes: group visibility must point at a group the owner belongs to.
drop policy if exists user_recipes_insert_own on public.user_recipes;
create policy user_recipes_insert_own
on public.user_recipes
for insert
to authenticated
with check (
  owner_id = auth.uid()
  and (
    visibility <> 'group'
    or (group_id is not null and public.is_group_member(group_id))
  )
);

drop policy if exists user_recipes_update_own on public.user_recipes;
create policy user_recipes_update_own
on public.user_recipes
for update
to authenticated
using (owner_id = auth.uid())
with check (
  owner_id = auth.uid()
  and (
    visibility <> 'group'
    or (group_id is not null and public.is_group_member(group_id))
  )
);

-- Reviews: only for a built-in recipe_id, or a user recipe the reviewer can see.
-- Group-visible user recipes are readable by group members, including reviews.
drop policy if exists recipe_reviews_select on public.recipe_reviews;
create policy recipe_reviews_select
on public.recipe_reviews
for select
to authenticated
using (
  user_id = auth.uid()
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
);

drop policy if exists recipe_reviews_insert_own on public.recipe_reviews;
create policy recipe_reviews_insert_own
on public.recipe_reviews
for insert
to authenticated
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

-- Keep personal tables private even if defaults change later.
revoke all on public.user_preferences from public, anon;
revoke all on public.favorite_recipes from public, anon;
revoke all on public.cooking_history from public, anon;
revoke all on public.notifications from public, anon;
