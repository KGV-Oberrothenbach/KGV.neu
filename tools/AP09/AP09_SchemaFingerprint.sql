-- Structural fingerprint of the original application/Auth/Storage schemas.
-- AP09's temporary triggers are deliberately excluded; no data or definitions leave SQL.
with ns as (select oid,nspname,nspowner,nspacl from pg_namespace where nspname in ('public','auth','storage','supabase_migrations')),
rels as (select c.*,n.nspname from pg_class c join ns n on n.oid=c.relnamespace),
items as (
  select 'schema' as kind,nspname::text as key,jsonb_build_array(nspowner,nspacl)::text as value from ns
  union all select 'relation',nspname||'.'||relname,jsonb_build_array(relkind,relowner,relacl,relrowsecurity,relforcerowsecurity,reloptions,relpersistence)::text from rels
  union all select 'column',r.nspname||'.'||r.relname||':'||a.attnum,jsonb_build_array(a.attname,a.atttypid,a.atttypmod,a.attnotnull,a.attidentity,a.attgenerated,a.attcollation,a.attacl,pg_get_expr(d.adbin,d.adrelid))::text from rels r join pg_attribute a on a.attrelid=r.oid and a.attnum>0 and not a.attisdropped left join pg_attrdef d on d.adrelid=a.attrelid and d.adnum=a.attnum
  union all select 'constraint',r.nspname||'.'||r.relname||':'||c.conname,pg_get_constraintdef(c.oid,true)||':'||c.convalidated from rels r join pg_constraint c on c.conrelid=r.oid
  union all select 'trigger',r.nspname||'.'||r.relname||':'||t.tgname,pg_get_triggerdef(t.oid,true)||':'||t.tgenabled::text from rels r join pg_trigger t on t.tgrelid=r.oid and not t.tgisinternal where t.tgname not in ('kgv_ap09_maintenance_write_guard','kgv_ap09_maintenance_truncate_guard')
  union all select 'policy',r.nspname||'.'||r.relname||':'||p.polname,jsonb_build_array(p.polcmd,p.polpermissive,p.polroles,pg_get_expr(p.polqual,p.polrelid),pg_get_expr(p.polwithcheck,p.polrelid))::text from rels r join pg_policy p on p.polrelid=r.oid
  union all select 'index',r.nspname||'.'||r.relname,pg_get_indexdef(r.oid) from rels r where r.relkind in ('i','I')
  union all select 'view',r.nspname||'.'||r.relname,pg_get_viewdef(r.oid,true) from rels r where r.relkind in ('v','m')
  union all select 'routine',n.nspname||'.'||p.proname||'('||pg_get_function_identity_arguments(p.oid)||')',jsonb_build_array(pg_get_functiondef(p.oid),p.proowner,p.proacl)::text from pg_proc p join ns n on p.pronamespace=n.oid where p.prokind in ('f','p','w')
  union all select 'enum',n.nspname||'.'||t.typname||':'||e.enumsortorder,e.enumlabel from pg_type t join ns n on n.oid=t.typnamespace join pg_enum e on e.enumtypid=t.oid
  union all select 'default_acl',n.nspname||':'||d.defaclrole||':'||d.defaclobjtype::text,jsonb_build_array(d.defaclacl)::text from pg_default_acl d join ns n on n.oid=d.defaclnamespace
)
select 'AP09SCHEMA_'||md5(string_agg(kind||':'||key||':'||md5(coalesce(value,'')),';' order by kind,key,value))||'_END' as marker from items;
