-- CULMIO profile persistence and group inventory/favorites sharing.
-- Safe to re-run on the existing CULMIO project. Do not apply to NOVI or Craft.
-- Existing rows are preserved; this migration does not delete application data.

-- ------------------------------------------------------------
-- Private profile avatar storage
-- profiles.avatar_url stores the object path, for example:
--   <auth-user-id>/avatar-<uuid>.jpg
-- ------------------------------------------------------------

insert into storage.buckets (
  id,
  name,
  public,
  file_size_limit,
  allowed_mime_types
) values (
  'profile-avatars',
  'profile-avatars',
  false,
  1048576,
  array['image/jpeg', 'image/png', 'image/webp']::text[]
)
on conflict (id) do update set
  name = excluded.name,
  public = false,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists profile_avatars_select_own_folder on storage.objects;
create policy profile_avatars_select_own_folder
on storage.objects
for select
to authenticated
using (
  bucket_id = 'profile-avatars'
  and (storage.foldername(name))[1] = auth.uid()::text
);

drop policy if exists profile_avatars_insert_own_folder on storage.objects;
create policy profile_avatars_insert_own_folder
on storage.objects
for insert
to authenticated
with check (
  bucket_id = 'profile-avatars'
  and (storage.foldername(name))[1] = auth.uid()::text
);

drop policy if exists profile_avatars_update_own_folder on storage.objects;
create policy profile_avatars_update_own_folder
on storage.objects
for update
to authenticated
using (
  bucket_id = 'profile-avatars'
  and (storage.foldername(name))[1] = auth.uid()::text
)
with check (
  bucket_id = 'profile-avatars'
  and (storage.foldername(name))[1] = auth.uid()::text
);

drop policy if exists profile_avatars_delete_own_folder on storage.objects;
create policy profile_avatars_delete_own_folder
on storage.objects
for delete
to authenticated
using (
  bucket_id = 'profile-avatars'
  and (storage.foldername(name))[1] = auth.uid()::text
);

-- ------------------------------------------------------------
-- Group inventory (fridge stock and expiry dates)
-- ------------------------------------------------------------

create table if not exists public.group_inventory_items (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.groups(id) on delete cascade,
  ingredient_id text not null
    check (char_length(trim(ingredient_id)) between 1 and 80),
  ingredient_name text not null
    check (char_length(trim(ingredient_name)) between 1 and 80),
  quantity numeric(12, 1) not null
    check (quantity > 0 and quantity <= 100000),
  storage_location text not null default '冷蔵'
    check (storage_location in ('冷蔵', '冷凍', '常温', '野菜室', 'その他')),
  expiry_type text not null default 'none'
    check (expiry_type in ('best', 'use', 'none')),
  expiry_date date,
  memo text not null default ''
    check (char_length(memo) <= 80),
  version bigint not null default 1
    check (version >= 1),
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (
    (expiry_type = 'none' and expiry_date is null)
    or (expiry_type in ('best', 'use') and expiry_date is not null)
  )
);

alter table public.group_inventory_items
  add column if not exists ingredient_name text not null default '';
alter table public.group_inventory_items
  add column if not exists storage_location text not null default '冷蔵';
alter table public.group_inventory_items
  add column if not exists expiry_type text not null default 'none';
alter table public.group_inventory_items
  add column if not exists expiry_date date;
alter table public.group_inventory_items
  add column if not exists memo text not null default '';
alter table public.group_inventory_items
  add column if not exists version bigint not null default 1;
alter table public.group_inventory_items
  add column if not exists created_by uuid references auth.users(id) on delete set null;
alter table public.group_inventory_items
  add column if not exists updated_by uuid references auth.users(id) on delete set null;
alter table public.group_inventory_items
  add column if not exists created_at timestamptz not null default now();
alter table public.group_inventory_items
  add column if not exists updated_at timestamptz not null default now();

create index if not exists group_inventory_items_group_expiry_idx
  on public.group_inventory_items(group_id, expiry_date, created_at, id);
create index if not exists group_inventory_items_group_updated_idx
  on public.group_inventory_items(group_id, updated_at, id);

drop trigger if exists group_inventory_items_bump_version
  on public.group_inventory_items;
create trigger group_inventory_items_bump_version
before update on public.group_inventory_items
for each row execute function public.bump_version_and_updated_at();

alter table public.group_inventory_items enable row level security;

drop policy if exists group_inventory_items_select_member
  on public.group_inventory_items;
create policy group_inventory_items_select_member
on public.group_inventory_items
for select
to authenticated
using (public.is_group_member(group_id));

drop policy if exists group_inventory_items_insert_member
  on public.group_inventory_items;
create policy group_inventory_items_insert_member
on public.group_inventory_items
for insert
to authenticated
with check (
  public.is_group_member(group_id)
  and created_by = auth.uid()
  and updated_by = auth.uid()
);

drop policy if exists group_inventory_items_update_member
  on public.group_inventory_items;
create policy group_inventory_items_update_member
on public.group_inventory_items
for update
to authenticated
using (public.is_group_member(group_id))
with check (
  public.is_group_member(group_id)
  and updated_by = auth.uid()
);

drop policy if exists group_inventory_items_delete_member
  on public.group_inventory_items;
create policy group_inventory_items_delete_member
on public.group_inventory_items
for delete
to authenticated
using (public.is_group_member(group_id));

revoke all on public.group_inventory_items from public, anon;
revoke select, insert, update, delete
  on public.group_inventory_items from authenticated;
grant select (
  id, group_id, ingredient_id, ingredient_name, quantity, storage_location,
  expiry_type, expiry_date, memo, version, created_by, updated_by,
  created_at, updated_at
) on public.group_inventory_items to authenticated;
grant insert (
  id, group_id, ingredient_id, ingredient_name, quantity, storage_location,
  expiry_type, expiry_date, memo, created_by, updated_by
) on public.group_inventory_items to authenticated;
grant update (
  ingredient_id, ingredient_name, quantity, storage_location, expiry_type,
  expiry_date, memo, updated_by
) on public.group_inventory_items to authenticated;
grant delete on public.group_inventory_items to authenticated;

-- ------------------------------------------------------------
-- Group favorite recipes
-- ------------------------------------------------------------

create table if not exists public.group_favorite_recipes (
  group_id uuid not null references public.groups(id) on delete cascade,
  recipe_id text not null
    check (char_length(trim(recipe_id)) between 1 and 80),
  version bigint not null default 1
    check (version >= 1),
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (group_id, recipe_id)
);

alter table public.group_favorite_recipes
  add column if not exists version bigint not null default 1;
alter table public.group_favorite_recipes
  add column if not exists created_by uuid references auth.users(id) on delete set null;
alter table public.group_favorite_recipes
  add column if not exists updated_by uuid references auth.users(id) on delete set null;
alter table public.group_favorite_recipes
  add column if not exists created_at timestamptz not null default now();
alter table public.group_favorite_recipes
  add column if not exists updated_at timestamptz not null default now();

create index if not exists group_favorite_recipes_group_created_idx
  on public.group_favorite_recipes(group_id, created_at desc, recipe_id);

drop trigger if exists group_favorite_recipes_bump_version
  on public.group_favorite_recipes;
create trigger group_favorite_recipes_bump_version
before update on public.group_favorite_recipes
for each row execute function public.bump_version_and_updated_at();

alter table public.group_favorite_recipes enable row level security;

drop policy if exists group_favorite_recipes_select_member
  on public.group_favorite_recipes;
create policy group_favorite_recipes_select_member
on public.group_favorite_recipes
for select
to authenticated
using (public.is_group_member(group_id));

drop policy if exists group_favorite_recipes_insert_member
  on public.group_favorite_recipes;
create policy group_favorite_recipes_insert_member
on public.group_favorite_recipes
for insert
to authenticated
with check (
  public.is_group_member(group_id)
  and created_by = auth.uid()
  and updated_by = auth.uid()
);

drop policy if exists group_favorite_recipes_update_member
  on public.group_favorite_recipes;
create policy group_favorite_recipes_update_member
on public.group_favorite_recipes
for update
to authenticated
using (public.is_group_member(group_id))
with check (
  public.is_group_member(group_id)
  and updated_by = auth.uid()
);

drop policy if exists group_favorite_recipes_delete_member
  on public.group_favorite_recipes;
create policy group_favorite_recipes_delete_member
on public.group_favorite_recipes
for delete
to authenticated
using (public.is_group_member(group_id));

revoke all on public.group_favorite_recipes from public, anon;
revoke select, insert, update, delete
  on public.group_favorite_recipes from authenticated;
grant select (
  group_id, recipe_id, version, created_by, updated_by, created_at, updated_at
) on public.group_favorite_recipes to authenticated;
grant insert (
  group_id, recipe_id, created_by, updated_by
) on public.group_favorite_recipes to authenticated;
grant update (updated_by)
  on public.group_favorite_recipes to authenticated;
grant delete on public.group_favorite_recipes to authenticated;
