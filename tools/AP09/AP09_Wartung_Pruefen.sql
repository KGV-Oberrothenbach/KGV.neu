do $guard$
declare v_expected integer;
begin
  if to_regnamespace('kgv_ap09_maintenance') is null then raise exception 'AP09_MAINTENANCE_SCHEMA_MISSING'; end if;
  if not exists(select 1 from kgv_ap09_maintenance.state where singleton and run_id='__RUN_ID__' and project_ref='__PROJECT_REF__' and expected_history=__INITIAL_HISTORY__) then raise exception 'AP09_MAINTENANCE_STATE_MISMATCH'; end if;
  if (select count(*) from supabase_migrations.schema_migrations) <> __EXPECTED_HISTORY__ or
     (select md5(string_agg(version,',' order by version)) from supabase_migrations.schema_migrations) is distinct from
     (case __EXPECTED_HISTORY__ when 255 then '1e26e9b8a81757fee907547bf7d8f94f' when 317 then 'f89a4fbd4c0f5476cc364d13e4af90e5' else null end) then raise exception 'AP09_HISTORY_MISMATCH'; end if;
  if not kgv_ap09_maintenance.trusted_operator(session_user) then raise exception 'AP09_OPERATOR_DENIED'; end if;
  if exists(select 1 from pg_roles r where r.rolname in ('anon','authenticated','service_role','authenticator','supabase_auth_admin','supabase_storage_admin') and kgv_ap09_maintenance.trusted_operator(r.rolname)) then raise exception 'AP09_APPLICATION_ROLE_TRUSTED'; end if;
  if exists(select 1 from pg_roles r where r.rolname::text ~ '^cli_login_[A-Za-z0-9_]+$' and r.rolcanlogin and pg_has_role(r.oid,'postgres','MEMBER') and not kgv_ap09_maintenance.trusted_operator(r.rolname)) then raise exception 'AP09_CLI_ROLE_DENIED'; end if;
  if not exists(select 1 from pg_event_trigger where evtname='kgv_ap09_maintenance_ddl_guard' and evtenabled in ('O','A') and evtfoid='kgv_ap09_maintenance.ddl_guard()'::regprocedure) then raise exception 'AP09_DDL_GUARD_MISSING'; end if;
  select count(*) into v_expected from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname in ('public','auth','storage') and c.relkind in ('r','p') and not c.relispartition and has_table_privilege(current_user,c.oid,'TRIGGER');
  if v_expected=0 or exists(
    select 1 from pg_class c join pg_namespace n on n.oid=c.relnamespace
    where n.nspname in ('public','auth','storage') and c.relkind in ('r','p') and not c.relispartition and has_table_privilege(current_user,c.oid,'TRIGGER')
    and (not exists(select 1 from pg_trigger t where t.tgrelid=c.oid and t.tgname='kgv_ap09_maintenance_write_guard' and t.tgenabled in ('O','A') and t.tgtype=31 and t.tgfoid='kgv_ap09_maintenance.write_guard()'::regprocedure)
      or not exists(select 1 from pg_trigger t where t.tgrelid=c.oid and t.tgname='kgv_ap09_maintenance_truncate_guard' and t.tgenabled in ('O','A') and t.tgtype=34 and t.tgfoid='kgv_ap09_maintenance.truncate_guard()'::regprocedure))) then raise exception 'AP09_GUARD_COVERAGE_MISMATCH'; end if;
  if (select count(*) from kgv_ap09_maintenance.allowed_storage_object)<>18 or exists(
    select * from (values
__ASSET_VALUES__
    ) as expected(bucket_id,object_name,capability_sha256)
    except select bucket_id,object_name,capability_sha256 from kgv_ap09_maintenance.allowed_storage_object) then raise exception 'AP09_ASSET_BINDING_MISMATCH'; end if;
  if (select count(*) from kgv_ap09_maintenance.allowed_storage_object where used_at is not null)<>__EXPECTED_USED_ASSETS__ then raise exception 'AP09_ASSET_CONSUMPTION_MISMATCH'; end if;
  if to_regclass('cron.job') is not null then
    if exists(select 1 from pg_class where oid=to_regclass('cron.job')) then
      -- Active cron jobs are checked below by dynamic SQL, because the schema is optional.
      execute 'select count(*) from cron.job where active' into v_expected;
      if v_expected<>0 then raise exception 'AP09_CRON_ACTIVE'; end if;
    end if;
  end if;
end $guard$;
select 'AP09_MAINTENANCE_VERIFIED_END' as marker;
