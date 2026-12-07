-- FOOD MASTER PHASE 3: schema only. No seed data, no production data changes in this file.
-- Allergen evidence: present/absent/unknown must be distinguishable; absent requires evidence.
alter table public.ingredient_allergens add column if not exists source_url text;
alter table public.ingredient_allergens add column if not exists confidence text;
alter table public.ingredient_allergens add column if not exists cross_contact text not null default 'unknown';
alter table public.ingredient_allergens add column if not exists notes text;
alter table public.recipe_allergens add column if not exists source_url text;
alter table public.recipe_allergens add column if not exists confidence text;
alter table public.recipe_allergens add column if not exists cross_contact text not null default 'unknown';
alter table public.recipe_allergens add column if not exists notes text;
-- Nutrition provenance: official / calculated / estimated / unknown.
alter table public.ingredient_nutrition add column if not exists kind text not null default 'unknown' check (kind in ('official','calculated','estimated','unknown'));
alter table public.ingredient_nutrition add column if not exists source_url text;
alter table public.ingredient_nutrition add column if not exists verified_at timestamptz;
alter table public.ingredient_nutrition add column if not exists basis text;
alter table public.ingredient_nutrition add column if not exists food_state text;
alter table public.recipe_nutrition add column if not exists kind text not null default 'unknown' check (kind in ('official','calculated','estimated','unknown'));
alter table public.recipe_nutrition add column if not exists source_url text;
alter table public.recipe_nutrition add column if not exists verified_at timestamptz;
alter table public.recipe_nutrition add column if not exists basis text;
-- Recipe detail fields (nullable = unknown; do not fabricate).
alter table public.recipes add column if not exists prep_minutes integer;
alter table public.recipes add column if not exists total_minutes integer;
alter table public.recipes add column if not exists tools text;
alter table public.recipes add column if not exists storage text;
alter table public.recipes add column if not exists freezing text;
alter table public.recipes add column if not exists source_url text;
alter table public.recipes add column if not exists verified_at timestamptz;
alter table public.menu_items add column if not exists nutrition_kind text check (nutrition_kind in ('official','calculated','estimated','unknown'));
grant select (nutrition_kind) on public.menu_items to authenticated;
grant insert (nutrition_kind) on public.menu_items to authenticated;
grant update (nutrition_kind) on public.menu_items to authenticated;
-- Category links: authenticated read-only; writes remain service-role only.
alter table public.recipe_category_links enable row level security;
drop policy if exists recipe_category_links_read on public.recipe_category_links;
create policy recipe_category_links_read on public.recipe_category_links for select to authenticated using (true);
grant select on public.recipe_category_links to authenticated;
