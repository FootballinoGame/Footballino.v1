-- Footballino v20 admin challenge console. Requires the v19 referral/challenge and messenger schema.
create table if not exists public.footballino_challenge_awards (
 id uuid primary key default gen_random_uuid(), challenge_id uuid not null references public.footballino_challenges(id) on delete cascade,
 user_id uuid not null references auth.users(id) on delete cascade, rank integer not null check(rank between 1 and 1000),
 coins bigint not null default 0 check(coins>=0), diamonds integer not null default 0 check(diamonds>=0),
 created_at timestamptz not null default now(), unique(challenge_id,user_id), unique(challenge_id,rank)
);
create index if not exists footballino_challenge_awards_user_idx on public.footballino_challenge_awards(user_id,created_at desc);
alter table public.footballino_challenge_awards enable row level security;
revoke all on public.footballino_challenge_awards from anon,authenticated;
grant select on public.footballino_challenge_awards to authenticated;
drop policy if exists "users read own challenge awards" on public.footballino_challenge_awards;
create policy "users read own challenge awards" on public.footballino_challenge_awards for select to authenticated using(user_id=(select auth.uid()) or (auth.jwt()->'app_metadata'->>'role')='admin');
create unique index if not exists footballino_wallet_transactions_challenge_once on public.footballino_wallet_transactions(user_id,source,source_id) where source in ('challenge','channel_challenge') and source_id is not null;
drop policy if exists "users join active app challenges" on public.footballino_challenge_entries;
create policy "users join active app challenges" on public.footballino_challenge_entries for insert to authenticated with check(user_id=(select auth.uid()) and exists(select 1 from public.footballino_challenges c where c.id=challenge_id and c.scope='app' and c.status in ('scheduled','active') and now() between c.starts_at and c.ends_at));
create schema if not exists private; revoke all on schema private from public,anon; grant usage on schema private to authenticated;
CREATE OR REPLACE FUNCTION private.footballino_admin_finalize_challenge(p_challenge_id uuid, p_winner_user_ids uuid[] DEFAULT NULL::uuid[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public', 'auth'
AS $function$
declare
  v_challenge public.footballino_challenges%rowtype;
  v_message public.messenger_messages%rowtype;
  v_winner_ids uuid[];
  v_user_id uuid;
  v_rank integer;
  v_coins bigint;
  v_diamonds integer;
  v_award_id uuid;
  v_winners jsonb := '[]'::jsonb;
  v_entry_kind text;
  v_mode text;
begin
  if auth.uid() is null
     or lower(coalesce(auth.jwt()->>'email','')) <> 'alireza84kurd@gmail.com'
     or coalesce(auth.jwt()->'app_metadata'->>'role','') <> 'admin'
     or coalesce(auth.jwt()->'app_metadata'->>'is_admin','false') <> 'true' then
    raise exception 'فقط مدیر اصلی فوتبالینو اجازه نهایی‌کردن چالش را دارد';
  end if;

  select * into v_challenge from public.footballino_challenges
  where id=p_challenge_id for update;
  if not found then raise exception 'چالش پیدا نشد'; end if;
  if v_challenge.status not in ('active','paused','scheduled') then
    raise exception 'وضعیت این چالش اجازه انتخاب برنده را نمی‌دهد';
  end if;
  v_mode:=coalesce(v_challenge.scoring_rules->>'winner_mode','score');

  if v_challenge.scope='app' then
    if p_winner_user_ids is null or cardinality(p_winner_user_ids)=0 then
      if v_mode='manual' then raise exception 'این چالش به انتخاب دستی برنده نیاز دارد'; end if;
      select array_agg(user_id order by
        case when v_mode='random' then random() end,
        case when v_mode='score' then score else 0 end desc,
        submitted_at asc)
      into v_winner_ids
      from (
        select user_id,score,submitted_at
        from public.footballino_challenge_entries
        where challenge_id=p_challenge_id and entry_status in ('submitted','approved')
        order by
          case when v_mode='random' then random() end,
          case when v_mode='score' then score else 0 end desc,
          submitted_at asc
        limit v_challenge.winners_count
      ) q;
    else v_winner_ids:=p_winner_user_ids; end if;

    if coalesce(cardinality(v_winner_ids),0)=0 then raise exception 'شرکت‌کننده‌ای برای انتخاب وجود ندارد'; end if;
    if cardinality(v_winner_ids)>v_challenge.winners_count then raise exception 'تعداد برندگان از ظرفیت چالش بیشتر است'; end if;
    if (select count(distinct x) from unnest(v_winner_ids) x)<>cardinality(v_winner_ids) then raise exception 'یک کاربر را دوبار انتخاب کرده‌ای'; end if;
    if exists(select 1 from unnest(v_winner_ids) x where not exists(
      select 1 from public.footballino_challenge_entries e
      where e.challenge_id=p_challenge_id and e.user_id=x and e.entry_status in ('submitted','approved')
    )) then raise exception 'همه برندگان باید از شرکت‌کنندگان معتبر چالش باشند'; end if;
  else
    if v_challenge.channel_message_id is null then raise exception 'پیام کانال به این چالش متصل نیست'; end if;
    select * into v_message from public.messenger_messages where id=v_challenge.channel_message_id for update;
    if not found then raise exception 'پیام کانال پیدا نشد'; end if;
    v_entry_kind:=case when v_challenge.challenge_type='raffle' then 'raffle' else 'challenge' end;

    if p_winner_user_ids is null or cardinality(p_winner_user_ids)=0 then
      if v_mode='manual' then raise exception 'این چالش به انتخاب دستی برنده نیاز دارد'; end if;
      if v_mode='vote' then
        select array_agg(user_id order by votes desc,submitted_at asc) into v_winner_ids
        from (
          select e.user_id,count(v.id) votes,min(e.created_at) submitted_at
          from public.messenger_post_entries e
          left join public.messenger_challenge_votes v on v.message_id=e.message_id and v.candidate_id=e.user_id
          where e.message_id=v_challenge.channel_message_id and e.entry_kind=v_entry_kind
          group by e.user_id order by count(v.id) desc,min(e.created_at) asc
          limit v_challenge.winners_count
        ) q;
      elsif v_mode='random' or v_challenge.challenge_type='raffle' then
        select array_agg(user_id order by random()) into v_winner_ids
        from (
          select user_id from (
            select e.user_id from public.messenger_post_entries e
            cross join lateral generate_series(1,greatest(1,e.tickets_count)) ticket(n)
            where e.message_id=v_challenge.channel_message_id and e.entry_kind=v_entry_kind
          ) weighted
          group by user_id order by min(random()) limit v_challenge.winners_count
        ) q;
      else
        select array_agg(user_id order by created_at asc) into v_winner_ids
        from (
          select user_id,min(created_at) created_at
          from public.messenger_post_entries
          where message_id=v_challenge.channel_message_id and entry_kind=v_entry_kind
          group by user_id order by min(created_at) asc
          limit v_challenge.winners_count
        ) q;
      end if;
    else v_winner_ids:=p_winner_user_ids; end if;

    if coalesce(cardinality(v_winner_ids),0)=0 then raise exception 'شرکت‌کننده‌ای برای انتخاب وجود ندارد'; end if;
    if cardinality(v_winner_ids)>v_challenge.winners_count then raise exception 'تعداد برندگان از ظرفیت چالش بیشتر است'; end if;
    if (select count(distinct x) from unnest(v_winner_ids) x)<>cardinality(v_winner_ids) then raise exception 'یک کاربر را دوبار انتخاب کرده‌ای'; end if;
    if exists(select 1 from unnest(v_winner_ids) x where not exists(
      select 1 from public.messenger_post_entries e
      where e.message_id=v_challenge.channel_message_id and e.entry_kind=v_entry_kind and e.user_id=x
    )) then raise exception 'همه برندگان باید از شرکت‌کنندگان رویداد کانال باشند'; end if;
  end if;

  for v_user_id,v_rank in
    select x,ordinality::integer from unnest(v_winner_ids) with ordinality as t(x,ordinality)
  loop
    v_coins:=0;v_diamonds:=0;
    select coalesce((p->>'coins')::bigint,0),coalesce((p->>'diamonds')::integer,0)
      into v_coins,v_diamonds
    from jsonb_array_elements(coalesce(v_challenge.prize_rules,'[]'::jsonb)) p
    where coalesce((p->>'rank')::integer,0)=v_rank limit 1;
    v_coins:=coalesce(v_coins,0);v_diamonds:=coalesce(v_diamonds,0);

    insert into public.footballino_challenge_awards(challenge_id,user_id,rank,coins,diamonds)
    values(p_challenge_id,v_user_id,v_rank,v_coins,v_diamonds)
    returning id into v_award_id;

    if v_coins>0 or v_diamonds>0 then
      insert into public.player_wallets(user_id,coins,diamonds,updated_at)
      values(v_user_id,v_coins,v_diamonds,now())
      on conflict(user_id) do update set
        coins=public.player_wallets.coins+excluded.coins,
        diamonds=public.player_wallets.diamonds+excluded.diamonds,
        updated_at=now();
      insert into public.footballino_wallet_transactions(user_id,source,source_id,coins_delta,diamonds_delta,description)
      values(v_user_id,case when v_challenge.scope='channel' then 'channel_challenge' else 'challenge' end,
        v_award_id,v_coins,v_diamonds,'جایزه رتبه '||v_rank||' در چالش: '||v_challenge.title);
    end if;

    if v_challenge.scope='channel' then
      insert into public.messenger_event_winners(message_id,user_id,prize_diamonds)
      values(v_challenge.channel_message_id,v_user_id,v_diamonds)
      on conflict(message_id,user_id) do nothing;
    end if;
    v_winners:=v_winners||jsonb_build_array(jsonb_build_object(
      'user_id',v_user_id,'rank',v_rank,'coins',v_coins,'diamonds',v_diamonds
    ));
  end loop;

  if v_challenge.scope='app' then
    update public.footballino_challenge_entries
    set entry_status=case when user_id=any(v_winner_ids) then 'winner' else 'rejected' end,
        reviewed_at=now()
    where challenge_id=p_challenge_id;
  else
    update public.messenger_messages
    set payload=coalesce(payload,'{}'::jsonb)||jsonb_build_object(
      'status','drawn','winner_mode','footballino_admin','winners',v_winners,'drawn_at',now()
    )
    where id=v_challenge.channel_message_id;
  end if;

  update public.footballino_challenges set status='completed',updated_at=now() where id=p_challenge_id;
  return jsonb_build_object('challenge_id',p_challenge_id,'winners',v_winners,'status','completed');
end;
$function$

revoke all on function private.footballino_admin_finalize_challenge(uuid,uuid[]) from public,anon; grant execute on function private.footballino_admin_finalize_challenge(uuid,uuid[]) to authenticated;
CREATE OR REPLACE FUNCTION public.footballino_admin_finalize_challenge(p_challenge_id uuid, p_winner_user_ids uuid[] DEFAULT NULL::uuid[])
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO 'pg_catalog', 'public', 'private'
AS $function$
  select private.footballino_admin_finalize_challenge(p_challenge_id,p_winner_user_ids);
$function$

revoke all on function public.footballino_admin_finalize_challenge(uuid,uuid[]) from public,anon; grant execute on function public.footballino_admin_finalize_challenge(uuid,uuid[]) to authenticated;
CREATE OR REPLACE FUNCTION private.footballino_admin_update_channel_challenge(p_challenge_id uuid, p_title text, p_description text, p_starts_at timestamp with time zone, p_ends_at timestamp with time zone, p_scoring_rules jsonb, p_prize_rules jsonb, p_winners_count integer, p_ticket_cost integer DEFAULT 0, p_max_tickets integer DEFAULT 1)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public', 'auth'
AS $function$
declare v_challenge public.footballino_challenges%rowtype; v_status text; v_total_diamonds integer; v_body text;
begin
 if auth.uid() is null or lower(coalesce(auth.jwt()->>'email',''))<>'alireza84kurd@gmail.com'
   or coalesce(auth.jwt()->'app_metadata'->>'role','')<>'admin'
   or coalesce(auth.jwt()->'app_metadata'->>'is_admin','false')<>'true' then
   raise exception 'فقط مدیر اصلی فوتبالینو اجازه ویرایش این چالش را دارد';
 end if;
 if char_length(btrim(coalesce(p_title,''))) not between 3 and 100 then raise exception 'عنوان چالش معتبر نیست'; end if;
 if p_starts_at is null or p_ends_at is null or p_ends_at<=p_starts_at then raise exception 'زمان چالش معتبر نیست'; end if;
 if p_winners_count not between 1 and 100 then raise exception 'تعداد برندگان معتبر نیست'; end if;
 if jsonb_typeof(coalesce(p_prize_rules,'[]'::jsonb))<>'array' or jsonb_array_length(coalesce(p_prize_rules,'[]'::jsonb))<p_winners_count then raise exception 'برای همه رتبه‌ها باید جایزه تعریف شود'; end if;
 select * into v_challenge from public.footballino_challenges where id=p_challenge_id for update;
 if not found or v_challenge.scope<>'channel' or v_challenge.channel_message_id is null then raise exception 'چالش کانال پیدا نشد'; end if;
 if v_challenge.status in ('completed','cancelled','paused') then raise exception 'برای ویرایش، ابتدا چالش را ادامه بده'; end if;
 v_status:=case when p_starts_at>now() then 'scheduled' else 'active' end;
 v_total_diamonds:=coalesce((select sum((p->>'diamonds')::integer) from jsonb_array_elements(p_prize_rules) p),0);
 v_body:='🏆 '||btrim(p_title)||E'\n\n'||coalesce(p_description,'')||E'\n\nمهلت شرکت: '||to_char(p_ends_at,'YYYY-MM-DD HH24:MI')||E'\n\nجوایز: '||
 coalesce((select string_agg('رتبه '||(p->>'rank')||': '||(p->>'diamonds')||' الماس + '||(p->>'coins')||' سکه',' | ' order by (p->>'rank')::integer) from jsonb_array_elements(p_prize_rules) p),'');
 update public.footballino_challenges set title=btrim(p_title),description=coalesce(p_description,''),starts_at=p_starts_at,ends_at=p_ends_at,
 status=v_status,scoring_rules=coalesce(p_scoring_rules,'{}'::jsonb),prize_rules=p_prize_rules,winners_count=p_winners_count,updated_at=now()
 where id=p_challenge_id;
 update public.messenger_messages set body=v_body,payload=coalesce(payload,'{}'::jsonb)||jsonb_build_object(
 'status','open','starts_at',p_starts_at,'ends_at',p_ends_at,'winner_count',p_winners_count,'prize_diamonds',v_total_diamonds,
 'winner_mode',coalesce(p_scoring_rules->>'winner_mode','score'),'footballino_prize_rules',p_prize_rules,
 'ticket_cost',greatest(0,coalesce(p_ticket_cost,0)),'max_tickets_per_user',greatest(1,least(100,coalesce(p_max_tickets,1)))
 ) where id=v_challenge.channel_message_id;
 return jsonb_build_object('challenge_id',p_challenge_id,'status',v_status);
end;
$function$

revoke all on function private.footballino_admin_update_channel_challenge(uuid,text,text,timestamptz,timestamptz,jsonb,jsonb,integer,integer,integer) from public,anon; grant execute on function private.footballino_admin_update_channel_challenge(uuid,text,text,timestamptz,timestamptz,jsonb,jsonb,integer,integer,integer) to authenticated;
CREATE OR REPLACE FUNCTION public.footballino_admin_update_channel_challenge(p_challenge_id uuid, p_title text, p_description text, p_starts_at timestamp with time zone, p_ends_at timestamp with time zone, p_scoring_rules jsonb, p_prize_rules jsonb, p_winners_count integer, p_ticket_cost integer DEFAULT 0, p_max_tickets integer DEFAULT 1)
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO 'pg_catalog', 'public', 'private'
AS $function$ select private.footballino_admin_update_channel_challenge($1,$2,$3,$4,$5,$6,$7,$8,$9,$10); $function$

revoke all on function public.footballino_admin_update_channel_challenge(uuid,text,text,timestamptz,timestamptz,jsonb,jsonb,integer,integer,integer) from public,anon; grant execute on function public.footballino_admin_update_channel_challenge(uuid,text,text,timestamptz,timestamptz,jsonb,jsonb,integer,integer,integer) to authenticated;
CREATE OR REPLACE FUNCTION private.footballino_admin_set_challenge_status(p_challenge_id uuid, p_status text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public', 'auth'
AS $function$
declare v_challenge public.footballino_challenges%rowtype; v_message_status text; v_effective_status text;
begin
 if auth.uid() is null or lower(coalesce(auth.jwt()->>'email',''))<>'alireza84kurd@gmail.com'
   or coalesce(auth.jwt()->'app_metadata'->>'role','')<>'admin'
   or coalesce(auth.jwt()->'app_metadata'->>'is_admin','false')<>'true' then
   raise exception 'فقط مدیر اصلی فوتبالینو اجازه تغییر وضعیت چالش را دارد';
 end if;
 if p_status not in ('active','scheduled','paused','cancelled') then raise exception 'وضعیت جدید معتبر نیست'; end if;
 select * into v_challenge from public.footballino_challenges where id=p_challenge_id for update;
 if not found then raise exception 'چالش پیدا نشد'; end if;
 if v_challenge.status in ('completed','cancelled') then raise exception 'چالش پایان‌یافته یا لغوشده قابل تغییر نیست'; end if;
 v_effective_status:=case when p_status='active' and v_challenge.starts_at>now() then 'scheduled' else p_status end;
 update public.footballino_challenges set status=v_effective_status,updated_at=now() where id=p_challenge_id;
 if v_challenge.scope='channel' and v_challenge.channel_message_id is not null then
   v_message_status:=case when v_effective_status in ('active','scheduled') then 'open' else v_effective_status end;
   update public.messenger_messages set payload=coalesce(payload,'{}'::jsonb)||jsonb_build_object('status',v_message_status)
   where id=v_challenge.channel_message_id;
 end if;
 return jsonb_build_object('challenge_id',p_challenge_id,'status',v_effective_status);
end;
$function$

revoke all on function private.footballino_admin_set_challenge_status(uuid,text) from public,anon; grant execute on function private.footballino_admin_set_challenge_status(uuid,text) to authenticated;
CREATE OR REPLACE FUNCTION public.footballino_admin_set_challenge_status(p_challenge_id uuid, p_status text)
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO 'pg_catalog', 'public', 'private'
AS $function$ select private.footballino_admin_set_challenge_status($1,$2); $function$

revoke all on function public.footballino_admin_set_challenge_status(uuid,text) from public,anon; grant execute on function public.footballino_admin_set_challenge_status(uuid,text) to authenticated;
CREATE OR REPLACE FUNCTION public.messenger_join_challenge(p_message_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
declare v_uid uuid:=auth.uid(); v_msg public.messenger_messages%rowtype; v_count integer; v_cap integer;
begin
 if v_uid is null then raise exception 'ورود به حساب لازم است'; end if;
 select m.* into v_msg from public.messenger_messages m join public.messenger_conversations c on c.id=m.conversation_id
 where m.id=p_message_id and m.content_type='challenge' and c.kind='official' for update of m;
 if not found or coalesce(v_msg.payload->>'status','open')<>'open' then raise exception 'چالش فعال نیست'; end if;
 if nullif(v_msg.payload->>'starts_at','') is not null and (v_msg.payload->>'starts_at')::timestamptz>now() then raise exception 'هنوز زمان شروع چالش نرسیده'; end if;
 if nullif(v_msg.payload->>'ends_at','') is not null and (v_msg.payload->>'ends_at')::timestamptz<=now() then raise exception 'مهلت چالش تمام شده'; end if;
 if exists(select 1 from public.footballino_challenges fc where fc.channel_message_id=p_message_id)
   and not exists(select 1 from public.footballino_challenges fc where fc.channel_message_id=p_message_id and fc.status in ('scheduled','active') and now() between fc.starts_at and fc.ends_at)
 then raise exception 'این چالش متوقف یا لغو شده است'; end if;
 select count(*) into v_count from public.messenger_post_entries where message_id=p_message_id and entry_kind='challenge';
 v_cap:=coalesce(nullif(v_msg.payload->>'max_participants','')::integer,0);
 if v_cap>0 and v_count>=v_cap and not exists(select 1 from public.messenger_post_entries where message_id=p_message_id and user_id=v_uid) then raise exception 'ظرفیت چالش تکمیل شده'; end if;
 insert into public.messenger_post_entries(message_id,user_id,entry_kind) values(p_message_id,v_uid,'challenge')
 on conflict(message_id,user_id) do nothing;
 return jsonb_build_object('joined',true,'participants',v_count+1);
end;
$function$

CREATE OR REPLACE FUNCTION public.buy_raffle_tickets(p_message_id uuid, p_ticket_count integer DEFAULT 1)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
declare v_uid uuid:=auth.uid(); v_msg public.messenger_messages%rowtype; v_cost integer; v_total integer; v_cap integer; v_people integer; v_wallet integer;
begin
 if v_uid is null then raise exception 'ورود به حساب لازم است'; end if;
 if p_ticket_count not between 1 and 100 then raise exception 'تعداد بلیت معتبر نیست'; end if;
 select m.* into v_msg from public.messenger_messages m join public.messenger_conversations c on c.id=m.conversation_id
 where m.id=p_message_id and m.content_type='raffle' and c.kind='official' for update of m;
 if not found or coalesce(v_msg.payload->>'status','open')<>'open' then raise exception 'قرعه‌کشی فعال نیست'; end if;
 if nullif(v_msg.payload->>'starts_at','') is not null and (v_msg.payload->>'starts_at')::timestamptz>now() then raise exception 'هنوز زمان شروع قرعه‌کشی نرسیده'; end if;
 if nullif(v_msg.payload->>'ends_at','') is not null and (v_msg.payload->>'ends_at')::timestamptz<=now() then raise exception 'مهلت قرعه‌کشی تمام شده'; end if;
 if exists(select 1 from public.footballino_challenges fc where fc.channel_message_id=p_message_id)
   and not exists(select 1 from public.footballino_challenges fc where fc.channel_message_id=p_message_id and fc.status in ('scheduled','active') and now() between fc.starts_at and fc.ends_at)
 then raise exception 'این قرعه‌کشی متوقف یا لغو شده است'; end if;
 v_cost:=greatest(0,coalesce((v_msg.payload->>'ticket_cost')::integer,0));
 v_cap:=coalesce((v_msg.payload->>'max_tickets_per_user')::integer,100);
 select coalesce(tickets_count,0) into v_total from public.messenger_post_entries where message_id=p_message_id and user_id=v_uid for update;
 v_total:=coalesce(v_total,0);
 if v_total+p_ticket_count>v_cap then raise exception 'از سقف بلیت مجاز بیشتر است'; end if;
 v_people:=coalesce((select count(*) from public.messenger_post_entries where message_id=p_message_id and entry_kind='raffle'),0);
 if coalesce((v_msg.payload->>'max_participants')::integer,0)>0 and v_total=0 and v_people>=(v_msg.payload->>'max_participants')::integer then raise exception 'ظرفیت قرعه‌کشی تکمیل شده'; end if;
 update public.player_wallets set diamonds=diamonds-(v_cost*p_ticket_count),updated_at=now()
 where user_id=v_uid and diamonds>=v_cost*p_ticket_count returning diamonds into v_wallet;
 if not found then raise exception 'الماس کافی نیست'; end if;
 insert into public.messenger_post_entries(message_id,user_id,entry_kind,tickets_count)
 values(p_message_id,v_uid,'raffle',p_ticket_count)
 on conflict(message_id,user_id) do update set tickets_count=public.messenger_post_entries.tickets_count+excluded.tickets_count;
 return jsonb_build_object('tickets',v_total+p_ticket_count,'diamonds_left',v_wallet);
end;
$function$

CREATE OR REPLACE FUNCTION public.messenger_auto_finalize_expired()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
declare v_msg public.messenger_messages%rowtype; v_count integer; v_prize integer; v_winners jsonb; v_done integer:=0;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 for v_msg in
  select m.* from public.messenger_messages m join public.messenger_conversations c on c.id=m.conversation_id
  where c.kind='official' and m.content_type in ('challenge','raffle')
   and coalesce(m.payload->>'status','open')='open'
   and nullif(m.payload->>'ends_at','') is not null
   and (m.payload->>'ends_at')::timestamptz<=now()
   and not exists(select 1 from public.footballino_challenges fc where fc.channel_message_id=m.id)
  order by m.created_at for update of m skip locked
 loop
  v_count:=greatest(1,least(100,coalesce((v_msg.payload->>'winner_count')::integer,1)));
  v_prize:=greatest(0,coalesce((v_msg.payload->>'prize_diamonds')::integer,0));
  if v_msg.content_type='challenge' then
   with picked as (
    select e.user_id from public.messenger_post_entries e where e.message_id=v_msg.id and e.entry_kind='challenge' order by random() limit v_count
   ), ins as (
    insert into public.messenger_event_winners(message_id,user_id,prize_diamonds)
    select v_msg.id,user_id,floor(v_prize::numeric/greatest(1,(select count(*) from picked)))::int from picked
    on conflict(message_id,user_id) do nothing returning user_id,prize_diamonds
   ), paid as (
    insert into public.player_wallets(user_id,diamonds,coins,updated_at)
    select user_id,prize_diamonds,0,now() from ins where prize_diamonds>0
    on conflict(user_id) do update set diamonds=public.player_wallets.diamonds+excluded.diamonds,updated_at=now()
    returning user_id
   ) select coalesce(jsonb_agg(jsonb_build_object('user_id',user_id,'prize_diamonds',prize_diamonds)),'[]'::jsonb) into v_winners from ins;
  else
   with expanded as (
    select e.user_id from public.messenger_post_entries e cross join lateral generate_series(1,greatest(1,e.tickets_count)) ticket(n)
    where e.message_id=v_msg.id and e.entry_kind='raffle'
   ), picked as (
    select user_id from expanded group by user_id order by min(random()) limit v_count
   ), ins as (
    insert into public.messenger_event_winners(message_id,user_id,prize_diamonds)
    select v_msg.id,user_id,floor(v_prize::numeric/greatest(1,(select count(*) from picked)))::int from picked
    on conflict(message_id,user_id) do nothing returning user_id,prize_diamonds
   ), paid as (
    insert into public.player_wallets(user_id,diamonds,coins,updated_at)
    select user_id,prize_diamonds,0,now() from ins where prize_diamonds>0
    on conflict(user_id) do update set diamonds=public.player_wallets.diamonds+excluded.diamonds,updated_at=now()
    returning user_id
   ) select coalesce(jsonb_agg(jsonb_build_object('user_id',user_id,'prize_diamonds',prize_diamonds)),'[]'::jsonb) into v_winners from ins;
  end if;
  update public.messenger_messages set payload=coalesce(payload,'{}'::jsonb)||jsonb_build_object(
   'status',case when v_winners='[]'::jsonb then 'closed_no_winners' else 'drawn' end,'winners',v_winners,'drawn_at',now()
  ) where id=v_msg.id;
  v_done:=v_done+1;
 end loop;
 return v_done;
end;
$function$

