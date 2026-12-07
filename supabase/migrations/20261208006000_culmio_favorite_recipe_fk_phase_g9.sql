-- CULMIO PHASE G-9: favorite recipe referential integrity.
-- Adds FKs from favorite_recipes / group_favorite_recipes to recipes(id).
-- Safety: if orphan rows exist, this migration FAILS without deleting
-- anything. Resolve orphans manually (review each row) and re-run.
-- Idempotent: re-running after success is a no-op.

do $$
declare
  v_orphans bigint;
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'favorite_recipes_recipe_id_fkey'
      and conrelid = 'public.favorite_recipes'::regclass
  ) then
    select count(*) into v_orphans
    from public.favorite_recipes f
    left join public.recipes r on r.id = f.recipe_id
    where r.id is null;
    if v_orphans > 0 then
      raise exception
        'favorite_recipes has % orphan recipe_id row(s); review and resolve manually before adding FK (nothing was deleted)',
        v_orphans;
    end if;
    alter table public.favorite_recipes
      add constraint favorite_recipes_recipe_id_fkey
      foreign key (recipe_id) references public.recipes(id) on delete cascade;
  end if;

  if not exists (
    select 1 from pg_constraint
    where conname = 'group_favorite_recipes_recipe_id_fkey'
      and conrelid = 'public.group_favorite_recipes'::regclass
  ) then
    select count(*) into v_orphans
    from public.group_favorite_recipes f
    left join public.recipes r on r.id = f.recipe_id
    where r.id is null;
    if v_orphans > 0 then
      raise exception
        'group_favorite_recipes has % orphan recipe_id row(s); review and resolve manually before adding FK (nothing was deleted)',
        v_orphans;
    end if;
    alter table public.group_favorite_recipes
      add constraint group_favorite_recipes_recipe_id_fkey
      foreign key (recipe_id) references public.recipes(id) on delete cascade;
  end if;
end $$;
