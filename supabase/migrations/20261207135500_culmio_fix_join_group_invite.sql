-- Fix ambiguous group_id in join_group_by_invite's ON CONFLICT target.
-- The RETURNS TABLE output column has the same name as group_members.group_id.

create or replace function public.join_group_by_invite(
  p_code text,
  p_display_name text default null
)
returns table(group_id uuid, group_name text)
language plpgsql
security definer
set search_path = public
as $$
#variable_conflict use_column
declare
  v_invite public.group_invites%rowtype;
  v_group_name text;
  v_inserted integer;
begin
  if auth.uid() is null then
    raise exception 'ログインが必要です';
  end if;

  if char_length(trim(coalesce(p_code, ''))) < 32 then
    raise exception '招待コードが正しくありません';
  end if;

  select *
    into v_invite
  from public.group_invites
  where code_hash = encode(
    sha256(convert_to(trim(p_code), 'UTF8')),
    'hex'
  )
  for update;

  if not found then
    raise exception 'この招待は使えません';
  end if;

  select name
    into v_group_name
  from public.groups
  where id = v_invite.group_id;

  -- An existing member does not consume another use, even if the code has
  -- since expired, been revoked, or reached its limit.
  if public.is_group_member(v_invite.group_id) then
    return query select v_invite.group_id, v_group_name;
    return;
  end if;

  if v_invite.revoked_at is not null
     or v_invite.expires_at <= now()
     or (v_invite.max_uses is not null
         and v_invite.use_count >= v_invite.max_uses) then
    raise exception 'この招待は使えません';
  end if;

  perform public.ensure_profile(p_display_name);

  insert into public.group_members(group_id, user_id, role)
  values (v_invite.group_id, auth.uid(), 'member')
  on conflict (group_id, user_id) do nothing;

  get diagnostics v_inserted = row_count;

  if v_inserted > 0 then
    update public.group_invites
       set use_count = use_count + 1
     where id = v_invite.id;
  end if;

  return query select v_invite.group_id, v_group_name;
end;
$$;

revoke all on function public.join_group_by_invite(text, text)
  from public, anon;
grant execute on function public.join_group_by_invite(text, text)
  to authenticated;
