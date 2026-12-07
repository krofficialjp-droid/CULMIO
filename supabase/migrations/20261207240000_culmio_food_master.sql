-- CULMIO Japan Food Master: schema only. Seed data is NOT loaded by this migration.
-- The app currently serves ingredient/recipe master data from index.html.
create table if not exists public.ingredient_categories (
  id text primary key, name text not null unique, sort_order integer not null default 0
);
create table if not exists public.ingredients (
  id text primary key, name text not null unique, category_id text references public.ingredient_categories(id),
  caution text, source text, created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create table if not exists public.ingredient_aliases (
  ingredient_id text not null references public.ingredients(id) on delete cascade, alias text not null,
  primary key (ingredient_id, alias)
);
create table if not exists public.ingredient_origins (
  ingredient_id text not null references public.ingredients(id) on delete cascade, origin text not null,
  primary key (ingredient_id, origin)
);
create table if not exists public.ingredient_seasons (
  ingredient_id text not null references public.ingredients(id) on delete cascade, month integer not null check (month between 1 and 12),
  primary key (ingredient_id, month)
);
create table if not exists public.ingredient_nutrition (
  ingredient_id text primary key references public.ingredients(id) on delete cascade,
  kcal numeric, protein numeric, fat numeric, carbs numeric, salt numeric, fiber numeric, iron numeric, calcium numeric, source text
);
create table if not exists public.ingredient_allergens (
  ingredient_id text not null references public.ingredients(id) on delete cascade, allergen text not null, status text not null default 'unknown',
  primary key (ingredient_id, allergen)
);
create table if not exists public.ingredient_storage (
  ingredient_id text primary key references public.ingredients(id) on delete cascade, storage text, notes text
);
create table if not exists public.ingredient_substitutions (
  ingredient_id text not null references public.ingredients(id) on delete cascade,
  substitute_id text not null references public.ingredients(id) on delete cascade,
  primary key (ingredient_id, substitute_id), check (ingredient_id <> substitute_id)
);
create table if not exists public.ingredient_images (
  id uuid primary key default gen_random_uuid(), ingredient_id text not null references public.ingredients(id) on delete cascade,
  url text not null, rights text not null
);
create table if not exists public.recipe_categories (
  id text primary key, name text not null unique, sort_order integer not null default 0
);
create table if not exists public.recipes (
  id text primary key, name text not null, english_name text, category_id text references public.recipe_categories(id),
  region text, description text, servings integer, minutes integer, difficulty text, source text,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create table if not exists public.recipe_ingredients (
  recipe_id text not null references public.recipes(id) on delete cascade,
  ingredient_id text not null references public.ingredients(id),
  grams numeric, note text, primary key (recipe_id, ingredient_id)
);
create table if not exists public.recipe_steps (
  recipe_id text not null references public.recipes(id) on delete cascade, step_no integer not null, body text not null,
  primary key (recipe_id, step_no)
);
create table if not exists public.recipe_allergens (
  recipe_id text not null references public.recipes(id) on delete cascade, allergen text not null, status text not null default 'unknown',
  primary key (recipe_id, allergen)
);
create table if not exists public.recipe_nutrition (
  recipe_id text primary key references public.recipes(id) on delete cascade,
  kcal numeric, protein numeric, fat numeric, carbs numeric, salt numeric, source text
);
create table if not exists public.recipe_images (
  id uuid primary key default gen_random_uuid(), recipe_id text not null references public.recipes(id) on delete cascade,
  url text not null, rights text not null
);
create table if not exists public.recipe_tags (
  recipe_id text not null references public.recipes(id) on delete cascade, tag text not null, primary key (recipe_id, tag)
);
create table if not exists public.recipe_favorites (
  user_id uuid not null references auth.users(id) on delete cascade, recipe_id text not null references public.recipes(id) on delete cascade,
  primary key (user_id, recipe_id)
);
create table if not exists public.recipe_history (
  id uuid primary key default gen_random_uuid(), user_id uuid not null references auth.users(id) on delete cascade,
  recipe_id text references public.recipes(id) on delete set null, cooked_at timestamptz not null default now()
);
create table if not exists public.recipe_ratings (
  user_id uuid not null references auth.users(id) on delete cascade, recipe_id text not null references public.recipes(id) on delete cascade,
  rating integer not null check (rating between 1 and 5), primary key (user_id, recipe_id)
);
create table if not exists public.recipe_sources (
  recipe_id text not null references public.recipes(id) on delete cascade, source text not null, primary key (recipe_id, source)
);
create index if not exists ingredients_name_idx on public.ingredients (name);
create index if not exists recipes_name_idx on public.recipes (name);
create index if not exists recipe_ingredients_ingredient_idx on public.recipe_ingredients (ingredient_id);
-- RLS: master data readable by authenticated users; writes are service-role only (no policies).
-- User-owned tables are owner-only.
do $$
declare t text;
begin
  foreach t in array array['ingredient_categories','ingredients','ingredient_aliases','ingredient_origins','ingredient_seasons','ingredient_nutrition','ingredient_allergens','ingredient_storage','ingredient_substitutions','ingredient_images','recipe_categories','recipes','recipe_ingredients','recipe_steps','recipe_allergens','recipe_nutrition','recipe_images','recipe_tags','recipe_sources','recipe_favorites','recipe_history','recipe_ratings']
  loop
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;
do $$
declare t text;
begin
  foreach t in array array['ingredient_categories','ingredients','ingredient_aliases','ingredient_origins','ingredient_seasons','ingredient_nutrition','ingredient_allergens','ingredient_storage','ingredient_substitutions','ingredient_images','recipe_categories','recipes','recipe_ingredients','recipe_steps','recipe_allergens','recipe_nutrition','recipe_images','recipe_tags','recipe_sources']
  loop
    execute format('drop policy if exists %I on public.%I', t || '_read', t);
    execute format('create policy %I on public.%I for select to authenticated using (true)', t || '_read', t);
    execute format('grant select on public.%I to authenticated', t);
  end loop;
end $$;
drop policy if exists recipe_favorites_own on public.recipe_favorites;
create policy recipe_favorites_own on public.recipe_favorites for all to authenticated using (auth.uid() = user_id) with check (auth.uid() = user_id);
drop policy if exists recipe_history_own on public.recipe_history;
create policy recipe_history_own on public.recipe_history for all to authenticated using (auth.uid() = user_id) with check (auth.uid() = user_id);
drop policy if exists recipe_ratings_own on public.recipe_ratings;
create policy recipe_ratings_own on public.recipe_ratings for all to authenticated using (auth.uid() = user_id) with check (auth.uid() = user_id);
grant select, insert, update, delete on public.recipe_favorites, public.recipe_history, public.recipe_ratings to authenticated;
