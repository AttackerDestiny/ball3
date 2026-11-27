-- Private role installers enroll their own per-account device credentials.
-- Existing manually provisioned devices and their work remain unchanged.
begin;

create table if not exists vichop.installations (
  role text primary key check (role in ('searcher','killer')),
  key_hash text not null unique check (key_hash ~ '^[0-9a-f]{64}$'),
  enabled boolean not null default true,
  created_at timestamptz not null default clock_timestamp()
);
create table if not exists vichop.enrollments (
  role text not null references vichop.installations(role),
  installation_id uuid not null,
  user_id text not null check (user_id ~ '^[1-9][0-9]{0,19}$'),
  device_id uuid not null unique references vichop.devices(id),
  created_at timestamptz not null default clock_timestamp(),
  primary key (role,installation_id,user_id)
);
revoke all on vichop.installations,vichop.enrollments from public,anon,authenticated;

create or replace function public.vichop_enroll(
  p_setup_key text,p_role text,p_device_id text,p_user_id text,p_token text
)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  installation uuid;
  token_digest text;
  d vichop.devices%rowtype;
begin
  if p_setup_key is null or length(p_setup_key) not between 32 and 512 then
    return jsonb_build_object('ok',false,'error','unauthorized_setup');
  end if;
  if p_role is null or p_role not in ('searcher','killer')
    or p_device_id is null or length(p_device_id)<>36
    or p_user_id is null or p_user_id !~ '^[1-9][0-9]{0,19}$'
    or p_token is null or length(p_token) not between 32 and 512 then
    return jsonb_build_object('ok',false,'error','invalid_arguments');
  end if;
  installation := p_device_id::uuid;
  token_digest := encode(sha256(convert_to(p_token,'UTF8')),'hex');

  -- Only startup enrollment serializes on this row; normal phone RPCs do not.
  -- The lock makes simultaneous retries create exactly one device, and makes
  -- disabling/rotating a setup key take effect before subsequent enrollment.
  perform 1 from vichop.installations
    where role=p_role and enabled
      and key_hash=encode(sha256(convert_to(p_setup_key,'UTF8')),'hex')
    for update;
  if not found then
    return jsonb_build_object('ok',false,'error','unauthorized_setup');
  end if;

  select devices.* into d from vichop.enrollments e
    join vichop.devices devices on devices.id=e.device_id
    where e.role=p_role and e.installation_id=installation and e.user_id=p_user_id
    for update of devices;
  if found then
    -- Losing local state cannot silently replace a token or revive a revoked
    -- phone. The installer must preserve its original token before its request.
    if not d.enabled then
      return jsonb_build_object('ok',false,'error','device_disabled');
    end if;
    if d.token_hash<>token_digest or d.role<>p_role then
      return jsonb_build_object('ok',false,'error','token_mismatch');
    end if;
    return jsonb_build_object('ok',true,'role',d.role,'deviceId',d.id);
  end if;

  insert into vichop.devices(label,role,token_hash)
    values(p_role||'-'||p_user_id||'-'||substr(installation::text,1,8),p_role,token_digest)
    on conflict(token_hash) do nothing returning * into d;
  if not found then
    -- A copied device token must not bind a second installation/account.
    return jsonb_build_object('ok',false,'error','token_mismatch');
  end if;
  insert into vichop.enrollments(role,installation_id,user_id,device_id)
    values(p_role,installation,p_user_id,d.id);
  return jsonb_build_object('ok',true,'role',d.role,'deviceId',d.id);
exception
  when invalid_text_representation or check_violation or not_null_violation then
    return jsonb_build_object('ok',false,'error','invalid_arguments');
end;
$$;
revoke all on function public.vichop_enroll(text,text,text,text,text) from public;
grant execute on function public.vichop_enroll(text,text,text,text,text) to anon,authenticated;

commit;
