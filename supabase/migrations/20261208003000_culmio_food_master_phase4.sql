-- FOOD MASTER PHASE 4: provenance + admin design only. No seed, no production data changes.
alter table public.ingredient_nutrition add column if not exists food_number text;
alter table public.ingredient_nutrition add column if not exists source_name text;
alter table public.ingredient_nutrition add column if not exists edible_part text;
alter table public.ingredient_allergens add column if not exists product_info text;
alter table public.ingredient_allergens add column if not exists recheck_due_at timestamptz;
alter table public.recipes add column if not exists steps_status text not null default 'generated' check (steps_status in ('verified','reviewed','generated','unknown'));
alter table public.recipes add column if not exists english_name text;
alter table public.recipes add column if not exists heat text;
alter table public.recipes add column if not exists temperature text;
alter table public.ingredients add column if not exists english_name text;
alter table public.ingredients add column if not exists season text;
alter table public.ingredients add column if not exists storage text;
alter table public.ingredients add column if not exists origin text;
alter table public.ingredients add column if not exists edible_part text;
alter table public.ingredients add column if not exists variety text;
alter table public.ingredients add column if not exists part text;
alter table public.ingredients add column if not exists processed_state text;
alter table public.ingredients add column if not exists source_name text;
alter table public.ingredients add column if not exists verified_at timestamptz;
alter table public.ingredients add column if not exists publication_status text not null default 'published' check (publication_status in ('draft','published','unpublished'));
alter table public.recipes add column if not exists publication_status text not null default 'published' check (publication_status in ('draft','published','unpublished'));
create table if not exists public.food_master_audit_log (
  id bigint generated always as identity primary key,
  actor_id uuid,
  entity_type text not null,
  entity_id text not null,
  action text not null,
  before_data jsonb,
  after_data jsonb,
  created_at timestamptz not null default now()
);
create table if not exists public.food_master_revisions (
  id bigint generated always as identity primary key,
  entity_type text not null,
  entity_id text not null,
  revision integer not null,
  data jsonb not null,
  created_by uuid,
  created_at timestamptz not null default now(),
  unique (entity_type, entity_id, revision)
);
alter table public.food_master_audit_log enable row level security;
alter table public.food_master_revisions enable row level security;
revoke all on public.food_master_audit_log from public, anon, authenticated;
revoke all on public.food_master_revisions from public, anon, authenticated;
grant select, insert on public.food_master_audit_log to service_role;
grant select, insert on public.food_master_revisions to service_role;
