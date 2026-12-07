-- CULMIO PHASE G-14: anon privilege minimization.
-- recipe_favorites / recipe_history / recipe_ratings are per-user tables
-- (owner-only RLS policies for authenticated). anon needs no access at all:
-- default privileges had left anon with SELECT/INSERT/UPDATE/DELETE/
-- TRUNCATE/REFERENCES/TRIGGER grants. RLS already hid rows from anon, but
-- the grants themselves are unnecessary attack surface.
-- Idempotent: revoke/grant can be re-run safely. No data is touched.

revoke all on table public.recipe_favorites from anon, public;
revoke all on table public.recipe_history from anon, public;
revoke all on table public.recipe_ratings from anon, public;

-- Authenticated users keep exactly the operations the app needs (default
-- privileges had also left TRUNCATE/REFERENCES/TRIGGER); row-level
-- restriction stays with the existing owner-only policies.
revoke all on table public.recipe_favorites from authenticated;
revoke all on table public.recipe_history from authenticated;
revoke all on table public.recipe_ratings from authenticated;
grant select, insert, update, delete
  on public.recipe_favorites, public.recipe_history, public.recipe_ratings
  to authenticated;

alter table public.recipe_favorites enable row level security;
alter table public.recipe_history enable row level security;
alter table public.recipe_ratings enable row level security;
