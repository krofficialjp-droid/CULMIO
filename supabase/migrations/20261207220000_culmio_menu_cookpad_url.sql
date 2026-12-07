alter table public.menu_items add column if not exists cookpad_url text not null default '' check (char_length(cookpad_url) <= 500);
grant select (cookpad_url) on public.menu_items to authenticated;
grant insert (cookpad_url) on public.menu_items to authenticated;
grant update (cookpad_url) on public.menu_items to authenticated;
