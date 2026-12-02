begin;
set local lock_timeout = '30s';
set local statement_timeout = '10min';

do $guard$
declare
  v_live integer;
  v_write integer;
  v_truncate integer;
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

  if exists (select 1 from pg_event_trigger where evtname = 'kgv_ap09_maintenance_ddl_guard') then
    drop event trigger kgv_ap09_maintenance_ddl_guard;
  end if;

  select count(*) into v_live
  from kgv_ap09_maintenance.guarded_relation g join pg_class c on c.oid = g.relation_oid;
  select count(*) into v_write from pg_trigger
  where tgfoid = 'kgv_ap09_maintenance.write_guard()'::regprocedure
    and tgname = 'kgv_ap09_maintenance_write_guard' and not tgisinternal;
  select count(*) into v_truncate from pg_trigger
  where tgfoid = 'kgv_ap09_maintenance.truncate_guard()'::regprocedure
    and tgname = 'kgv_ap09_maintenance_truncate_guard' and not tgisinternal;
  if v_live = 0 or v_write <> v_live or v_truncate <> v_live then
    raise exception 'AP09_MAINTENANCE_DEPENDENCY_MISMATCH';
  end if;

  if to_regclass('cron.job') is not null then
    execute 'update cron.job set active = true where jobid in (select jobid from kgv_ap09_maintenance.suspended_cron_job)';
  end if;
end
$guard$;

-- Some Supabase-managed auth/storage tables permit TRIGGER but are not owned by
-- the database login. Dropping our two owned functions with CASCADE removes only
-- triggers that depend on those exact functions and avoids changing table owners.
drop function kgv_ap09_maintenance.write_guard() cascade;
drop function kgv_ap09_maintenance.truncate_guard() cascade;

do $residue$
begin
  if exists (
    select 1 from pg_trigger
    where tgname in ('kgv_ap09_maintenance_write_guard', 'kgv_ap09_maintenance_truncate_guard')
      and not tgisinternal
  ) then
    raise exception 'AP09_MAINTENANCE_TRIGGER_RESIDUE';
  end if;
end
$residue$;

drop schema kgv_ap09_maintenance cascade;
select 'AP09_MAINTENANCE_DEACTIVATED_END' as marker;
commit;
