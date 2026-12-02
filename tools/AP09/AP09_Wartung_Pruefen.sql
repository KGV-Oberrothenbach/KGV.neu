do $guard$
declare
  v_expected integer;
  v_guarded integer;
  v_write_triggers integer;
  v_truncate_triggers integer;
begin
  if to_regnamespace('kgv_ap09_maintenance') is null then
    raise exception 'AP09_MAINTENANCE_SCHEMA_MISSING';
  end if;
  if not exists (
    select 1 from kgv_ap09_maintenance.state
    where singleton and run_id = '__RUN_ID__' and project_ref = '__PROJECT_REF__'
  ) then
    raise exception 'AP09_MAINTENANCE_STATE_MISMATCH';
  end if;
  if not exists (select 1 from pg_event_trigger where evtname = 'kgv_ap09_maintenance_ddl_guard' and evtenabled <> 'D') then
    raise exception 'AP09_DDL_GUARD_MISSING';
  end if;
  select count(*) into v_expected from kgv_ap09_maintenance.guarded_relation;
  if v_expected <> (
    select count(*)
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname in ('public', 'auth', 'storage')
      and c.relkind in ('r', 'p')
      and not c.relispartition
      and has_table_privilege(current_user, c.oid, 'TRIGGER')
  ) then
    raise exception 'AP09_ELIGIBLE_RELATION_COVERAGE_MISMATCH';
  end if;
  select count(*) into v_guarded
  from kgv_ap09_maintenance.guarded_relation g
  join pg_class c on c.oid = g.relation_oid;
  select count(*) into v_write_triggers
  from kgv_ap09_maintenance.guarded_relation g
  join pg_trigger t on t.tgrelid = g.relation_oid
  where t.tgname = 'kgv_ap09_maintenance_write_guard' and not t.tgisinternal;
  select count(*) into v_truncate_triggers
  from kgv_ap09_maintenance.guarded_relation g
  join pg_trigger t on t.tgrelid = g.relation_oid
  where t.tgname = 'kgv_ap09_maintenance_truncate_guard' and not t.tgisinternal;
  if v_expected = 0 or v_guarded <> v_expected or v_write_triggers <> v_expected or v_truncate_triggers <> v_expected then
    raise exception 'AP09_GUARD_COVERAGE_MISMATCH';
  end if;
  if (select count(*) from kgv_ap09_maintenance.allowed_storage_object) <> __EXPECTED_ASSETS__ then
    raise exception 'AP09_STORAGE_EXCEPTION_COUNT_MISMATCH';
  end if;
end
$guard$;

select 'AP09_MAINTENANCE_VERIFIED_' ||
       (select count(*) from kgv_ap09_maintenance.guarded_relation)::text || '_END' as marker;
