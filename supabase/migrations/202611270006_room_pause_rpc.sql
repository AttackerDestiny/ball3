begin;
create or replace function public.vichop_room(p_token text,p_args jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare d vichop.devices%rowtype; r vichop.rooms%rowtype; config jsonb; peers jsonb; arrived boolean:=false; j vichop.jobs%rowtype;
begin
 select * into d from vichop.devices where enabled and token_hash=encode(sha256(convert_to(p_token,'UTF8')),'hex')for update;
 if not found then return jsonb_build_object('ok',false,'error','unauthorized');end if;
 if d.room_id is null then return jsonb_build_object('ok',false,'error','room_required');end if;
 if octet_length(p_args::text)>16384 then return jsonb_build_object('ok',false,'error','invalid_arguments');end if;
 update vichop.devices set seen_at=clock_timestamp(),current_job_id=nullif(p_args->>'jobId','')::uuid,state=left(coalesce(p_args->>'state','Ready'),48)where id=d.id;
 if p_args ? 'paused' then
  if jsonb_typeof(p_args->'paused')<>'boolean' then return jsonb_build_object('ok',false,'error','invalid_settings');end if;
  update vichop.rooms set settings=settings||jsonb_build_object('paused',(p_args->>'paused')::boolean)where id=d.room_id;
 end if;
 if p_args ? 'settings' then
  if d.role<>'killer'then return jsonb_build_object('ok',false,'error','forbidden');end if;
  config:=p_args->'settings';
  if jsonb_typeof(config)<>'object' or not ((config->>'minLevel')::integer between 1 and 30)
    or not ((config->>'maxLevel')::integer between (config->>'minLevel')::integer and 30)
    or not ((config->>'maxInServer')::integer between 1 and 6)
    or not ((config->>'hopDelay')::numeric between 4 and 30)
    or jsonb_typeof(config->'onlyGifted')<>'boolean' or jsonb_typeof(config->'paused')<>'boolean' then
    return jsonb_build_object('ok',false,'error','invalid_settings');
  end if;
  update vichop.rooms set settings=settings||jsonb_build_object('minLevel',(config->>'minLevel')::integer,'maxLevel',(config->>'maxLevel')::integer,'maxInServer',(config->>'maxInServer')::integer,'hopDelay',(config->>'hopDelay')::numeric,'onlyGifted',(config->>'onlyGifted')::boolean,'paused',(config->>'paused')::boolean,'windy',coalesce(config->'windy','{}'::jsonb),'sprout',coalesce(config->'sprout','{}'::jsonb),'mondo',coalesce(config->'mondo','{}'::jsonb))where id=d.room_id;
 end if;
 select * into r from vichop.rooms where id=d.room_id;
 select coalesce(jsonb_agg(jsonb_build_object('name',coalesce(account_name,label),'role',role,'state',state,'jobId',current_job_id,'seenAt',floor(extract(epoch from seen_at)))),'[]'::jsonb)into peers from (select * from vichop.devices where enabled and room_id=d.room_id and seen_at>clock_timestamp()-interval '90 seconds' order by role,account_name limit 50)q;
 if p_args ? 'eventId' then select * into j from vichop.jobs where event_id=(p_args->>'eventId')::uuid and searcher_id=d.id and room_id=d.room_id;if found then arrived:=exists(select 1 from vichop.devices where id=j.claimed_by and current_job_id=j.job_id and seen_at>clock_timestamp()-interval '20 seconds');end if;end if;
 return jsonb_build_object('ok',true,'roomId',d.room_id,'settings',r.settings,'peers',peers,'arrived',arrived);
exception when invalid_text_representation or numeric_value_out_of_range then return jsonb_build_object('ok',false,'error','invalid_arguments');
end;$$;
revoke all on function public.vichop_room(text,jsonb)from public;
grant execute on function public.vichop_room(text,jsonb)to anon,authenticated;
commit;
