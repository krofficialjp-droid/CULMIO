-- FINAL MASTER PHASE F: CULMIO ADMIN CENTER server-side authorization design.
-- Local/test only. Do NOT apply to production without backup + RLS verification.
-- No seed data, no user data changes, no admin is granted by this file.
-- Admin grants/revokes are done only by the project owner via SQL console
-- (postgres role), never from the client and never via service_role.

-- 1) Admin registry: who granted it, and revocation without deleting history.
alter table public.food_master_admins add column if not exists granted_by uuid;
alter table public.food_master_admins add column if not exists revoked_at timestamptz;
alter table public.food_master_admins add column if not exists note text;
alter table public.food_master_admins drop constraint if exists food_master_admins_revoked_after_created;
alter table public.food_master_admins add constraint food_master_admins_revoked_after_created
  check (revoked_at is null or revoked_at >= created_at);
alter table public.food_master_admins enable row level security;
revoke all on public.food_master_admins from public, anon, authenticated;
-- service_role may only READ the registry (to verify a caller). It cannot mint,
-- promote, or revoke admins, so a compromised Edge Function cannot self-promote.
revoke insert, update, delete, truncate on public.food_master_admins from service_role;
grant select on public.food_master_admins to service_role;

-- 2) Audit log: result + reason. Append-only for service_role (select/insert),
-- no update/delete/truncate, so entries cannot be rewritten through the API.
alter table public.food_master_audit_log add column if not exists result text not null default 'success'
  check (result in ('success', 'failure', 'rejected'));
alter table public.food_master_audit_log add column if not exists reason text;
alter table public.food_master_audit_log enable row level security;
revoke all on public.food_master_audit_log from public, anon, authenticated;
revoke update, delete, truncate on public.food_master_audit_log from service_role;
grant select, insert on public.food_master_audit_log to service_role;
alter table public.food_master_revisions enable row level security;
revoke all on public.food_master_revisions from public, anon, authenticated;
revoke update, delete, truncate on public.food_master_revisions from service_role;
grant select, insert on public.food_master_revisions to service_role;
-- Never store passwords, API keys, or secrets in before_data/after_data/reason.

-- 3) Server-side role check for the signed-in caller only.
-- Returns 'admin' / 'editor' / null. The client cannot pass another user id,
-- and a forged client-side flag has no effect because auth.uid() is server-side.
create or replace function public.culmio_admin_role()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select a.role
  from public.food_master_admins a
  where a.user_id = auth.uid()
    and a.revoked_at is null
  limit 1;
$$;
revoke all on function public.culmio_admin_role() from public, anon;
grant execute on function public.culmio_admin_role() to authenticated;

-- 4) Food-master read tables: authenticated read-only, no client writes at all.
-- (RLS already blocks writes without a write policy; this also removes grants.)
do $$
declare t text;
begin
  foreach t in array array[
    'ingredient_categories','ingredients','ingredient_aliases','ingredient_origins',
    'ingredient_seasons','ingredient_nutrition','ingredient_allergens','ingredient_storage',
    'ingredient_substitutions','ingredient_images','recipe_categories','recipes',
    'recipe_ingredients','recipe_steps','recipe_allergens','recipe_nutrition',
    'recipe_images','recipe_tags','recipe_sources','recipe_category_links',
    'product_allergen_records']
  loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke insert, update, delete, truncate on public.%I from public, anon, authenticated', t);
    execute format('revoke select on public.%I from public, anon', t);
  end loop;
end $$;

-- Rollback (manual, test env only):
--   drop function if exists public.culmio_admin_role();
--   alter table public.food_master_admins drop column if exists granted_by,
--     drop column if exists revoked_at, drop column if exists note;
--   alter table public.food_master_audit_log drop column if exists result,
--     drop column if exists reason;
-- Grant/revoke changes are re-applied from the earlier migrations if needed.
