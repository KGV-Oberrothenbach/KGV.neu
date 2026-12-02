begin;
set local lock_timeout='30s';
set local statement_timeout='10min';
do $guard$
begin
  if to_regnamespace('kgv_ap09_maintenance') is null or not exists(select 1 from kgv_ap09_maintenance.state where singleton and run_id='__RUN_ID__' and project_ref='__PROJECT_REF__') then raise exception 'AP09_MAINTENANCE_STATE_MISMATCH'; end if;
  if (select count(*) from supabase_migrations.schema_migrations)<>__EXPECTED_HISTORY__ or
    (select md5(string_agg(version,',' order by version)) from supabase_migrations.schema_migrations) is distinct from (case __EXPECTED_HISTORY__ when 255 then '1e26e9b8a81757fee907547bf7d8f94f' when 317 then 'f89a4fbd4c0f5476cc364d13e4af90e5' else null end) then raise exception 'AP09_HISTORY_MISMATCH'; end if;
  if not kgv_ap09_maintenance.trusted_operator(session_user) then raise exception 'AP09_OPERATOR_DENIED'; end if;
  -- Only the two owned functions and their exact trigger dependencies are removed.
  if exists(select 1 from pg_trigger where tgfoid='kgv_ap09_maintenance.write_guard()'::regprocedure and tgname<>'kgv_ap09_maintenance_write_guard' and not tgisinternal)
     or exists(select 1 from pg_trigger where tgfoid='kgv_ap09_maintenance.truncate_guard()'::regprocedure and tgname<>'kgv_ap09_maintenance_truncate_guard' and not tgisinternal) then raise exception 'AP09_UNKNOWN_TRIGGER_DEPENDENCY'; end if;
end $guard$;
drop event trigger kgv_ap09_maintenance_ddl_guard;
drop function kgv_ap09_maintenance.write_guard() cascade;
drop function kgv_ap09_maintenance.truncate_guard() cascade;
do $cron$
begin
  if exists(select 1 from pg_trigger where tgname in ('kgv_ap09_maintenance_write_guard','kgv_ap09_maintenance_truncate_guard') and not tgisinternal) then raise exception 'AP09_TRIGGER_RESIDUE'; end if;
  if to_regclass('cron.job') is not null then execute 'update cron.job set active=true where jobid in (select jobid from kgv_ap09_maintenance.suspended_cron_job)'; end if;
end $cron$;
drop schema kgv_ap09_maintenance cascade;
select 'AP09_MAINTENANCE_DEACTIVATED_END' as marker;
commit;
