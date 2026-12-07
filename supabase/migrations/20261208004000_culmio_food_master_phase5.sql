-- FOOD MASTER PHASE 5: real-data collection structures only.
-- No seed data, no production data changes in this file. Do not apply to production without backup/verification.
-- Nutrition matching against MEXT food composition database.
alter table public.ingredient_nutrition add column if not exists match_status text not null default 'unknown'
  check (match_status in ('exact_match','possible_match','no_match','unknown'));
alter table public.ingredient_nutrition add column if not exists candidate_food_number text;
alter table public.ingredient_nutrition add column if not exists candidate_name text;
alter table public.ingredient_nutrition add column if not exists candidate_state text;
alter table public.ingredient_nutrition add column if not exists checked_at timestamptz;
-- official requires exact_match plus food number, source URL and verification date.
alter table public.ingredient_nutrition drop constraint if exists ingredient_nutrition_official_requires_evidence;
alter table public.ingredient_nutrition add constraint ingredient_nutrition_official_requires_evidence
  check (kind <> 'official' or (match_status = 'exact_match' and food_number is not null and source_url is not null and verified_at is not null));
-- Product-level allergen records: label/manufacturer evidence, separate from generic ingredient inference.
create table if not exists public.product_allergen_records (
  id uuid primary key default gen_random_uuid(),
  ingredient_id text references public.ingredients(id) on delete set null,
  product_name text not null,
  manufacturer text,
  ingredients_label text,
  allergen text not null,
  status text not null default 'unknown' check (status in ('present','absent','unknown')),
  cross_contact text not null default 'unknown',
  source_url text,
  verified_at timestamptz,
  recheck_due_at timestamptz,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (status = 'unknown' or (source_url is not null and verified_at is not null)),
  check (recheck_due_at is null or verified_at is null or recheck_due_at > verified_at)
);
create index if not exists product_allergen_records_ingredient_idx on public.product_allergen_records (ingredient_id);
alter table public.product_allergen_records enable row level security;
drop policy if exists product_allergen_records_read on public.product_allergen_records;
create policy product_allergen_records_read on public.product_allergen_records for select to authenticated using (true);
grant select on public.product_allergen_records to authenticated;
revoke insert, update, delete on public.product_allergen_records from public, anon, authenticated;
-- Admin registry: server-side verification required. No authenticated access; service_role only.
create table if not exists public.food_master_admins (
  user_id uuid primary key references auth.users(id) on delete cascade,
  role text not null default 'editor' check (role in ('editor','admin')),
  created_at timestamptz not null default now()
);
alter table public.food_master_admins enable row level security;
revoke all on public.food_master_admins from public, anon, authenticated;
grant select, insert, update, delete on public.food_master_admins to service_role;
