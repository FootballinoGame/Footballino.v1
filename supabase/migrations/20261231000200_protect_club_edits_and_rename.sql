-- Match the live database hardening applied for the new registration flow.
-- Club creation and renaming must go through authenticated RPCs only.

revoke update on public.clubs from anon, authenticated;

create or replace function public.rename_club(p_new_name text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_uid uuid := auth.uid();
  v_name text := regexp_replace(btrim(coalesce(p_new_name, '')), '[[:space:]]+', ' ', 'g');
  v_profile public.club_profiles%rowtype;
begin
  if v_uid is null then raise exception 'AUTH_REQUIRED'; end if;
  if char_length(v_name) not between 3 and 24
     or v_name !~ '^[اآبپتثجچحخدذرزژسشصضطظعغفقکگلمنوهیءئؤإأۀ‌ ]+$' then
    raise exception 'CLUB_NAME_INVALID';
  end if;

  select * into v_profile from public.club_profiles where user_id = v_uid for update;
  if not found then raise exception 'CLUB_NOT_FOUND'; end if;

  if lower(regexp_replace(btrim(v_profile.club_name), '[[:space:]]+', ' ', 'g'))
     = lower(regexp_replace(btrim(v_name), '[[:space:]]+', ' ', 'g')) then
    return jsonb_build_object('club_name', v_profile.club_name, 'diamonds', v_profile.diamonds, 'rename_cost', 0);
  end if;
  if v_profile.diamonds < 15 then raise exception 'NOT_ENOUGH_DIAMONDS'; end if;

  update public.club_profiles
    set club_name = v_name, diamonds = diamonds - 15,
        rename_count = rename_count + 1, updated_at = now()
    where user_id = v_uid;
  update public.clubs
    set name = v_name, short_name = left(v_name, 3), updated_at = now()
    where owner_id = v_uid;

  return jsonb_build_object('club_name', v_name, 'diamonds', v_profile.diamonds - 15, 'rename_cost', 15);
exception when unique_violation then raise exception 'CLUB_NAME_TAKEN';
end;
$function$;

revoke all on function public.rename_club(text) from public, anon;
grant execute on function public.rename_club(text) to authenticated;
