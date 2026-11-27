-- Add room-scoped finds and settings while preserving existing unroomed clients.
begin;
create table if not exists vichop.rooms (
 id uuid primary key default gen_random_uuid(), key_hash text not null unique,
 settings jsonb not null default '{"minLevel":1,"maxLevel":20,"onlyGifted":false,"maxInServer":5,"hopDelay":4}'::jsonb,
 created_at timestamptz not null default clock_timestamp()
);
alter table vichop.devices add column if not exists room_id uuid references vichop.rooms(id);
alter table vichop.devices add column if not exists account_name text;
alter table vichop.devices add column if not exists current_job_id uuid;
alter table vichop.devices add column if not exists state text;
alter table vichop.jobs add column if not exists room_id uuid references vichop.rooms(id);
alter table vichop.jobs add column if not exists gifted boolean not null default false;
create index if not exists jobs_room_queue on vichop.jobs(room_id,published_at) where status='queued';
revoke all on vichop.rooms from public,anon,authenticated;

create or replace function public.vichop_join_room(p_setup_key text,p_role text,p_device_id text,p_user_id text,p_token text,p_room_key text,p_account_name text default '')
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb; room uuid; device uuid; normalized text;
begin
 normalized:=lower(btrim(p_room_key));
 if normalized is null or normalized !~ '^[a-z0-9][a-z0-9 _-]{2,63}$' then
  return jsonb_build_object('ok',false,'error','invalid_room_key');
 end if;
 result:=public.vichop_enroll(p_setup_key,p_role,p_device_id,p_user_id,p_token);
 if not coalesce((result->>'ok')::boolean,false)then return result;end if;
 device:=(result->>'deviceId')::uuid;
 insert into vichop.rooms(key_hash)values(encode(sha256(convert_to(normalized,'UTF8')),'hex'))
 on conflict(key_hash)do update set key_hash=excluded.key_hash returning id into room;
 if exists(select 1 from vichop.devices where id=device and room_id is not null and room_id<>room)then
  return jsonb_build_object('ok',false,'error','identity_belongs_to_other_room');
 end if;
 update vichop.devices set room_id=room,account_name=left(p_account_name,40)where id=device;
 return result||jsonb_build_object('roomId',room);
end;$$;
revoke all on function public.vichop_join_room(text,text,text,text,text,text,text)from public;
grant execute on function public.vichop_join_room(text,text,text,text,text,text,text)to anon,authenticated;

-- Patch the installed durable gateway, retaining its complete receipt handling.
do $patch$
declare body text;
begin
 body:=pg_get_functiondef('public.vichop_rpc(text,text,jsonb)'::regprocedure);
 if position('d.room_id' in body)=0 then
  body:=replace(body,'where role=''searcher'' and enabled and seen_at>t-interval ''120 seconds''', 'where role=''searcher'' and room_id is not distinct from d.room_id and enabled and seen_at>t-interval ''120 seconds''');
  body:=replace(body,'or (d.role=''killer'' and p_op in (''allocate'',''discovery'',''publish'',''depart'',''cancel_depart''))','or (d.role=''killer'' and d.room_id is null and p_op in (''allocate'',''discovery'',''publish'',''depart'',''cancel_depart''))');
  body:=replace(body,'insert into vichop.jobs(job_id,searcher_id,level,published_at,observed_at,expires_at)', 'insert into vichop.jobs(job_id,searcher_id,level,published_at,observed_at,expires_at,room_id,slot_ready_at,gifted)');
  body:=replace(body,'values(current_job,d.id,(p_args->>''level'')::integer,t,t,t+interval ''90 seconds'')', 'values(current_job,d.id,(p_args->>''level'')::integer,t,t,t+interval ''90 seconds'',d.room_id,case when coalesce((p_args->>''hold'')::boolean,false)then t else null end,coalesce((p_args->>''gifted'')::boolean,false))');
  body:=replace(body,'select * into j from vichop.jobs where status=''queued'' and expires_at>t', 'select * into j from vichop.jobs where status=''queued'' and expires_at>t and room_id is not distinct from d.room_id and (nullif(p_args->>''eventId'','''') is null or event_id=(p_args->>''eventId'')::uuid)');
  body:=replace(body,'and c.max_players>c.playing', 'and c.max_players>c.playing');
  -- Discoveries remain shared, but each allocation can enforce a lower population cap.
  body:=replace(body,'where c.discovered_at', 'where c.playing<least(6,greatest(1,coalesce((p_args->>''maxInServer'')::integer,6))) and c.discovered_at');
  body:=replace(body,'''level'',j.level','''level'',j.level,''gifted'',j.gifted');
  execute body;
 end if;
end;$patch$;

create or replace function public.vichop_room(p_token text,p_args jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare d vichop.devices%rowtype; r vichop.rooms%rowtype; config jsonb; peers jsonb; arrived boolean:=false; j vichop.jobs%rowtype;
begin
 select * into d from vichop.devices where enabled and token_hash=encode(sha256(convert_to(p_token,'UTF8')),'hex')for update;
 if not found then return jsonb_build_object('ok',false,'error','unauthorized');end if;
 if d.room_id is null then return jsonb_build_object('ok',false,'error','room_required');end if;
 if octet_length(p_args::text)>8192 then return jsonb_build_object('ok',false,'error','invalid_arguments');end if;
 update vichop.devices set seen_at=clock_timestamp(),current_job_id=nullif(p_args->>'jobId','')::uuid,state=left(coalesce(p_args->>'state','Ready'),48)where id=d.id;
 if p_args ? 'settings' then
  if d.role<>'killer'then return jsonb_build_object('ok',false,'error','forbidden');end if;
  config:=p_args->'settings';
  if jsonb_typeof(config)<>'object' or not ((config->>'minLevel')::integer between 1 and 30)
    or not ((config->>'maxLevel')::integer between (config->>'minLevel')::integer and 30)
    or not ((config->>'maxInServer')::integer between 1 and 6)
    or not ((config->>'hopDelay')::numeric between 4 and 30) or jsonb_typeof(config->'onlyGifted')<>'boolean' then
    return jsonb_build_object('ok',false,'error','invalid_settings');
  end if;
  if not(config ?& array['minLevel','maxLevel','maxInServer','hopDelay','onlyGifted'])then return jsonb_build_object('ok',false,'error','invalid_settings');end if;
  update vichop.rooms set settings=jsonb_build_object('minLevel',(config->>'minLevel')::integer,'maxLevel',(config->>'maxLevel')::integer,'maxInServer',(config->>'maxInServer')::integer,'hopDelay',(config->>'hopDelay')::numeric,'onlyGifted',(config->>'onlyGifted')::boolean)where id=d.room_id;
 end if;
 select * into r from vichop.rooms where id=d.room_id;
 select coalesce(jsonb_agg(jsonb_build_object('name',coalesce(account_name,label),'role',role,'state',state,'jobId',current_job_id,'seenAt',floor(extract(epoch from seen_at)))),'[]'::jsonb)into peers
 from (select * from vichop.devices where enabled and room_id=d.room_id and seen_at>clock_timestamp()-interval '90 seconds' order by role,account_name limit 50)q;
 if p_args ? 'eventId' then
  select * into j from vichop.jobs where event_id=(p_args->>'eventId')::uuid and searcher_id=d.id and room_id=d.room_id;
  if found then
   arrived:=exists(select 1 from vichop.devices where id=j.claimed_by and current_job_id=j.job_id and seen_at>clock_timestamp()-interval '20 seconds');
  end if;
 end if;
 return jsonb_build_object('ok',true,'roomId',d.room_id,'settings',r.settings,'peers',peers,'arrived',arrived);
exception when invalid_text_representation or numeric_value_out_of_range then return jsonb_build_object('ok',false,'error','invalid_arguments');
end;$$;
revoke all on function public.vichop_room(text,jsonb)from public;
grant execute on function public.vichop_room(text,jsonb)to anon,authenticated;
commit;
