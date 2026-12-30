-- Restrict club registration to the validated authenticated RPC.
drop policy if exists "Users create their own club" on public.clubs;
drop policy if exists "Users can create own club profile" on public.club_profiles;
revoke insert on public.clubs, public.club_profiles from anon, authenticated;
revoke update (name, short_name) on public.clubs from anon, authenticated;
revoke update (club_name) on public.club_profiles from anon, authenticated;

create or replace function public.create_club(p_club_name text, p_badge_id integer default 0)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_uid uuid := auth.uid();
  v_name text := regexp_replace(btrim(coalesce(p_club_name, '')), '[[:space:]]+', ' ', 'g');
  v_club_id uuid;
begin
  if v_uid is null then raise exception 'AUTH_REQUIRED'; end if;
  if char_length(v_name) not between 3 and 24
     or v_name !~ '^[اآبپتثجچحخدذرزژسشصضطظعغفقکگلمنوهیءئؤإأۀ‌ ]+$' then
    raise exception 'CLUB_NAME_INVALID';
  end if;
  if exists (select 1 from public.club_profiles where user_id = v_uid)
     or exists (select 1 from public.clubs where owner_id = v_uid) then
    raise exception 'CLUB_ALREADY_EXISTS';
  end if;
  insert into public.club_profiles(user_id, club_name, badge_id)
    values (v_uid, v_name, greatest(0, least(coalesce(p_badge_id, 0), 199)));
  insert into public.clubs(owner_id, name, short_name)
    values (v_uid, v_name, left(v_name, 3))
    returning id into v_club_id;
  insert into public.club_tactics(club_id) values (v_club_id)
    on conflict (club_id) do nothing;
  return jsonb_build_object('club_id', v_club_id, 'club_name', v_name,
    'diamonds', 150, 'badge_id', greatest(0, least(coalesce(p_badge_id, 0), 199)));
exception when unique_violation then raise exception 'CLUB_NAME_TAKEN';
end;
$function$;

revoke all on function public.create_club(text, integer) from public, anon;
grant execute on function public.create_club(text, integer) to authenticated;
revoke all on function public.rename_club(text) from public, anon;
grant execute on function public.rename_club(text) to authenticated;
