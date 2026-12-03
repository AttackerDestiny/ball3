-- Retain outcome receipts while removing reached servers from future discovery.
begin;
create table vichop.consumed_servers (
 job_id uuid primary key,
 consumed_at timestamptz not null default clock_timestamp()
);
revoke all on vichop.consumed_servers from public, anon, authenticated;
create function vichop.consume_arrived_target() returns trigger
language plpgsql security definer set search_path='' as $body$
begin
 if new.role='killer' and new.current_job_id is not null and exists(
  select 1 from vichop.jobs where job_id=new.current_job_id
   and claimed_by=new.id and status='claimed'
 ) then
  delete from vichop.consumed_servers where consumed_at<clock_timestamp()-interval '30 minutes';
  insert into vichop.consumed_servers(job_id) values(new.current_job_id)
   on conflict(job_id) do nothing;
  delete from vichop.candidates where job_id=new.current_job_id;
 end if;
 return new;
end
$body$;
create trigger consume_arrived_target after update of current_job_id on vichop.devices
 for each row execute function vichop.consume_arrived_target();
do $patch$
declare item record; body text; changes integer:=0;
begin
 for item in select p.oid from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='public' and p.prokind='f' and p.proname like 'vichop%rpc%'
 loop
  body:=pg_get_functiondef(item.oid);
  if position('elsif p_op=''publish'' then' in body)>0 then
   body:=replace(body,'elsif p_op=''publish'' then',
    'elsif p_op=''publish'' then
     if exists(select 1 from vichop.consumed_servers where job_id=(p_args->>''jobId'')::uuid
       and consumed_at>t-interval ''30 minutes'') then
      return common || jsonb_build_object(''ok'',false,''error'',''target_owned'');
     end if;');
   body:=replace(body,'where c.discovered_at>t-interval',
    'where not exists(select 1 from vichop.consumed_servers used where used.job_id=c.job_id
      and used.consumed_at>t-interval ''30 minutes'') and c.discovered_at>t-interval');
   execute body;
   changes:=changes+1;
  end if;
 end loop;
 if changes=0 then raise exception 'Allocation API not found';end if;
end
$patch$;
commit;
