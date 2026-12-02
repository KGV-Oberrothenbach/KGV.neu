import { createHash, randomBytes } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { readFileSync, writeFileSync, mkdtempSync, rmSync, mkdirSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
const ROOT=dirname(fileURLToPath(import.meta.url));
const DEMO='ymxhszxfutjnljiuciyj';
const SOURCE='f2dfae0e3a2872167259f56924e55fadbb770668';
const HISTORY='f89a4fbd4c0f5476cc364d13e4af90e5';
const sha=b=>createHash('sha256').update(b).digest('hex');
const psq=s=>"'"+s.replaceAll("'","''")+"'";
function requireCondition(condition,reason){if(!condition)throw new Error(reason);}
function native(cmd,args,cwd,label){const p=spawnSync(cmd,args,{cwd,encoding:'utf8',windowsHide:true,timeout:300000,maxBuffer:16*1024*1024,stdio:['ignore','pipe','pipe']});if(p.error||p.status!==0){const t=(p.stdout??'')+'\n'+(p.stderr??'');const markers=[...new Set(t.match(/\bAP09_[A-Z0-9_]{5,100}\b/g)??[])].slice(0,12);const states=[...new Set([...t.matchAll(/SQLSTATE\s*[:=]?\s*([0-9A-Z]{5})/gi)].map(m=>m[1]))];const e=new Error(label);e.safe={exitCode:p.status,markers,states};throw e;}return (p.stdout??'')+'\n'+(p.stderr??'');}
function ps(code,cwd,label){return native('pwsh.exe',['-NoProfile','-NonInteractive','-EncodedCommand',Buffer.from(code,'utf16le').toString('base64')],cwd,label);}
function cli(args,cwd,label){return ps("$ErrorActionPreference='Stop'; $PSNativeCommandUseErrorActionPreference=$false; [Console]::OutputEncoding=[Text.UTF8Encoding]::new($false); & npx.cmd --yes supabase@2.121.0 "+args.map(psq).join(' ')+"; exit $LASTEXITCODE",cwd,label);}
function render(name,run,values){let s=readFileSync(join(ROOT,name),'utf8').replaceAll('\r\n','\n');for(const [a,b] of Object.entries({__RUN_ID__:run,__PROJECT_REF__:DEMO,__EXPECTED_HISTORY__:'317',__INITIAL_HISTORY__:'317',__EXPECTED_USED_ASSETS__:'0',__ASSET_VALUES__:values})){s=s.replaceAll(a,b);}requireCondition(!/__\w+__/.test(s),'AP09_RENDER_PLACEHOLDER');return s;}
function innerTransaction(sql){requireCondition(/^(?:--[^\n]*\n)*begin;\n/i.test(sql)&&/\ncommit;\s*$/i.test(sql),'AP09_TRANSACTION_WRAPPER');return sql.replace(/^(?:--[^\n]*\n)*begin;\n/i,'').replace(/\ncommit;\s*$/i,'\n');}
function buildProbe(run){
  const plan=JSON.parse(readFileSync(join(ROOT,'AP09_Komponentenplan.json'),'utf8'));
  requireCondition(plan.demoRef===DEMO&&plan.commit===SOURCE&&plan.missingCatalogAssets.length===18,'AP09_PROBE_PLAN');
  const paths=plan.missingCatalogAssets.map(a=>a.storagePath);requireCondition(new Set(paths).size===18&&paths.every(p=>/^templates\/[a-z0-9-]+\/v\d+\/(template\.pdf|field-spec\.json)$/.test(p)),'AP09_PROBE_PATHS');
  // Synthetic hashes only; no usable Storage authorizations are created or persisted.
  const values=paths.map(p=>`('pdf-templates','${p}','${sha('ap09-sql-probe:'+run+':'+p)}')`).join(',\n');
  const fixture='ap09_final_probe_'+run.slice(0,16),second=fixture+'_new';
  const fp=readFileSync(join(ROOT,'AP09_SchemaFingerprint.sql'),'utf8');
  const activate=innerTransaction(render('AP09_Wartung_Aktivieren.sql',run,values));
  const verify=render('AP09_Wartung_Pruefen.sql',run,values);
  const deactivate=innerTransaction(render('AP09_Wartung_Deaktivieren.sql',run,values));
  const baseline=`(select count(*) from supabase_migrations.schema_migrations)=317 and (select md5(string_agg(version,',' order by version)) from supabase_migrations.schema_migrations)='${HISTORY}' and to_regnamespace('kgv_ap09_maintenance') is null and to_regclass('public.${fixture}') is null and to_regclass('public.${second}') is null and not exists(select 1 from pg_event_trigger where evtname='kgv_ap09_maintenance_ddl_guard')`;
  const pre=`select case when ${baseline} then 'AP09_SIMPLIFIED_BASELINE_OK_END' else 'AP09_SIMPLIFIED_BASELINE_FAIL_END' end as marker;\n`;
  const sql=`begin;
set local lock_timeout='10s';
set local statement_timeout='5min';
do $pre$ begin if not (${baseline}) then raise exception 'AP09_FINAL_PROBE_BASELINE'; end if; end $pre$;
create table public.${fixture}(id integer primary key,val integer not null);
insert into public.${fixture} values(1,0);
create temp table ap09_schema_before as ${fp}
${activate}
${verify}
create temp table ap09_schema_after as ${fp}
do $test$
begin
  if (select marker from ap09_schema_before) is distinct from (select marker from ap09_schema_after) then raise exception 'AP09_FINAL_SCHEMA_CHANGED_BY_GUARDS'; end if;
  if not exists(select 1 from pg_roles r where r.rolname::text ~ '^cli_login_[A-Za-z0-9_]+$' and r.rolcanlogin and pg_has_role(r.oid,'postgres','MEMBER') and kgv_ap09_maintenance.trusted_operator(r.rolname)) then raise exception 'AP09_FINAL_CLI_LOGIN_NOT_CONFIRMED'; end if;
  if not kgv_ap09_maintenance.trusted_operator(session_user) then raise exception 'AP09_FINAL_DIRECT_ADMIN_DENIED'; end if;
end $test$;
update public.${fixture} set val=1 where id=1;
create table public.${second}(id integer primary key);
insert into public.${second} values(1);
do $test$ begin
  if (select val from public.${fixture} where id=1)<>1 or (select count(*) from public.${second})<>1 then raise exception 'AP09_FINAL_ADMIN_WRITE_NOT_PERSISTED'; end if;
  if (select count(*) from pg_trigger where tgrelid='public.${second}'::regclass and tgname in ('kgv_ap09_maintenance_write_guard','kgv_ap09_maintenance_truncate_guard') and tgenabled in ('O','A'))<>2 then raise exception 'AP09_FINAL_NEW_TABLE_GUARD_MISSING'; end if;
end $test$;
${verify}
${deactivate}
do $test$ begin
  if to_regnamespace('kgv_ap09_maintenance') is not null or exists(select 1 from pg_trigger where tgname in ('kgv_ap09_maintenance_write_guard','kgv_ap09_maintenance_truncate_guard') and not tgisinternal) then raise exception 'AP09_FINAL_GUARD_RESIDUE'; end if;
end $test$;
rollback;
select 'AP09_SIMPLIFIED_ROLLBACK_OK_END' as marker;
`;
  return {sql,pre,fixture,second};
}
function main(repoPath,resultPath){
  const repo=resolve(repoPath);const result=resolve(resultPath);const run=randomBytes(16).toString('hex');let work=null;let linked=false;let dir=null;let failed=false;
  const report={purpose:'AP09_FINAL_SIMPLIFIED_GUARD_PROBE',target:DEMO,sourceCommit:SOURCE,runId:run,productionReady:false,writesToProduction:false,writesToDemo:'ROLLED_BACK_TEST_ONLY',persistentBusinessWrites:false,migrationHistoryChanged:false,status:'BLOCKED',steps:[],startedUtc:new Date().toISOString()};
  const step=(name,details={})=>{report.steps.push({name,pass:true,...details});console.log(name+': OK');};
  let probe;
  function query(sql,name,marker){requireCondition(readFileSync(join(dir,'supabase','.temp','project-ref'),'utf8').trim()===DEMO,'AP09_DEMO_LINK_CHANGED');const f=join(work,name+'.sql');writeFileSync(f,sql,'utf8');const o=cli(['db','query','--linked','--yes','--file',f,'--output-format','json'],dir,name);requireCondition(o.includes(marker),name+'_MARKER_MISSING');}
  try{
    requireCondition(process.platform==='win32','AP09_WINDOWS_REQUIRED');
    const git=(args,label)=>native('git.exe',['-C',repo,...args],repo,label);
    requireCondition(/^(?:https:\/\/github\.com\/|git@github\.com:|ssh:\/\/git@github\.com\/)KGV-Oberrothenbach\/KGV\.neu(?:\.git)?\/?$/i.test(git(['remote','get-url','origin'],'AP09_ORIGIN').trim()),'AP09_ORIGIN_MISMATCH');
    git(['merge-base','--is-ancestor',SOURCE,'HEAD'],'AP09_SOURCE_ANCESTOR');
    work=mkdtempSync(join(tmpdir(),'KGV_AP09_FinalDemo_'));dir=join(work,'repo');mkdirSync(dir);
    const arc=join(work,'repo.zip');git(['archive','--format=zip',`--output=${arc}`,SOURCE,'supabase/config.toml','supabase/migrations'],'AP09_DEMO_ARCHIVE');
    ps(`$ErrorActionPreference='Stop'; Expand-Archive -LiteralPath ${psq(arc)} -DestinationPath ${psq(dir)}`,work,'AP09_DEMO_EXTRACT');
    requireCondition(cli(['--version'],dir,'AP09_CLI_VERSION').split(/\r?\n/).some(x=>x.trim()==='2.121.0'),'AP09_CLI_VERSION_MISMATCH');
    cli(['link','--project-ref',DEMO],dir,'AP09_DEMO_LINK');requireCondition(readFileSync(join(dir,'supabase','.temp','project-ref'),'utf8').trim()===DEMO,'AP09_DEMO_LINK_MISMATCH');linked=true;
    probe=buildProbe(run);
    report.testedSourceSha256=Object.fromEntries(['AP09_Wartung_Aktivieren.sql','AP09_Wartung_Pruefen.sql','AP09_Wartung_Deaktivieren.sql','AP09_SchemaFingerprint.sql'].map(f=>[f,sha(readFileSync(join(ROOT,f)))]));
    query(probe.pre,'AP09_DEMO_PRECHECK','AP09_SIMPLIFIED_BASELINE_OK_END');step('DEMO_BASELINE_317');
    query(probe.sql,'AP09_DEMO_SQL_ROLLBACK','AP09_SIMPLIFIED_ROLLBACK_OK_END');step('ACTUAL_DEMO_SQL_GUARDS_ADMIN_WRITE_NEW_TABLE_SCHEMA_FINGERPRINT_ROLLBACK');
    query(probe.pre,'AP09_DEMO_INDEPENDENT_AFTER','AP09_SIMPLIFIED_BASELINE_OK_END');step('INDEPENDENT_DEMO_ABSENCE_317');
    report.status='AP09_SIMPLIFIED_SQL_ROLLBACK_OK';report.fixtureCleanupVerified=true;
  }catch(e){failed=true;report.failure=/^[A-Z0-9_]+$/.test(e?.message??'')?e.message:'AP09_SANITIZED_FAILURE';if(e.safe)report.diagnostic=e.safe;if(linked&&probe){try{query(probe.pre,'AP09_DEMO_FAILURE_AFTER','AP09_SIMPLIFIED_BASELINE_OK_END');report.fixtureCleanupVerified=true;}catch{report.fixtureCleanupVerified=false;}}}
  finally{if(work)try{rmSync(work,{recursive:true,force:true});}catch{failed=true;report.status='BLOCKED';report.localCleanupFailed=true;}report.finishedUtc=new Date().toISOString();writeFileSync(result,JSON.stringify(report,null,2)+'\n');console.log(report.status);if(failed)process.exitCode=1;}
}
if(process.argv[2]==='--self-test'){const p=buildProbe('a'.repeat(32));requireCondition(p.sql.startsWith('begin;')&&p.sql.includes('rollback;')&&!/\bcommit;\s*$/im.test(p.sql)&&!p.sql.includes('itjcabiibuodkxayhvjq'),'AP09_PROBE_SELFTEST');console.log('AP09_PROBE_SELFTEST_OK');}
else if(process.argv.length===4)main(process.argv[2],process.argv[3]);else throw new Error('REPO_AND_RESULT_REQUIRED');
