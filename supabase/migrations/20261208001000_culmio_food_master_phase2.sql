-- FOOD MASTER PHASE 2: allergen status detail + menu nutrition. Schema only; no seed data loaded.
alter table public.ingredient_allergens add column if not exists source text;
alter table public.ingredient_allergens add column if not exists checked_at timestamptz;
alter table public.ingredient_allergens drop constraint if exists ingredient_allergens_status_check;
alter table public.ingredient_allergens add constraint ingredient_allergens_status_check check (status in ('contains','not_contains','unknown'));
alter table public.recipe_allergens add column if not exists source text;
alter table public.recipe_allergens add column if not exists checked_at timestamptz;
create table if not exists public.recipe_category_links (
  recipe_id text not null references public.recipes(id) on delete cascade,
  category_id text not null references public.recipe_categories(id) on delete cascade,
  primary key (recipe_id, category_id)
);
alter table public.ingredients add column if not exists english_name text;
alter table public.ingredients add column if not exists variety text;
alter table public.ingredients add column if not exists part text;
alter table public.ingredients add column if not exists processed_state text;
alter table public.ingredients add column if not exists edible_part text;
alter table public.menu_items add column if not exists nutrition jsonb;
grant select (nutrition) on public.menu_items to authenticated;
grant insert (nutrition) on public.menu_items to authenticated;
grant update (nutrition) on public.menu_items to authenticated;
alter table public.recipe_category_links enable row level security;
