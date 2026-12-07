-- CULMIO TEST FIXTURES (PHASE G-2) - TEST ENVIRONMENT ONLY. Never run on production.
-- PHASE G-3: run ONLY via supabase/run-test-sql.mjs (allowlist + production-ref
-- denial + explicit --confirm). Never paste into a SQL editor directly.
-- Prerequisite: create these three Auth users in the TEST project first
-- (Supabase Auth dashboard or Admin API), with passwords generated locally
-- and stored only in a local password manager / .env.test (never committed):
--   culmio-test-a@example.test      (general user A)
--   culmio-test-b@example.test      (general user B)
--   culmio-test-admin@example.test  (admin test user)
-- This file contains no passwords and no personal data. It fails loudly
-- if the test users do not exist, so it cannot silently seed the wrong DB.
begin;
do $$
declare
  a uuid; b uuid; adm uuid;
begin
  select id into a   from auth.users where email = 'culmio-test-a@example.test';
  select id into b   from auth.users where email = 'culmio-test-b@example.test';
  select id into adm from auth.users where email = 'culmio-test-admin@example.test';
  if a is null or b is null or adm is null then
    raise exception 'CULMIO test users missing - create A/B/admin in the TEST project first';
  end if;

  insert into public.profiles (id, display_name) values
    (a, 'テストA'), (b, 'テストB'), (adm, 'テスト管理者')
  on conflict (id) do update set display_name = excluded.display_name;

  -- Distinct favorites per user, for A/B isolation checks.
  insert into public.favorite_recipes (user_id, recipe_id) values
    (a, 'oyakodon'), (b, 'curry-rice')
  on conflict do nothing;

  -- Admin grant: test project only, owner SQL console equivalent.
  insert into public.food_master_admins (user_id, role, note)
  values (adm, 'admin', 'PHASE G test fixture')
  on conflict (user_id) do update set role = 'admin', revoked_at = null, note = excluded.note;

  -- Audit-log sample row (no secrets in before/after/reason).
  insert into public.food_master_audit_log
    (actor_id, entity_type, entity_id, action, result, reason)
  values (adm, 'test_fixture', 'phase-g', 'seed', 'success', 'PHASE G test fixture');
end $$;
commit;
-- Cleanup (test DB only): delete the three Auth users in the dashboard;
-- profiles/favorites/admin rows cascade. Audit log rows are append-only by
-- design and are removed only by resetting the whole test database.
