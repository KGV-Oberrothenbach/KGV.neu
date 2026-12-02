-- Temporary guards, not a migration. Only the normal administrative database role
-- and Supabase's CLI login roles that are members of postgres are trusted.
begin;
set local lock_timeout = '30s';
set local statement_timeout = '10min';
do $guard$
begin
  if to_regnamespace('kgv_ap09_maintenance') is not null or exists(select 1 from pg_event_trigger where evtname = 'kgv_ap09_maintenance_ddl_guard') then
    raise exception 'AP09_MAINTENANCE_ALREADY_PRESENT';
  end if;
  if (select count(*) from supabase_migrations.schema_migrations) <> __EXPECTED_HISTORY__ or
     (select md5(string_agg(version, ',' order by version)) from supabase_migrations.schema_migrations) is distinct from
     (case __EXPECTED_HISTORY__ when 255 then '1e26e9b8a81757fee907547bf7d8f94f' when 317 then 'f89a4fbd4c0f5476cc364d13e4af90e5' else null end) then
    raise exception 'AP09_HISTORY_MISMATCH';
  end if;
end $guard$;
create schema kgv_ap09_maintenance;
revoke all on schema kgv_ap09_maintenance from public, anon, authenticated, service_role;
create table kgv_ap09_maintenance.state (
  singleton boolean primary key default true check(singleton),
  run_id text not null check(run_id ~ '^[0-9a-f]{32}$'),
  project_ref text not null check(project_ref ~ '^[a-z]{20}$'),
  expected_history integer not null,
  activated_at timestamptz not null default clock_timestamp()
);
insert into kgv_ap09_maintenance.state(run_id,project_ref,expected_history) values ('__RUN_ID__','__PROJECT_REF__',__EXPECTED_HISTORY__);
create table kgv_ap09_maintenance.allowed_storage_object (
  bucket_id text not null, object_name text not null,
  capability_sha256 text not null unique check(capability_sha256 ~ '^[0-9a-f]{64}$'),
  used_at timestamptz, primary key(bucket_id,object_name)
);
insert into kgv_ap09_maintenance.allowed_storage_object(bucket_id,object_name,capability_sha256) values
__ASSET_VALUES__;
create table kgv_ap09_maintenance.guarded_relation(relation_oid oid primary key,schema_name name not null,relation_name name not null);
create table kgv_ap09_maintenance.suspended_cron_job(jobid bigint primary key);
-- session_user is the authenticated database login, NOT the owner of the definer
-- function. Authenticator, Storage, Auth and service_role are not trusted admins.
create function kgv_ap09_maintenance.trusted_operator(p_login name) returns boolean
language sql stable security invoker set search_path=pg_catalog as $fn$
  select exists(select 1 from pg_roles r where r.rolname=p_login and r.rolcanlogin and
    (r.rolname in ('postgres','supabase_admin') or
     (r.rolname::text ~ '^cli_login_[A-Za-z0-9_]+$' and pg_has_role(r.oid,'postgres','MEMBER'))));
$fn$;
revoke all on function kgv_ap09_maintenance.trusted_operator(name) from public,anon,authenticated,service_role;
create function kgv_ap09_maintenance.write_guard() returns trigger
language plpgsql security definer set search_path=pg_catalog,kgv_ap09_maintenance as $fn$
begin
  if kgv_ap09_maintenance.trusted_operator(session_user) then
    if tg_op='DELETE' then return old; else return new; end if;
  end if;
  if tg_table_schema='storage' and tg_table_name='objects' and tg_op='INSERT' then
    if new.bucket_id::text='pdf-templates' and coalesce(nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'role','')='service_role' then
      update kgv_ap09_maintenance.allowed_storage_object a set used_at=clock_timestamp()
      where a.bucket_id=new.bucket_id::text and a.object_name=new.name::text and a.used_at is null
      and a.capability_sha256=encode(sha256(convert_to(coalesce(nullif(current_setting('request.headers',true),'')::jsonb->>'x-kgv-ap09-capability',''),'UTF8')),'hex');
      if found then return new; end if;
    end if;
  end if;
  raise exception using errcode='42501',message='AP09_MAINTENANCE_WRITE_BLOCKED',detail=format('%I.%I %s',tg_table_schema,tg_table_name,tg_op);
end $fn$;
revoke all on function kgv_ap09_maintenance.write_guard() from public,anon,authenticated,service_role;
create function kgv_ap09_maintenance.truncate_guard() returns trigger
language plpgsql security definer set search_path=pg_catalog,kgv_ap09_maintenance as $fn$
begin
  if kgv_ap09_maintenance.trusted_operator(session_user) then return null; end if;
  raise exception using errcode='42501',message='AP09_MAINTENANCE_TRUNCATE_BLOCKED';
end $fn$;
revoke all on function kgv_ap09_maintenance.truncate_guard() from public,anon,authenticated,service_role;
create function kgv_ap09_maintenance.install_guards() returns integer
language plpgsql security definer set search_path=pg_catalog,kgv_ap09_maintenance as $fn$
declare r record; v_count integer:=0;
begin
  delete from kgv_ap09_maintenance.guarded_relation g where not exists(select 1 from pg_class c where c.oid=g.relation_oid);
  for r in select c.oid,n.nspname,c.relname from pg_class c join pg_namespace n on n.oid=c.relnamespace
    where n.nspname in ('public','auth','storage') and c.relkind in ('r','p') and not c.relispartition
      and has_table_privilege(current_user,c.oid,'TRIGGER') order by n.nspname,c.relname
  loop
    if not exists(select 1 from pg_trigger where tgrelid=r.oid and tgname='kgv_ap09_maintenance_write_guard' and not tgisinternal) then
      execute format('create trigger kgv_ap09_maintenance_write_guard before insert or update or delete on %I.%I for each row execute function kgv_ap09_maintenance.write_guard()',r.nspname,r.relname);
    end if;
    if not exists(select 1 from pg_trigger where tgrelid=r.oid and tgname='kgv_ap09_maintenance_truncate_guard' and not tgisinternal) then
      execute format('create trigger kgv_ap09_maintenance_truncate_guard before truncate on %I.%I for each statement execute function kgv_ap09_maintenance.truncate_guard()',r.nspname,r.relname);
    end if;
    insert into kgv_ap09_maintenance.guarded_relation values(r.oid,r.nspname,r.relname)
      on conflict(relation_oid) do update set schema_name=excluded.schema_name,relation_name=excluded.relation_name;
    v_count:=v_count+1;
  end loop;
  return v_count;
end $fn$;
revoke all on function kgv_ap09_maintenance.install_guards() from public,anon,authenticated,service_role;
create function kgv_ap09_maintenance.ddl_guard() returns event_trigger
language plpgsql security definer set search_path=pg_catalog,kgv_ap09_maintenance as $fn$
begin perform kgv_ap09_maintenance.install_guards(); end $fn$;
revoke all on function kgv_ap09_maintenance.ddl_guard() from public,anon,authenticated,service_role;
create event trigger kgv_ap09_maintenance_ddl_guard on ddl_command_end when tag in ('CREATE TABLE','CREATE TABLE AS','ALTER TABLE') execute function kgv_ap09_maintenance.ddl_guard();
select kgv_ap09_maintenance.install_guards();
do $cron$
begin
  if to_regclass('cron.job') is not null then
    execute 'insert into kgv_ap09_maintenance.suspended_cron_job select jobid from cron.job where active';
    execute 'update cron.job set active=false where active';
  end if;
end $cron$;
select 'AP09_MAINTENANCE_ACTIVATED_'||(select count(*) from kgv_ap09_maintenance.guarded_relation)||'_END' as marker;
commit;
