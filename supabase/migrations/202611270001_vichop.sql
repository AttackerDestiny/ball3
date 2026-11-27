-- Vichop v2: one transactional RPC, no client table access.
-- Run as the database owner. Device secrets are provisioned separately.
begin;

create schema if not exists vichop;
revoke all on schema vichop from public, anon, authenticated;
alter default privileges in schema vichop revoke all on tables from public, anon, authenticated;
alter default privileges in schema vichop revoke execute on functions from public, anon, authenticated;

create table vichop.devices (
  id uuid primary key default gen_random_uuid(),
  label text not null check (length(label) between 1 and 80),
  role text not null check (role in ('searcher','killer')),
  token_hash text unique not null,
  enabled boolean not null default true,
  seen_at timestamptz not null default '-infinity'
);
create table vichop.reservations (
  job_id uuid primary key,
  device_id uuid not null references vichop.devices(id),
  token uuid not null default gen_random_uuid(),
  is_current boolean not null default false,
  departing boolean not null default false,
  expires_at timestamptz not null
);
create index reservations_device on vichop.reservations(device_id, is_current);
create index reservations_expiry on vichop.reservations(expires_at);
create table vichop.visits (
  device_id uuid not null references vichop.devices(id),
  job_id uuid not null,
  visited_at timestamptz not null,
  primary key(device_id,job_id)
);
create index visits_expiry on vichop.visits(visited_at);
create table vichop.fleet_visits (
  job_id uuid primary key,
  visited_at timestamptz not null
);
create index fleet_visits_expiry on vichop.fleet_visits(visited_at);
create table vichop.candidates (
  job_id uuid primary key,
  playing integer not null check (playing between 0 and 1000),
  max_players integer not null check (max_players between 1 and 1000),
  discovered_at timestamptz not null
);
create index candidates_expiry on vichop.candidates(discovered_at);
create table vichop.control (
  singleton boolean primary key default true check (singleton),
  discovery_owner uuid references vichop.devices(id),
  discovery_token uuid,
  discovery_expires_at timestamptz,
  cursor text not null default '',
  cooldown_until timestamptz not null default '-infinity',
  cleanup_at timestamptz not null default '-infinity'
);
insert into vichop.control(singleton) values(true);
create table vichop.jobs (
  event_id uuid primary key default gen_random_uuid(),
  job_id uuid not null,
  searcher_id uuid not null references vichop.devices(id),
  status text not null default 'queued' check(status in ('queued','claimed','killed','failed','expired')),
  level integer check(level between 0 and 1000),
  published_at timestamptz not null,
  observed_at timestamptz not null,
  expires_at timestamptz not null,
  slot_ready_at timestamptz,
  claimed_by uuid references vichop.devices(id),
  claim_token uuid,
  claim_expires_at timestamptz,
  completed_at timestamptz,
  stingers integer check(stingers between 0 and 1000000),
  reason text
);
create unique index jobs_one_active_server on vichop.jobs(job_id) where status in ('queued','claimed');
create index jobs_queue on vichop.jobs(published_at) where status='queued';
create index jobs_queue_expiry on vichop.jobs(expires_at) where status='queued';
create index jobs_claims on vichop.jobs(claimed_by,claim_expires_at) where status='claimed';
create index jobs_claim_expiry on vichop.jobs(claim_expires_at) where status='claimed';
create index jobs_retention on vichop.jobs(completed_at);
create table vichop.requests (
  device_id uuid not null references vichop.devices(id),
  operation text not null,
  request_id text not null,
  fingerprint text not null,
  result jsonb not null,
  created_at timestamptz not null,
  primary key(device_id,operation,request_id)
);
create index requests_retention on vichop.requests(created_at);
create index requests_device_age on vichop.requests(device_id,created_at desc);
create index requests_ephemeral_retention on vichop.requests(created_at) where operation<>'outcome';
create index requests_outcome_retention on vichop.requests(created_at) where operation='outcome';
create index requests_device_ephemeral_age on vichop.requests(device_id,created_at desc) where operation<>'outcome';

-- Owner-only helper. Generate each token outside SQL/logs, minimum 32 random
-- bytes, and copy it only into that device's private autoexecute configuration.
create function vichop.provision_device(p_label text,p_role text,p_token text)
returns uuid language plpgsql set search_path='' as $$
declare v_id uuid;
begin
  if length(p_token) < 32 or length(p_token) > 512 then
    raise exception 'Device token must contain 32..512 characters';
  end if;
  insert into vichop.devices(label,role,token_hash)
  values(p_label,p_role,encode(sha256(convert_to(p_token,'UTF8')),'hex'))
  returning id into v_id;
  return v_id;
end;
$$;
revoke all on function vichop.provision_device(text,text,text) from public,anon,authenticated;

create function public.vichop_rpc(p_token text,p_op text,p_args jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  t timestamptz := clock_timestamp();
  epoch_now bigint;
  d vichop.devices%rowtype;
  r vichop.reservations%rowtype;
  prepared vichop.reservations%rowtype;
  j vichop.jobs%rowtype;
  ctl vichop.control%rowtype;
  cached vichop.requests%rowtype;
  current_job uuid;
  failed_job uuid;
  previous_job uuid;
  lease_token uuid;
  event uuid;
  candidate uuid;
  req text;
  fingerprint text;
  result jsonb;
  common jsonb;
  refill jsonb;
  payload jsonb;
  limit_count integer;
  n integer;
  outcome_stingers integer;
  old_current boolean;
  current_accepted boolean := true;
begin
  epoch_now := floor(extract(epoch from t));
  if p_token is null or length(p_token) not between 32 and 512 then
    return jsonb_build_object('ok',false,'error','unauthorized','now',epoch_now);
  end if;
  if p_args is null or jsonb_typeof(p_args) <> 'object' or octet_length(p_args::text)>65536
     or p_op is null or length(p_op)>32 then
    return jsonb_build_object('ok',false,'error','invalid_request','now',epoch_now);
  end if;
  -- Locks only this identity: retries from one phone serialize, different phones
  -- coordinate through row locks and unique reservation/job indexes below.
  select * into d from vichop.devices
   where token_hash=encode(sha256(convert_to(p_token,'UTF8')),'hex') and enabled for update;
  if not found then
    return jsonb_build_object('ok',false,'error','unauthorized','now',epoch_now);
  end if;
  -- A second concurrent invocation may have waited on this device's row.
  t := clock_timestamp();
  epoch_now := floor(extract(epoch from t));
  update vichop.devices set seen_at=t where id=d.id;
  select count(*) into n from vichop.devices where role='searcher' and enabled and seen_at>t-interval '120 seconds';
  common := jsonb_build_object('ok',true,'now',epoch_now,'activeSearchers',n);

  if p_op not in ('hello','status','allocate','discovery','publish','depart','cancel_depart','claim','renew','outcome') then
    return common || jsonb_build_object('ok',false,'error','unknown_operation');
  end if;
  if (d.role='searcher' and p_op in ('claim','outcome'))
     or (d.role='killer' and p_op in ('allocate','discovery','publish','depart','cancel_depart')) then
    return common || jsonb_build_object('ok',false,'error','forbidden');
  end if;
  if p_op in ('allocate','publish','claim','outcome') then
    req := p_args->>'requestId';
    if req is null or length(req) not between 1 and 128 then
      return common || jsonb_build_object('ok',false,'error','request_id_required');
    end if;
    fingerprint := encode(sha256(convert_to((p_args-'requestId')::text,'UTF8')),'hex');
    select * into cached from vichop.requests
     where device_id=d.id and operation=p_op and request_id=req;
    if found then
      if cached.fingerprint<>fingerprint then
        return common || jsonb_build_object('ok',false,'error','idempotency_conflict');
      end if;
      -- Result fields are stable; transport metadata must reflect this request
      -- so replaying an old outcome cannot move a phone's clock backwards.
      return cached.result || jsonb_build_object('now',epoch_now,'activeSearchers',n);
    end if;
  end if;

  -- One bounded maintenance batch per 15 seconds across the whole fleet.
  update vichop.control set cleanup_at=t where singleton and cleanup_at<t-interval '15 seconds';
  if found then
    delete from vichop.reservations where job_id in
      (select job_id from vichop.reservations where expires_at<t order by expires_at limit 100 for update skip locked);
    delete from vichop.candidates where job_id in
      (select job_id from vichop.candidates where discovered_at<t-interval '180 seconds' order by discovered_at limit 100 for update skip locked);
    delete from vichop.visits where (device_id,job_id) in
      (select device_id,job_id from vichop.visits where visited_at<t-interval '10 minutes' order by visited_at limit 100 for update skip locked);
    delete from vichop.fleet_visits where job_id in
      (select job_id from vichop.fleet_visits where visited_at<t-interval '5 minutes' order by visited_at limit 100 for update skip locked);
    update vichop.jobs set status='expired',completed_at=t,reason='lease_or_target_expired'
      where event_id in (select event_id from vichop.jobs
        where (status='queued' and expires_at<t) or (status='claimed' and claim_expires_at<t)
        limit 100 for update skip locked);
    delete from vichop.jobs where event_id in
      (select event_id from vichop.jobs where completed_at<t-interval '1 hour' order by completed_at limit 100 for update skip locked);
    delete from vichop.requests where (device_id,operation,request_id) in
      (select device_id,operation,request_id from vichop.requests where operation<>'outcome' and created_at<t-interval '1 hour'
        order by created_at limit 200 for update skip locked);
    delete from vichop.requests where (device_id,operation,request_id) in
      (select device_id,operation,request_id from vichop.requests where operation='outcome' and created_at<t-interval '30 days'
        order by created_at limit 100 for update skip locked);
  end if;

  if p_op in ('hello','status') then
    return common || jsonb_build_object('version',2,'role',d.role,'deviceId',d.id);
  elsif p_op='allocate' then
    current_job := (p_args->>'jobId')::uuid;
    previous_job := nullif(p_args->>'previousJobId','')::uuid;
    lease_token := nullif(p_args->>'reservationToken','')::uuid;
    failed_job := nullif(p_args->>'failedJobId','')::uuid;
    if current_job is null then
      return common || jsonb_build_object('ok',false,'error','job_id_required');
    end if;
    current_accepted := not coalesce((p_args->>'skipCurrent')::boolean,false);
    if current_accepted then
    select * into r from vichop.reservations where job_id=current_job for update;
    if found and r.expires_at>t then
      if r.device_id<>d.id or (lease_token is not null and r.token<>lease_token) then
        return common || jsonb_build_object('ok',false,'error','reservation_lost');
      end if;
      if r.departing then
        return common || jsonb_build_object('ok',false,'error','departure_pending');
      end if;
      old_current := r.is_current;
      update vichop.reservations set is_current=true,expires_at=t+interval '60 seconds'
        where job_id=current_job returning * into r;
    else
      -- A supplied expired token must never regain authority silently.
      if lease_token is not null then
        return common || jsonb_build_object('ok',false,'error','reservation_expired');
      end if;
      if exists(select 1 from vichop.jobs where job_id=current_job and status in ('queued','claimed'))
        or exists(select 1 from vichop.fleet_visits where job_id=current_job and visited_at>t-interval '45 seconds')
        or exists(select 1 from vichop.visits where device_id=d.id and job_id=current_job and visited_at>t-interval '10 minutes') then
        return common || jsonb_build_object('ok',false,'error','current_server_ineligible');
      end if;
      insert into vichop.reservations(job_id,device_id,is_current,expires_at)
        values(current_job,d.id,true,t+interval '60 seconds')
        on conflict(job_id) do update set device_id=excluded.device_id,token=gen_random_uuid(),is_current=true,departing=false,expires_at=excluded.expires_at
          where vichop.reservations.expires_at<=t returning * into r;
      if not found then
        return common || jsonb_build_object('ok',false,'error','reservation_lost');
      end if;
      old_current := false;
    end if;
    delete from vichop.reservations where device_id=d.id and is_current and job_id<>current_job;
    if not old_current then
      insert into vichop.visits(device_id,job_id,visited_at) values(d.id,current_job,t)
        on conflict(device_id,job_id) do update set visited_at=excluded.visited_at;
      insert into vichop.fleet_visits(job_id,visited_at) values(current_job,t)
        on conflict(job_id) do update set visited_at=excluded.visited_at;
    end if;
    end if;
    -- A failed prepared destination can be abandoned without weakening current
    -- ownership. Suppression is per-device, so one phone's teleport failure
    -- does not permanently blacklist an otherwise healthy server for the fleet.
    if failed_job is not null and failed_job<>current_job then
      delete from vichop.reservations where device_id=d.id and job_id=failed_job and not is_current;
      if found then
        insert into vichop.visits(device_id,job_id,visited_at) values(d.id,failed_job,t)
          on conflict(device_id,job_id) do update set visited_at=excluded.visited_at;
      end if;
    end if;
    select * into prepared from vichop.reservations
      where device_id=d.id and not is_current and not departing and expires_at>t and job_id<>current_job
      order by expires_at desc limit 1 for update;
    if not found then
      select c.job_id into candidate from vichop.candidates c
        where c.discovered_at>t-interval '180 seconds' and c.playing<c.max_players
          and c.job_id<>current_job and (previous_job is null or c.job_id<>previous_job)
          and not exists(select 1 from vichop.reservations s where s.job_id=c.job_id and s.expires_at>t)
          and not exists(select 1 from vichop.jobs q where q.job_id=c.job_id and q.status in ('queued','claimed'))
          and not exists(select 1 from vichop.visits v where v.device_id=d.id and v.job_id=c.job_id and v.visited_at>t-interval '10 minutes')
          and not exists(select 1 from vichop.fleet_visits f where f.job_id=c.job_id and f.visited_at>t-interval '45 seconds')
        order by c.playing,c.discovered_at desc limit 1 for update of c skip locked;
      if candidate is not null then
        insert into vichop.reservations(job_id,device_id,expires_at) values(candidate,d.id,t+interval '120 seconds')
          on conflict(job_id) do update set device_id=excluded.device_id,token=gen_random_uuid(),is_current=false,departing=false,expires_at=excluded.expires_at
            where vichop.reservations.expires_at<=t returning * into prepared;
        if found then
          delete from vichop.candidates where job_id=candidate;
        end if;
      end if;
    end if;
    refill := null;
    if (select count(*) from vichop.candidates)<35 then
      update vichop.control set discovery_owner=d.id,discovery_token=gen_random_uuid(),discovery_expires_at=t+interval '45 seconds'
        where singleton and cooldown_until<=t and (discovery_expires_at is null or discovery_expires_at<=t)
        returning * into ctl;
      if found then
        refill := jsonb_build_object('token',ctl.discovery_token,'cursor',ctl.cursor);
      end if;
    end if;
    result := common || jsonb_build_object('jobId',prepared.job_id,'token',prepared.token,
      'expiresAt',floor(extract(epoch from prepared.expires_at)),
      'reservationToken',r.token,'reservationExpiresAt',floor(extract(epoch from r.expires_at)),
      'currentAccepted',current_accepted,'refill',refill);
  elsif p_op='discovery' then
    lease_token := (p_args->>'token')::uuid;
    payload := coalesce(p_args->'candidates','[]'::jsonb);
    if jsonb_typeof(payload)<>'array' or jsonb_array_length(payload)>200
      or length(coalesce(p_args->>'cursor',''))>2048
      or coalesce((p_args->>'cooldownSeconds')::integer,0) not between 0 and 300 then
      return common || jsonb_build_object('ok',false,'error','invalid_discovery');
    end if;
    select * into ctl from vichop.control where singleton for update;
    if ctl.discovery_owner is distinct from d.id or ctl.discovery_token is distinct from lease_token or ctl.discovery_expires_at<=t then
      return common || jsonb_build_object('ok',false,'error','discovery_lease_lost');
    end if;
    limit_count := greatest(0,500-(select count(*)::integer from vichop.candidates));
    -- Validate the entire submitted batch before writing any row.
    if exists(select 1 from jsonb_array_elements(payload) e
      where jsonb_typeof(e)<>'object' or (e->>'jobId') is null
        or (e->>'playing') is null or (e->>'maxPlayers') is null
        or (e->>'playing')::integer not between 0 and 1000
        or (e->>'maxPlayers')::integer not between 1 and 1000) then
      return common || jsonb_build_object('ok',false,'error','invalid_candidates');
    end if;
    insert into vichop.candidates(job_id,playing,max_players,discovered_at)
      select distinct on (x.job_id) x.job_id,x.playing,x.max_players,t
        from (select (e->>'jobId')::uuid job_id,(e->>'playing')::integer playing,(e->>'maxPlayers')::integer max_players
          from jsonb_array_elements(payload) e) x
        where x.playing<x.max_players order by x.job_id limit limit_count
      on conflict(job_id) do update set playing=excluded.playing,max_players=excluded.max_players,discovered_at=t;
    get diagnostics n=row_count;
    update vichop.control set cursor=coalesce(p_args->>'cursor',''),
      cooldown_until=t+make_interval(secs=>coalesce((p_args->>'cooldownSeconds')::integer,0)),
      discovery_owner=null,discovery_token=null,discovery_expires_at=null where singleton;
    result := common || jsonb_build_object('accepted',n);
  elsif p_op='publish' then
    current_job := (p_args->>'jobId')::uuid;
    lease_token := (p_args->>'reservationToken')::uuid;
    select * into r from vichop.reservations where job_id=current_job and device_id=d.id and token=lease_token
      and is_current and not departing and expires_at>t for update;
    if not found then
      return common || jsonb_build_object('ok',false,'error','reservation_lost');
    end if;
    update vichop.jobs set status='expired',completed_at=t where job_id=current_job
      and ((status='queued' and expires_at<=t) or (status='claimed' and claim_expires_at<=t));
    select * into j from vichop.jobs where job_id=current_job and status in ('queued','claimed') for update;
    if found then
      if j.searcher_id<>d.id then
        return common || jsonb_build_object('ok',false,'error','target_owned');
      end if;
      update vichop.jobs set observed_at=t,expires_at=t+interval '90 seconds'
        where event_id=j.event_id returning * into j;
    else
      insert into vichop.jobs(job_id,searcher_id,level,published_at,observed_at,expires_at)
        values(current_job,d.id,(p_args->>'level')::integer,t,t,t+interval '90 seconds') returning * into j;
    end if;
    result := common || jsonb_build_object('eventId',j.event_id,'expiresAt',floor(extract(epoch from j.expires_at)));
  elsif p_op in ('depart','cancel_depart') then
    current_job := (p_args->>'jobId')::uuid;
    event := nullif(p_args->>'eventId','')::uuid;
    lease_token := nullif(p_args->>'reservationToken','')::uuid;
    select * into r from vichop.reservations where job_id=current_job and device_id=d.id and expires_at>t for update;
    if not found or (lease_token is not null and r.token<>lease_token) then
      return common || jsonb_build_object('ok',false,'error','reservation_lost');
    end if;
    if event is not null then
      select * into j from vichop.jobs where event_id=event and job_id=current_job and searcher_id=d.id for update;
      if not found or j.status<>'queued' then
        return common || jsonb_build_object('ok',false,'error','target_already_claimed');
      end if;
      update vichop.jobs set slot_ready_at=case when p_op='depart' then coalesce(slot_ready_at,t+interval '3 seconds') else null end
        where event_id=event returning * into j;
    end if;
    update vichop.reservations set departing=(p_op='depart'),expires_at=t+interval '120 seconds' where job_id=current_job;
    result := common || jsonb_build_object('slotReadyAt',floor(extract(epoch from j.slot_ready_at)));
  elsif p_op='claim' then
    -- Recover an existing owned assignment instead of accumulating claims when
    -- a phone's response was lost or a script restarted with a new request ID.
    select * into j from vichop.jobs where claimed_by=d.id and status='claimed' and claim_expires_at>t
      order by published_at limit 1 for update;
    if not found then
      select * into j from vichop.jobs where status='queued' and expires_at>t
        and slot_ready_at is not null and slot_ready_at<=t
        order by published_at limit 1 for update skip locked;
      if found then
        update vichop.jobs set status='claimed',claimed_by=d.id,claim_token=gen_random_uuid(),claim_expires_at=t+interval '120 seconds'
          where event_id=j.event_id returning * into j;
      end if;
    end if;
    result := common || jsonb_build_object('jobId',j.job_id,'eventId',j.event_id,'token',j.claim_token,
      'expiresAt',floor(extract(epoch from j.claim_expires_at)),'level',j.level,'slotReadyAt',floor(extract(epoch from j.slot_ready_at)));
  elsif p_op='renew' then
    current_job := (p_args->>'jobId')::uuid;
    lease_token := (p_args->>'token')::uuid;
    event := nullif(p_args->>'eventId','')::uuid;
    if d.role='killer' then
      update vichop.jobs set claim_expires_at=t+interval '120 seconds'
        where event_id=event and job_id=current_job and status='claimed' and claimed_by=d.id
          and claim_token=lease_token and claim_expires_at>t returning * into j;
      if not found then
        return common || jsonb_build_object('ok',false,'error','claim_lost');
      end if;
      result := common || jsonb_build_object('expiresAt',floor(extract(epoch from j.claim_expires_at)));
    else
      update vichop.reservations set expires_at=t+interval '60 seconds'
        where job_id=current_job and device_id=d.id and token=lease_token and not departing and expires_at>t returning * into r;
      if not found then
        return common || jsonb_build_object('ok',false,'error','reservation_lost');
      end if;
      if nullif(p_args->>'preparedJobId','') is not null then
        update vichop.reservations set expires_at=t+interval '120 seconds'
          where job_id=(p_args->>'preparedJobId')::uuid and device_id=d.id and token=(p_args->>'preparedToken')::uuid
            and not is_current and not departing and expires_at>t returning * into prepared;
      end if;
      if event is not null then
        update vichop.jobs set observed_at=t,expires_at=t+interval '90 seconds'
          where event_id=event and job_id=current_job and searcher_id=d.id and status='queued' and slot_ready_at is null;
      end if;
      result := common || jsonb_build_object('expiresAt',floor(extract(epoch from r.expires_at)),
        'preparedRenewed',prepared.job_id is not null);
    end if;
  elsif p_op='outcome' then
    event := (p_args->>'eventId')::uuid;
    lease_token := (p_args->>'token')::uuid;
    outcome_stingers := case when coalesce((p_args->>'rewardKnown')::boolean,true)
      then (p_args->>'stingers')::integer else null end;
    if coalesce(p_args->>'status','') not in ('killed','failed') or length(coalesce(p_args->>'reason',''))>500
      or (p_args ? 'stingers' and (p_args->>'stingers')::integer not between 0 and 1000000) then
      return common || jsonb_build_object('ok',false,'error','invalid_outcome');
    end if;
    select * into j from vichop.jobs where event_id=event for update;
    if not found or j.claimed_by is distinct from d.id or j.claim_token is distinct from lease_token then
      return common || jsonb_build_object('ok',false,'error','claim_lost');
    end if;
    if j.status in ('killed','failed') then
      if j.status<>(p_args->>'status') or j.stingers is distinct from outcome_stingers
        or j.reason is distinct from nullif(p_args->>'reason','') then
        return common || jsonb_build_object('ok',false,'error','outcome_conflict');
      end if;
    elsif j.status<>'claimed' or j.claim_expires_at<=t then
      return common || jsonb_build_object('ok',false,'error','claim_lost');
    else
      update vichop.jobs set status=p_args->>'status',completed_at=t,stingers=outcome_stingers,
        reason=nullif(p_args->>'reason',''),claim_expires_at=t where event_id=event returning * into j;
    end if;
    result := common || jsonb_build_object('eventId',j.event_id,'status',j.status,
      'completedAt',floor(extract(epoch from j.completed_at)),'stingers',j.stingers);
  end if;

  if p_op in ('allocate','publish','claim','outcome')
    -- Do not cache empty queue/allocation responses: they must be retryable
    -- while preserving a successful assignment for lost-response recovery.
    and (p_op not in ('allocate','claim') or result->>'jobId' is not null) then
    insert into vichop.requests(device_id,operation,request_id,fingerprint,result,created_at)
      values(d.id,p_op,req,fingerprint,result,t);
    -- Transient receipts have a per-phone bound independent of sweep speed.
    -- Accepted outcomes are a separate 30-day recovery ledger: losing a response
    -- or staying offline must not lose an accepted kill after its job is pruned.
    if p_op<>'outcome' then
      delete from vichop.requests where device_id=d.id and operation<>'outcome' and (operation,request_id) in
        (select operation,request_id from vichop.requests where device_id=d.id and operation<>'outcome'
          order by created_at desc offset 512 limit 32);
    end if;
  end if;
  return result;
exception
  when invalid_text_representation or numeric_value_out_of_range or check_violation or not_null_violation then
    -- Exception blocks roll back every write from this invocation, including
    -- malformed batches or a bad field discovered after an earlier mutation.
    return jsonb_build_object('ok',false,'error','invalid_arguments','now',epoch_now);
end;
$$;
revoke all on all tables in schema vichop from public,anon,authenticated;
revoke all on all functions in schema vichop from public,anon,authenticated;
revoke all on function public.vichop_rpc(text,text,jsonb) from public;
grant execute on function public.vichop_rpc(text,text,jsonb) to anon,authenticated;
commit;
