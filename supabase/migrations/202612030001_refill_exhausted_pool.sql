-- Refill when the cache has entries but none can be allocated.
begin;
do $migration$
declare
    target record;
    definition text;
    changed integer := 0;
begin
    for target in
        select p.oid
        from pg_proc p join pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'public'
          and p.prokind = 'f'
          and p.proname like 'vichop%rpc%'
    loop
        definition := pg_get_functiondef(target.oid);
        if position('if (select count(*) from vichop.candidates)<35 then' in definition) > 0 then
            definition := replace(definition,
                'if (select count(*) from vichop.candidates)<35 then',
                'if prepared.job_id is null or (select count(*) from vichop.candidates)<35 then');
            execute definition;
            changed := changed + 1;
        end if;
    end loop;
    if changed = 0 then
        raise exception 'Expected Vichop allocation refill condition was not found';
    end if;
end
$migration$;
commit;
