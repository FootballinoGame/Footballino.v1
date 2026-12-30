-- Footballino: safe club creation and renaming
-- Authenticated users can create one club with a unique Persian name.
-- Rename costs 15 in-game diamonds; initial club creation is free.

grant insert (user_id, club_name, badge_id) on public.club_profiles to authenticated;

create unique index if not exists clubs_name_unique
on public.clubs (lower(regexp_replace(btrim(name), '[[:space:]]+', ' ', 'g')));

alter table public.club_profiles
  drop constraint if exists club_profiles_name_persian_check;
alter table public.club_profiles
  add constraint club_profiles_name_persian_check
  check (char_length(btrim(club_name)) between 3 and 24 and club_name ~ '^[آ-یءۀ‌ ]+$');

alter table public.clubs
  drop constraint if exists clubs_name_persian_check;
alter table public.clubs
  add constraint clubs_name_persian_check
  check (char_length(btrim(name)) between 3 and 24 and name ~ '^[آ-یءۀ‌ ]+$');

create or replace function public.create_club(p_club_name text, p_badge_id integer default 0)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_name text := regexp_replace(btrim(coalesce(p_club_name,'')), '[[:space:]]+', ' ', 'g');
  v_club_id uuid;
begin
  if v_uid is null then raise exception 'AUTH_REQUIRED'; end if;
  if char_length(v_name) not between 3 and 24 or v_name !~ '^[آ-یءۀ‌ ]+$' then
    raise exception 'CLUB_NAME_INVALID';
  end if;
  if exists(select 1 from public.club_profiles where user_id=v_uid)
     or exists(select 1 from public.clubs where owner_id=v_uid) then
    raise exception 'CLUB_ALREADY_EXISTS';
  end if;
  insert into public.club_profiles(user_id, club_name, badge_id)
    values(v_uid, v_name, greatest(0, least(coalesce(p_badge_id,0), 11)));
  insert into public.clubs(owner_id, name, short_name)
    values(v_uid, v_name, left(v_name,3))
    returning id into v_club_id;
  insert into public.club_tactics(club_id) values(v_club_id)
    on conflict (club_id) do nothing;
  return jsonb_build_object('club_id',v_club_id,'club_name',v_name,'diamonds',150);
exception
  when unique_violation then raise exception 'CLUB_NAME_TAKEN';
end;
$$;

create or replace function public.rename_club(p_new_name text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_name text := regexp_replace(btrim(coalesce(p_new_name,'')), '[[:space:]]+', ' ', 'g');
  v_profile public.club_profiles%rowtype;
begin
  if v_uid is null then raise exception 'AUTH_REQUIRED'; end if;
  if char_length(v_name) not between 3 and 24 or v_name !~ '^[آ-یءۀ‌ ]+$' then
    raise exception 'CLUB_NAME_INVALID';
  end if;
  select * into v_profile from public.club_profiles where user_id=v_uid for update;
  if not found then raise exception 'CLUB_NOT_FOUND'; end if;
  if v_profile.diamonds < 15 then raise exception 'NOT_ENOUGH_DIAMONDS'; end if;
  update public.club_profiles
    set club_name=v_name, diamonds=diamonds-15, rename_count=rename_count+1, updated_at=now()
    where user_id=v_uid;
  update public.clubs set name=v_name, short_name=left(v_name,3), updated_at=now()
    where owner_id=v_uid;
  return jsonb_build_object('club_name',v_name,'diamonds',v_profile.diamonds-15,'rename_cost',15);
exception
  when unique_violation then raise exception 'CLUB_NAME_TAKEN';
end;
$$;

revoke all on function public.create_club(text, integer) from public, anon;
revoke all on function public.rename_club(text) from public, anon;
grant execute on function public.create_club(text, integer) to authenticated;
grant execute on function public.rename_club(text) to authenticated;
