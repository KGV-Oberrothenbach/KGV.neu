begin;
set local lock_timeout = '30s';
set local statement_timeout = '10min';

do $guard$
begin
  if current_database() is null then
    raise exception 'AP09_TARGET_NOT_AVAILABLE';
  end if;
  if to_regnamespace('kgv_ap09_maintenance') is not null then
    raise exception 'AP09_MAINTENANCE_ALREADY_PRESENT';
  end if;
  if (select count(*) from supabase_migrations.schema_migrations) <> __EXPECTED_HISTORY__ then
    raise exception 'AP09_HISTORY_COUNT_MISMATCH';
  end if;
end
$guard$;

create schema kgv_ap09_maintenance;
revoke all on schema kgv_ap09_maintenance from public, anon, authenticated, service_role;

create table kgv_ap09_maintenance.state (
  singleton boolean primary key default true check (singleton),
  run_id text not null check (run_id ~ '^[0-9a-f]{32}$'),
  project_ref text not null check (project_ref ~ '^[a-z]{20}$'),
  expected_history integer not null,
  activated_at timestamptz not null default clock_timestamp()
);

insert into kgv_ap09_maintenance.state(singleton, run_id, project_ref, expected_history)
values (true, '__RUN_ID__', '__PROJECT_REF__', __EXPECTED_HISTORY__);

create table kgv_ap09_maintenance.allowed_storage_object (
  bucket_id text not null,
  object_name text not null,
  primary key (bucket_id, object_name)
);

insert into kgv_ap09_maintenance.allowed_storage_object(bucket_id, object_name)
values
__ASSET_VALUES__;

create table kgv_ap09_maintenance.guarded_relation (
  relation_oid oid primary key,
  schema_name name not null,
  relation_name name not null,
  installed_at timestamptz not null default clock_timestamp()
);

create table kgv_ap09_maintenance.suspended_cron_job (
  jobid bigint primary key
);

create or replace function kgv_ap09_maintenance.operator_authorize(p_run_id text)
returns text
language plpgsql
security invoker
set search_path = pg_catalog, kgv_ap09_maintenance
as $fn$
declare
  v_expected text;
begin
  select run_id into strict v_expected from kgv_ap09_maintenance.state where singleton;
  if p_run_id is distinct from v_expected
     or session_user not in ('postgres', 'supabase_admin') then
    raise exception using errcode = '42501', message = 'AP09_MAINTENANCE_OPERATOR_DENIED';
  end if;
  perform set_config('kgv.ap09_run_id', p_run_id, false);
  return p_run_id;
end
$fn$;
revoke all on function kgv_ap09_maintenance.operator_authorize(text) from public, anon, authenticated, service_role;

create or replace function kgv_ap09_maintenance.write_guard()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, kgv_ap09_maintenance
as $fn$
declare
  v_run_id text;
begin
  select run_id into strict v_run_id from kgv_ap09_maintenance.state where singleton;

  if session_user in ('postgres', 'supabase_admin')
     and current_setting('kgv.ap09_run_id', true) = v_run_id then
    if tg_op = 'DELETE' then return old; else return new; end if;
  end if;

  -- Keep record-field access in a nested branch: NEW for arbitrary public/auth
  -- tables does not have storage.objects fields and PostgreSQL may reorder a
  -- flat boolean expression.
  if tg_table_schema = 'storage' and tg_table_name = 'objects' and tg_op = 'INSERT' then
    if new.bucket_id::text = 'pdf-templates'
       and exists (
         select 1
         from kgv_ap09_maintenance.allowed_storage_object a
         where a.bucket_id = new.bucket_id::text
           and a.object_name = new.name::text
       ) then
      return new;
    end if;
  end if;

  raise exception using
    errcode = '42501',
    message = 'AP09_MAINTENANCE_WRITE_BLOCKED',
    detail = format('%I.%I %s', tg_table_schema, tg_table_name, tg_op);
end
$fn$;
revoke all on function kgv_ap09_maintenance.write_guard() from public, anon, authenticated, service_role;

create or replace function kgv_ap09_maintenance.truncate_guard()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, kgv_ap09_maintenance
as $fn$
declare
  v_run_id text;
begin
  select run_id into strict v_run_id from kgv_ap09_maintenance.state where singleton;
  if session_user in ('postgres', 'supabase_admin')
     and current_setting('kgv.ap09_run_id', true) = v_run_id then
    return null;
  end if;
  raise exception using errcode = '42501', message = 'AP09_MAINTENANCE_TRUNCATE_BLOCKED';
end
$fn$;
revoke all on function kgv_ap09_maintenance.truncate_guard() from public, anon, authenticated, service_role;

create or replace function kgv_ap09_maintenance.install_guards()
returns integer
language plpgsql
security definer
set search_path = pg_catalog, kgv_ap09_maintenance
as $fn$
declare
  r record;
  v_count integer := 0;
begin
  for r in
    select c.oid, n.nspname, c.relname
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname in ('public', 'auth', 'storage')
      and c.relkind in ('r', 'p')
      and not c.relispartition
      -- Supabase owns a small set of internal migration/vector metadata tables
      -- with platform roles and intentionally denies customers TRIGGER there.
      -- They are not KGV data paths; every trigger-eligible relation is guarded.
      and has_table_privilege(current_user, c.oid, 'TRIGGER')
    order by n.nspname, c.relname
  loop
    if not exists (
      select 1 from pg_trigger
      where tgrelid = r.oid and tgname = 'kgv_ap09_maintenance_write_guard' and not tgisinternal
    ) then
      execute format(
        'create trigger kgv_ap09_maintenance_write_guard before insert or update or delete on %I.%I for each row execute function kgv_ap09_maintenance.write_guard()',
        r.nspname, r.relname
      );
    end if;
    if not exists (
      select 1 from pg_trigger
      where tgrelid = r.oid and tgname = 'kgv_ap09_maintenance_truncate_guard' and not tgisinternal
    ) then
      execute format(
        'create trigger kgv_ap09_maintenance_truncate_guard before truncate on %I.%I for each statement execute function kgv_ap09_maintenance.truncate_guard()',
        r.nspname, r.relname
      );
    end if;
    insert into kgv_ap09_maintenance.guarded_relation(relation_oid, schema_name, relation_name)
    values (r.oid, r.nspname, r.relname)
    on conflict (relation_oid) do update
      set schema_name = excluded.schema_name, relation_name = excluded.relation_name;
    v_count := v_count + 1;
  end loop;
  return v_count;
end
$fn$;
revoke all on function kgv_ap09_maintenance.install_guards() from public, anon, authenticated, service_role;

create or replace function kgv_ap09_maintenance.ddl_guard()
returns event_trigger
language plpgsql
security definer
set search_path = pg_catalog, kgv_ap09_maintenance
as $fn$
begin
  perform kgv_ap09_maintenance.install_guards();
end
$fn$;
revoke all on function kgv_ap09_maintenance.ddl_guard() from public, anon, authenticated, service_role;

create event trigger kgv_ap09_maintenance_ddl_guard
on ddl_command_end
when tag in ('CREATE TABLE', 'CREATE TABLE AS', 'ALTER TABLE')
execute function kgv_ap09_maintenance.ddl_guard();

select kgv_ap09_maintenance.install_guards();

do $cron$
begin
  if to_regclass('cron.job') is not null then
    execute 'insert into kgv_ap09_maintenance.suspended_cron_job(jobid) select jobid from cron.job where active';
    execute 'update cron.job set active = false where active';
  end if;
end
$cron$;

create or replace function kgv_ap09_maintenance.access_token(event jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = pg_catalog
as $fn$
begin
  return jsonb_build_object(
    'error', jsonb_build_object(
      'http_code', 403,
      'message', 'KGV_MAINTENANCE_AUTH_BLOCKED'
    )
  );
end
$fn$;
revoke all on function kgv_ap09_maintenance.access_token(jsonb) from public, anon, authenticated, service_role;
grant usage on schema kgv_ap09_maintenance to supabase_auth_admin;
grant execute on function kgv_ap09_maintenance.access_token(jsonb) to supabase_auth_admin;

select 'AP09_MAINTENANCE_ACTIVATED_' ||
       (select count(*) from kgv_ap09_maintenance.guarded_relation)::text || '_END' as marker;
commit;
