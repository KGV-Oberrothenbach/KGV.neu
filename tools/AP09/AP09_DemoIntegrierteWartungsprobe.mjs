import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { randomBytes, createHash } from "node:crypto";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

const DEMO = "ymxhszxfutjnljiuciyj";
const BASE = `https://${DEMO}.supabase.co`;
const SOURCE_BASE_COMMIT = "f2dfae0e3a2872167259f56924e55fadbb770668";
const COMMIT = process.env.KGV_AP09_EXPECTED_HEAD ?? "";
const HISTORY = "f89a4fbd4c0f5476cc364d13e4af90e5";
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));

function must(value, message) {
  if (!value) throw new Error(message);
}

function child(program, args, cwd, label, timeout = 300_000, allowFailure = false) {
  const result = spawnSync(program, args, {
    cwd,
    encoding: "utf8",
    windowsHide: true,
    maxBuffer: 32 * 1024 * 1024,
    timeout,
    stdio: ["ignore", "pipe", "pipe"],
  });
  must(!result.error, `${label}_PROCESS_ERROR`);
  if (!allowFailure) must(result.status === 0, label);
  return { status: result.status, stdout: result.stdout ?? "", stderr: result.stderr ?? "" };
}

const psQuote = (value) => `'${String(value).replaceAll("'", "''")}'`;

function powershell(code, cwd, label, timeout = 300_000, allowFailure = false) {
  return child(
    "pwsh.exe",
    ["-NoProfile", "-NonInteractive", "-EncodedCommand", Buffer.from(code, "utf16le").toString("base64")],
    cwd,
    label,
    timeout,
    allowFailure,
  );
}

function cli(args, cwd, label, allowFailure = false) {
  const command = [
    "$ErrorActionPreference='Stop'",
    "$PSNativeCommandUseErrorActionPreference=$false",
    "[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)",
    `& npx.cmd --yes supabase@2.121.0 ${args.map(psQuote).join(" ")}`,
    "exit $LASTEXITCODE",
  ].join("; ");
  return powershell(command, cwd, label, 300_000, allowFailure);
}

function parseJsonArray(text, label) {
  const clean = text.replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, "");
  const match = clean.match(/^[ \t]*\[[\s\S]*?\][ \t]*\r?$/m);
  must(match, `${label}_JSON_MISSING`);
  const value = JSON.parse(match[0]);
  must(Array.isArray(value), `${label}_NOT_ARRAY`);
  return value;
}

function parseKeys(text) {
  const rows = parseJsonArray(text, "KEYS");
  const pick = (role) => {
    const found = rows.filter((row) => row.name === role && typeof row.api_key === "string" && /^eyJ[^.]+\.eyJ[^.]+\.[A-Za-z0-9_-]+$/.test(row.api_key));
    must(found.length === 1, `KEY_${role}_MISSING`);
    const claims = JSON.parse(Buffer.from(found[0].api_key.split(".")[1], "base64url").toString("utf8"));
    must(claims.ref === DEMO && claims.role === role, `KEY_${role}_WRONG_TARGET`);
    return found[0].api_key;
  };
  return { anon: pick("anon"), service: pick("service_role") };
}

function readPassword(name, cwd) {
  must(["admin", "mitglied"].includes(name), "SECRET_NAME_INVALID");
  const code = [
    "$ErrorActionPreference='Stop'",
    `[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)`,
    `$f=Join-Path $env:LOCALAPPDATA ${psQuote(`KGV/TestSecrets/${name}.secret`)}`,
    "if(-not (Test-Path -LiteralPath $f -PathType Leaf)){exit 7}",
    "$s=(Get-Content -LiteralPath $f -Raw -Encoding UTF8).Trim()|ConvertTo-SecureString",
    "try{[Console]::Write([Net.NetworkCredential]::new('', $s).Password)}finally{$s.Dispose()}",
  ].join("; ");
  const result = powershell(code, cwd, "DPAPI_SECRET_READ_FAILED", 30_000);
  return result.stdout;
}

async function request(path, method, key, token, body, extraHeaders = {}) {
  must(path.startsWith("/") && !path.startsWith("//"), "HTTP_PATH_INVALID");
  const headers = { apikey: key, ...extraHeaders };
  if (token) headers.Authorization = `Bearer ${token}`;
  let payload = body;
  if (body !== undefined && !Buffer.isBuffer(body)) {
    headers["content-type"] = "application/json";
    payload = JSON.stringify(body);
  }
  const response = await fetch(BASE + path, {
    method,
    headers,
    body: payload,
    redirect: "error",
    signal: AbortSignal.timeout(30_000),
  });
  const bytes = Buffer.from(await response.arrayBuffer());
  let data = null;
  try { data = JSON.parse(bytes.toString("utf8")); } catch {}
  return { status: response.status, data, bytes };
}

async function login(email, secretName, anonKey, cwd) {
  let password = readPassword(secretName, cwd);
  let response;
  try {
    response = await request("/auth/v1/token?grant_type=password", "POST", anonKey, anonKey, { email, password });
  } finally {
    password = null;
  }
  must(response.status === 200 && typeof response.data?.access_token === "string" && typeof response.data?.refresh_token === "string" && UUID.test(response.data?.user?.id ?? ""), "DEMO_LOGIN_FAILED");
  return { access: response.data.access_token, refresh: response.data.refresh_token, id: response.data.user.id };
}

function discoverDemoAccounts(cwd) {
  const query = `select 'AP09_ACCOUNTS_' || encode(convert_to(jsonb_agg(jsonb_build_object('email',u.email,'role',a.role,'protected',a.is_protected) order by a.is_protected desc,a.role,u.id)::text,'utf8'),'hex') || '_END' as marker from auth.users u join public.app_user a on a.user_id=u.id where u.email is not null`;
  let match = null;
  for (let attempt = 0; attempt < 3 && !match; attempt += 1) {
    const result = cli(["db", "query", "--linked", "--project-ref", DEMO, "--output-format", "json", query], cwd, "DEMO_ACCOUNT_DISCOVERY_FAILED", true);
    if (result.status === 0) {
      // Hex avoids line wrapping and keeps account data out of the report/log.
      match = result.stdout.match(/AP09_ACCOUNTS_([0-9a-f]+)_END/i);
    }
  }
  must(match, "DEMO_ACCOUNT_MARKER_MISSING");
  const rows = JSON.parse(Buffer.from(match[1], "hex").toString("utf8"));
  must(Array.isArray(rows) && rows.length >= 2 && rows.every((row) => typeof row.email === "string" && typeof row.role === "string"), "DEMO_ACCOUNT_SET_INVALID");
  return rows;
}

async function selectActors(accounts, anonKey, cwd) {
  const trySecret = async (secretName, candidates, excludedId = null) => {
    for (const candidate of candidates) {
      try {
        const actor = await login(candidate.email, secretName, anonKey, cwd);
        if (actor.id !== excludedId) return { ...actor, email: candidate.email };
      } catch {}
    }
    throw new Error(`DEMO_${secretName.toUpperCase()}_ACCOUNT_NOT_FOUND`);
  };
  const adminCandidates = [...accounts].sort((a, b) => Number(Boolean(b.protected)) - Number(Boolean(a.protected)) || (a.role === "admin" ? -1 : 1));
  const admin = await trySecret("admin", adminCandidates);
  const memberCandidates = accounts.filter((entry) => entry.role !== "admin").concat(accounts.filter((entry) => entry.role === "admin"));
  const member = await trySecret("mitglied", memberCandidates, admin.id);
  return { admin, member };
}

function historyGuard() {
  return `DO $g$ BEGIN IF current_user <> 'postgres' OR session_user <> 'postgres' OR
    (SELECT count(*) FROM supabase_migrations.schema_migrations) <> 317 OR
    (SELECT max(version) FROM supabase_migrations.schema_migrations) <> '20261201171512' OR
    (SELECT md5(string_agg(version, ',' ORDER BY version)) FROM supabase_migrations.schema_migrations) <> '${HISTORY}'
    THEN RAISE EXCEPTION 'AP09_DEMO_PRECONDITION'; END IF; END $g$;`;
}

function fixtureNames(run) {
  must(/^[0-9a-f]{16}$/.test(run), "RUN_ID_INVALID");
  return {
    schema: `kgv_ap09_probe_${run}`,
    table: `ap09_probe_${run}`,
    rpc: `ap09_probe_rpc_${run}`,
    newTable: `ap09_probe_new_${run}`,
    bucket: `ap09-probe-${run}`,
    policy: `ap09_storage_probe_${run}`,
    comment: `KGV_AP09_INTEGRATED_${run}`,
  };
}

function fixtureSetup(names, actorIds) {
  must(actorIds.length === 2 && actorIds.every((id) => UUID.test(id)) && actorIds[0] !== actorIds[1], "ACTORS_INVALID");
  return `begin;
${historyGuard()}
create schema ${names.schema};
comment on schema ${names.schema} is '${names.comment}';
revoke all on schema ${names.schema} from public, anon, authenticated, service_role;
grant usage on schema ${names.schema} to authenticated, service_role;
create table public.${names.table}(slot integer primary key, owner_id uuid not null unique, val integer not null);
comment on table public.${names.table} is '${names.comment}';
alter table public.${names.table} enable row level security;
create policy own_select on public.${names.table} for select to authenticated using (owner_id=(select auth.uid()));
create policy own_update on public.${names.table} for update to authenticated using (owner_id=(select auth.uid())) with check (owner_id=(select auth.uid()));
grant select, update(val) on public.${names.table} to authenticated, service_role;
insert into public.${names.table} values (1,'${actorIds[0]}'::uuid,0),(2,'${actorIds[1]}'::uuid,0);
create function ${names.schema}.write_own(p_val integer) returns jsonb language plpgsql security definer set search_path=pg_catalog as $fn$
declare v_count integer;
begin
  update public.${names.table} set val=p_val where owner_id=auth.uid();
  get diagnostics v_count=row_count;
  return jsonb_build_object('changed',v_count,'sessionRole',session_user,'effectiveRole',current_user);
end $fn$;
revoke all on function ${names.schema}.write_own(integer) from public, anon, authenticated, service_role;
grant execute on function ${names.schema}.write_own(integer) to authenticated;
create function public.${names.rpc}(p_val integer) returns jsonb language sql security invoker set search_path=pg_catalog as $fn$
  select ${names.schema}.write_own(p_val);
$fn$;
comment on function public.${names.rpc}(integer) is '${names.comment}';
revoke all on function public.${names.rpc}(integer) from public, anon, authenticated, service_role;
grant execute on function public.${names.rpc}(integer) to authenticated;
create policy ${names.policy} on storage.objects for all to authenticated
using (bucket_id='${names.bucket}' and owner_id=(select auth.uid()::text))
with check (bucket_id='${names.bucket}' and owner_id=(select auth.uid()::text));
notify pgrst, 'reload schema';
commit;
select 'AP09_FIXTURE_READY_END' as marker;`;
}

function fixtureSnapshot(names, value, maintenanceActive) {
  return `${historyGuard()}
select case when (select count(*) from public.${names.table})=2
  and (select count(*) from public.${names.table} where val=${value})=2
  and (${maintenanceActive ? "to_regnamespace('kgv_ap09_maintenance') is not null" : "to_regnamespace('kgv_ap09_maintenance') is null"})
then 'AP09_FIXTURE_SNAPSHOT_OK_END' else 'AP09_FIXTURE_SNAPSHOT_FAIL_END' end as marker;`;
}

function fixtureCleanup(names) {
  return `begin;
${historyGuard()}
do $g$ begin
  if obj_description(to_regnamespace('${names.schema}'),'pg_namespace') is distinct from '${names.comment}'
     or obj_description(to_regclass('public.${names.table}'),'pg_class') is distinct from '${names.comment}'
     or obj_description(to_regprocedure('public.${names.rpc}(integer)'),'pg_proc') is distinct from '${names.comment}' then
    raise exception 'AP09_FIXTURE_OWNERSHIP';
  end if;
end $g$;
drop function public.${names.rpc}(integer);
drop function ${names.schema}.write_own(integer);
drop table public.${names.table};
drop table if exists public.${names.newTable};
drop schema ${names.schema};
drop policy ${names.policy} on storage.objects;
notify pgrst, 'reload schema';
commit;
select 'AP09_FIXTURE_CLEAN_END' as marker;`;
}

function edgeInventory(cwd) {
  return parseJsonArray(cli(["functions", "list", "--project-ref", DEMO, "--output", "json"], cwd, "EDGE_LIST_FAILED").stdout, "EDGE");
}

function targetEdge(rows, plan) {
  const slugs = new Set(plan.edgeFunctions.map((entry) => entry.slug));
  const result = rows.filter((row) => slugs.has(row.slug)).sort((a, b) => a.slug.localeCompare(b.slug));
  must(result.length === 13 && new Set(result.map((row) => row.slug)).size === 13, "EDGE_TARGET_INVENTORY_INVALID");
  return result;
}

function deployRepositoryEdge(repo, plan, step) {
  for (const edge of [...plan.edgeFunctions].sort((a, b) => a.slug.localeCompare(b.slug))) {
    const args = ["functions", "deploy", edge.slug, "--project-ref", DEMO, "--use-api", "--workdir", repo];
    if (!edge.verifyJwt) args.push("--no-verify-jwt");
    cli(args, repo, `RESTORE_EDGE_${edge.slug.toUpperCase().replaceAll("-", "_")}_FAILED`);
    step("EDGE_TARGET_RESTORED", true, { slug: edge.slug, verifyJwt: Boolean(edge.verifyJwt) });
  }
}

function runMaintenance(script, args, cwd, label, allowFailure = false) {
  return child("pwsh.exe", ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script, ...args], cwd, label, 1_800_000, allowFailure);
}

async function main(resultPath) {
  must(process.platform === "win32", "WINDOWS_REQUIRED");
  must(/^[0-9a-f]{40}$/.test(COMMIT), "EXPECTED_HEAD_REQUIRED");
  const repo = resolve(join(import.meta.dirname, "..", ".."));
  const packageRoot = resolve(import.meta.dirname);
  const maintenanceScript = join(packageRoot, "AP09_Wartungssteuerung.ps1");
  const planPath = join(packageRoot, "AP09_Komponentenplan.json");
  const plan = JSON.parse(readFileSync(planPath, "utf8"));
  const run = randomBytes(8).toString("hex");
  const maintenanceRun = randomBytes(16).toString("hex");
  const names = fixtureNames(run);
  const work = mkdtempSync(join(tmpdir(), "KGV_AP09_Integrated_"));
  const statePath = join(work, "maintenance-state.dpapi");
  const controlResult = join(work, "maintenance-result.json");
  const report = {
    schemaVersion: 1,
    purpose: "AP09_DEMO_INTEGRIERTE_WARTUNGSPROBE",
    target: DEMO,
    commit: COMMIT,
    sourceBaseCommit: SOURCE_BASE_COMMIT,
    pendingServerLog: [],
    runId: run,
    maintenanceRunId: maintenanceRun,
    writesToProduction: false,
    startedUtc: new Date().toISOString(),
    status: "RUNNING",
    steps: [],
    previousEvidence: {
      restRpcServiceRole: "4c585820ae62950c",
      storageRestSigned: "8c899916d9bd0543",
      authTriggers: "50de8a8a20032ce9",
      authHookRecovery: "34d651638eb0ceb5",
      s3Tus: "04368290eb4bc219",
      multipartSignedTus: "693182920c31e476",
      edge: "6d7d974c8de49e42",
    },
    cleanupVerified: false,
    configurationRestored: false,
    edgeRestored: false,
  };
  const save = () => writeFileSync(resultPath, `${JSON.stringify(report, null, 2)}\n`, "utf8");
  const step = (name, pass, details = {}) => {
    report.steps.push({ name, pass: Boolean(pass), ...details, utc: new Date().toISOString() });
    save();
    console.log(`${name}: ${pass ? "OK" : "FAIL"}`);
    must(pass, name);
  };
  const sql = (name, source, marker, allowFailure = false) => {
    const file = join(work, `${name}.sql`);
    writeFileSync(file, `${source}\n`, "utf8");
    const result = cli(["db", "query", "--linked", "--project-ref", DEMO, "--yes", "--file", file, "--output-format", "json"], repo, `SQL_${name}_FAILED`, allowFailure);
    if (!allowFailure) step(name, result.stdout.includes(marker) && !result.stdout.includes("FAIL_END"));
    return result;
  };

  let keys = null;
  const actors = [];
  let fixtureReady = false;
  let bucketReady = false;
  let maintenanceActive = false;
  let activationAttempted = false;
  let activationUncertain = false;
  let targetRestored = false;
  let stage = "PREFLIGHT";
  try {
    save();
    const git = (args) => child("git.exe", ["-C", repo, ...args], repo, "GIT_CHECK_FAILED").stdout.trim();
    step("GIT_SOURCE_COMMIT", git(["rev-parse", "HEAD"]) === COMMIT);
    step("GIT_WORK_BRANCH", git(["branch", "--show-current"]) === "work/ap09-vdb-migration");
    step("GIT_ORIGIN", /^(?:https:\/\/github\.com\/|git@github\.com:|ssh:\/\/git@github\.com\/)KGV-Oberrothenbach\/KGV\.neu(?:\.git)?$/i.test(git(["remote", "get-url", "origin"])));
    child("git.exe", ["-C", repo, "merge-base", "--is-ancestor", SOURCE_BASE_COMMIT, COMMIT], repo, "SOURCE_BASE_NOT_ANCESTOR");
    report.testedFilesSha256 = Object.fromEntries([
      "AP09_DemoIntegrierteWartungsprobe.mjs", "AP09_Wartungssteuerung.ps1",
      "AP09_Wartung_Aktivieren.sql", "AP09_Wartung_Pruefen.sql", "AP09_Wartung_Deaktivieren.sql",
      "AP09_Komponentenplan.json",
    ].map((file) => [file, createHash("sha256").update(readFileSync(join(packageRoot, file))).digest("hex")]));
    save();
    step("CLI_PINNED", cli(["--version"], repo, "CLI_VERSION_FAILED").stdout.split(/\r?\n/).some((line) => line.trim() === "2.121.0"));
    sql("HISTORY_PRECONDITION", `${historyGuard()} select 'AP09_HISTORY_OK_END' as marker;`, "AP09_HISTORY_OK_END");

    keys = parseKeys(cli(["projects", "api-keys", "--project-ref", DEMO, "--output", "json"], repo, "KEYS_FAILED").stdout);
    const adminEmail = process.env.KGV_DEMO_ADMIN_EMAIL ?? "";
    const memberEmail = process.env.KGV_DEMO_MEMBER_EMAIL ?? "";
    must(adminEmail.includes("@") && memberEmail.includes("@") && adminEmail.toLowerCase() !== memberEmail.toLowerCase(), "EXPLICIT_DEMO_ACCOUNTS_REQUIRED");
    const selected = {};
    selected.admin = { ...await login(adminEmail, "admin", keys.anon, work), email: adminEmail };
    actors.push(selected.admin);
    selected.member = { ...await login(memberEmail, "mitglied", keys.anon, work), email: memberEmail };
    actors.push(selected.member);
    // The two sessions were registered immediately after each successful login.
    const selectedEmails = [selected.admin.email, selected.member.email];
    step("TWO_EXISTING_JWTS", actors[0].id !== actors[1].id);

    stage = "FIXTURE";
    sql("FIXTURE_SETUP", fixtureSetup(names, actors.map((actor) => actor.id)), "AP09_FIXTURE_READY_END");
    fixtureReady = true;
    const createBucket = await request("/storage/v1/bucket", "POST", keys.service, keys.service, {
      id: names.bucket,
      name: names.bucket,
      public: false,
      file_size_limit: 1024,
      allowed_mime_types: ["text/plain"],
    });
    step("STORAGE_FIXTURE_CREATED", createBucket.status >= 200 && createBucket.status < 300, { http: createBucket.status });
    bucketReady = true;
    const signed = await request(`/storage/v1/object/upload/sign/${names.bucket}/signed-locked.txt`, "POST", keys.anon, actors[0].access, {});
    const signedUrl = signed.data?.url ?? signed.data?.signedURL;
    step("SIGNED_UPLOAD_PREPARED", signed.status >= 200 && signed.status < 300 && typeof signedUrl === "string", { http: signed.status });
    const signedTarget = new URL(signedUrl, BASE);
    must(signedTarget.origin === BASE && signedTarget.searchParams.has("token"), "SIGNED_TARGET_INVALID");
    const signedPath = `${signedTarget.pathname}?token=${encodeURIComponent(signedTarget.searchParams.get("token"))}`;
    const originalEdge = targetEdge(edgeInventory(repo), plan);
    const originalBySlug = new Map(originalEdge.map((row) => [row.slug, row]));

    stage = "ACTIVATE";
    activationAttempted = true;
    const activate = runMaintenance(maintenanceScript, [
      "-Mode", "Aktivieren",
      "-ProjectRef", DEMO,
      "-RunId", maintenanceRun,
      "-ExpectedHistory", "317",
      "-ResultPath", controlResult,
      "-StatePath", statePath,
      "-RepositoryPath", repo,
      "-PlanPath", planPath,
      "-Demo",
    ], repo, "MAINTENANCE_ACTIVATION_FAILED", true);
    if (activate.status !== 0) {
      let failedOperation = "UNKNOWN";
      try {
        const control = JSON.parse(readFileSync(controlResult, "utf8"));
        const failures = [...(control.steps ?? [])].filter((entry) => entry.status === "FEHLER");
        const failed = failures.find((entry) => entry.name !== "Wartungssteuerung") ?? failures.at(-1);
        failedOperation = String(failed?.name ?? control.failedStage ?? "UNKNOWN")
          .replace(/[^A-Za-z0-9_-]/g, "_")
          .slice(0, 80);
        report.activationFailureReason = "SEE_LOCAL_CONTROLLER_REPORT";
        report.activationFailureDiagnostic = "RAW_DIAGNOSTIC_SUPPRESSED";
      } catch {}
      report.activationFailureOperation = failedOperation;
      throw new Error(`MAINTENANCE_ACTIVATION_FAILED_${failedOperation}`);
    }
    step("COMMON_MAINTENANCE_ACTIVATED", activate.status === 0);
    maintenanceActive = true;

    stage = "INTEGRATED_NEGATIVE";
    const restPatch = (actor, slot, value, key = keys.anon, token = actor.access) => request(
      `/rest/v1/${names.table}?slot=eq.${slot}&select=slot,val`,
      "PATCH",
      key,
      token,
      { val: value },
      { Prefer: "return=representation" },
    );
    const blocked = (name, response) => step(
      name,
      [400, 403, 423, 500].includes(response.status) && JSON.stringify(response.data ?? {}).includes("AP09_MAINTENANCE_WRITE_BLOCKED"),
      { http: response.status, maintenanceMarker: JSON.stringify(response.data ?? {}).includes("AP09_MAINTENANCE_WRITE_BLOCKED") },
    );
    blocked("JWT_REST_BLOCKED", await restPatch(actors[0], 1, 1));
    blocked("SERVICE_ROLE_REST_BLOCKED", await restPatch(actors[0], 1, 1, keys.service, keys.service));
    const rpc = await request(`/rest/v1/rpc/${names.rpc}`, "POST", keys.anon, actors[0].access, { p_val: 1 });
    blocked("SECURITY_DEFINER_RPC_BLOCKED", rpc);
    sql("LOCKED_SNAPSHOT", fixtureSnapshot(names, 0, true), "AP09_FIXTURE_SNAPSHOT_OK_END");

    // A fresh database session has no per-run operator GUC and must therefore
    // be blocked even though the managed CLI connects with a privileged role.
    const direct = sql("DIRECT_ROLE_WRITE", `update public.${names.table} set val=1;`, "", true);
    step("DIRECT_NON_OPERATOR_WRITE_BLOCKED", direct.status !== 0 && `${direct.stdout}\n${direct.stderr}`.includes("AP09_MAINTENANCE_WRITE_BLOCKED"));

    sql("CREATE_NEW_TABLE_DURING_MAINTENANCE", `create table public.${names.newTable}(id integer primary key); comment on table public.${names.newTable} is '${names.comment}'; select case when (select count(*) from pg_trigger where tgrelid='public.${names.newTable}'::regclass and tgname like 'kgv_ap09_maintenance_%_guard')=2 then 'AP09_NEW_TABLE_GUARDED_END' else 'AP09_NEW_TABLE_FAIL_END' end as marker;`, "AP09_NEW_TABLE_GUARDED_END");
    const newTableWrite = sql("NEW_TABLE_WRITE", `insert into public.${names.newTable} values (1);`, "", true);
    step("NEW_TABLE_WRITE_BLOCKED", newTableWrite.status !== 0 && `${newTableWrite.stdout}\n${newTableWrite.stderr}`.includes("AP09_MAINTENANCE_WRITE_BLOCKED"));

    const authSnapshot = (name) => {
      const ids = actors.map((a) => { must(UUID.test(a.id), "ACTOR_ID_INVALID"); return "'" + a.id + "'"; }).join(",");
      const tables = [["users", "id"], ["identities", "user_id"], ["sessions", "user_id"], ["refresh_tokens", "user_id"], ["one_time_tokens", "user_id"]];
      const pieces = tables.map(([table, field]) => "(select coalesce(jsonb_agg(to_jsonb(t) order by to_jsonb(t)::text),'[]'::jsonb)::text from auth." + table + " t where t." + field + "::text in (" + ids + "))");
      const query = "select 'AP09_AUTH_SNAPSHOT_' || md5(jsonb_build_array(" + pieces.join(",") + ")::text) || '_END' as marker;";
      const result = sql(name, query, "AP09_AUTH_SNAPSHOT_");
      const marker = result.stdout.match(/AP09_AUTH_SNAPSHOT_([0-9a-f]{32})_END/);
      must(marker, "AUTH_SNAPSHOT_MISSING");
      return marker[1];
    };
    const authBefore = authSnapshot("AUTH_SNAPSHOT_BEFORE");
    const blockedAuth = (name, response, marker) => {
      const provisional = response.status === 500;
      if (provisional) report.pendingServerLog.push(name);
      step(name, (response.status === 403 && marker) || provisional, { http: response.status, hookFirst: marker, provisional, requiresServerLog: provisional });
    };
    const loginBlocked = await request("/auth/v1/token?grant_type=password", "POST", keys.anon, keys.anon, { email: selectedEmails[0], password: readPassword("admin", work) });
    const loginHookMarker = JSON.stringify(loginBlocked.data ?? {}).includes("KGV_MAINTENANCE_AUTH_BLOCKED");
    // Supabase can reach its auth-table write before the token hook. The already
    // isolated trigger proof therefore yields HTTP 500, while a hook-first path
    // yields the controlled 403. Both are a blocked login; reopening is tested below.
    blockedAuth("AUTH_LOGIN_BLOCKED_BY_COMBINED_HOOK_AND_TRIGGERS", loginBlocked, loginHookMarker);
    step("AUTH_LOGIN_PERSISTENCE_UNCHANGED", authSnapshot("AUTH_SNAPSHOT_AFTER_LOGIN") === authBefore);
    const refreshBlocked = await request("/auth/v1/token?grant_type=refresh_token", "POST", keys.anon, keys.anon, { refresh_token: actors[0].refresh });
    const refreshHookMarker = JSON.stringify(refreshBlocked.data ?? {}).includes("KGV_MAINTENANCE_AUTH_BLOCKED");
    blockedAuth("AUTH_REFRESH_BLOCKED_BY_COMBINED_HOOK_AND_TRIGGERS", refreshBlocked, refreshHookMarker);
    step("AUTH_REFRESH_PERSISTENCE_UNCHANGED", authSnapshot("AUTH_SNAPSHOT_AFTER_REFRESH") === authBefore);

    const storageUpload = (path, token, key) => request(
      `/storage/v1/object/${names.bucket}/${path}`,
      "POST",
      key,
      token,
      Buffer.from("blocked"),
      { "content-type": "text/plain", "x-upsert": "false" },
    );
    const storageBlocked = (name, response) => {
      const marker = JSON.stringify(response.data ?? {}).includes("AP09_MAINTENANCE_WRITE_BLOCKED");
      report.pendingServerLog.push(name);
      step(name, [400, 403, 500].includes(response.status), { http: response.status, maintenanceMarker: marker, provisional: true, requiresServerLog: true });
    };
    storageBlocked("STORAGE_USER_UPLOAD_BLOCKED", await storageUpload("user-locked.txt", actors[0].access, keys.anon));
    storageBlocked("STORAGE_SERVICE_UPLOAD_BLOCKED", await storageUpload("service-locked.txt", keys.service, keys.service));
    storageBlocked("STORAGE_SIGNED_UPLOAD_BLOCKED", await request(signedPath, "PUT", keys.anon, null, Buffer.from("blocked"), { "content-type": "text/plain", "x-upsert": "false" }));
    sql("STORAGE_LOCKED_SNAPSHOT", "select case when not exists(select 1 from storage.objects where bucket_id='" + names.bucket + "') and not exists(select 1 from storage.s3_multipart_uploads where bucket_id='" + names.bucket + "') and not exists(select 1 from storage.s3_multipart_uploads_parts where bucket_id='" + names.bucket + "') then 'AP09_STORAGE_UNCHANGED_END' else 'AP09_STORAGE_FAIL_END' end as marker;", "AP09_STORAGE_UNCHANGED_END");
    sql("STORAGE_PROTOCOL_GUARD_COVERAGE", `select case when (select count(*) from pg_trigger where tgname='kgv_ap09_maintenance_write_guard' and tgrelid in ('storage.objects'::regclass,'storage.s3_multipart_uploads'::regclass,'storage.s3_multipart_uploads_parts'::regclass))=3 and (select count(*) from kgv_ap09_maintenance.allowed_storage_object)=18 then 'AP09_STORAGE_PROTOCOLS_GUARDED_END' else 'AP09_STORAGE_PROTOCOLS_FAIL_END' end as marker;`, "AP09_STORAGE_PROTOCOLS_GUARDED_END");

    for (const edge of plan.edgeFunctions) {
      const token = edge.verifyJwt ? actors[0].access : keys.anon;
      const response = await request(`/functions/v1/${edge.slug}`, "POST", keys.anon, token, {});
      step("EDGE_MAINTENANCE_503", response.status === 503 && response.data?.code === "KGV_MAINTENANCE", { slug: edge.slug, http: response.status });
    }

    stage = "RESTORE_EDGE";
    deployRepositoryEdge(repo, plan, step);
    await sleep(5_000);
    const restoredEdge = targetEdge(edgeInventory(repo), plan);
    for (const row of restoredEdge) {
      const original = originalBySlug.get(row.slug);
      step("EDGE_SOURCE_AND_JWT_RESTORED", row.ezbr_sha256 === original.ezbr_sha256 && Boolean(row.verify_jwt) === Boolean(original.verify_jwt), { slug: row.slug, sourceHashMatch: row.ezbr_sha256 === original.ezbr_sha256 });
    }
    targetRestored = true;
    report.edgeRestored = true;
    save();

    stage = "REOPEN";
    const deactivate = runMaintenance(maintenanceScript, [
      "-Mode", "Deaktivieren",
      "-ProjectRef", DEMO,
      "-RunId", maintenanceRun,
      "-ExpectedHistory", "317",
      "-ResultPath", controlResult,
      "-StatePath", statePath,
      "-RepositoryPath", repo,
      "-PlanPath", planPath,
      "-Demo",
      "-ConfirmEdgeTargetRestored",
    ], repo, "MAINTENANCE_DEACTIVATION_FAILED");
    step("COMMON_MAINTENANCE_DEACTIVATED", deactivate.status === 0);
    maintenanceActive = false;
    report.configurationRestored = true;

    stage = "POSITIVE_AFTER_REOPEN";
    const restOpen = await restPatch(actors[0], 1, 2);
    step("REST_WRITE_REOPENED", restOpen.status === 200 && restOpen.data?.[0]?.val === 2, { http: restOpen.status });
    const rpcOpen = await request(`/rest/v1/rpc/${names.rpc}`, "POST", keys.anon, actors[1].access, { p_val: 2 });
    step("RPC_WRITE_REOPENED", rpcOpen.status === 200 && rpcOpen.data?.changed === 1, { http: rpcOpen.status });
    sql("REOPENED_SNAPSHOT", fixtureSnapshot(names, 2, false), "AP09_FIXTURE_SNAPSHOT_OK_END");
    const freshLogin = await login(selectedEmails[0], "admin", keys.anon, work);
    step("AUTH_LOGIN_REOPENED", UUID.test(freshLogin.id));
    await request("/auth/v1/logout?scope=local", "POST", keys.anon, freshLogin.access);
    const storageOpen = await storageUpload("reopened.txt", actors[0].access, keys.anon);
    step("STORAGE_WRITE_REOPENED", storageOpen.status >= 200 && storageOpen.status < 300, { http: storageOpen.status });
    report.status = report.pendingServerLog.length ? "DEMO_INTEGRATED_LOG_REVIEW_REQUIRED" : "DEMO_INTEGRATED_MAINTENANCE_OK";
  } catch (error) {
    report.status = "BLOCKED";
    report.failedStage = stage;
    report.failure = /^[A-Z0-9_.-]{3,160}$/.test(error?.message ?? "") ? error.message : "SANITIZED_EXCEPTION";
    try {
      const control = JSON.parse(readFileSync(controlResult, "utf8"));
      if (control.maintenanceActive === true) maintenanceActive = true;
    } catch {}
    if (activationAttempted && !maintenanceActive && !report.configurationRestored) {
      activationUncertain = true;
      report.status = "CLEANUP_REQUIRED";
    }
  } finally {
    if (maintenanceActive) {
      try {
        if (!targetRestored) {
          deployRepositoryEdge(repo, plan, step);
          targetRestored = true;
          report.edgeRestored = true;
        }
        const result = runMaintenance(maintenanceScript, [
          "-Mode", "Deaktivieren", "-ProjectRef", DEMO, "-RunId", maintenanceRun,
          "-ExpectedHistory", "317", "-ResultPath", controlResult, "-StatePath", statePath,
          "-RepositoryPath", repo, "-PlanPath", planPath, "-Demo", "-ConfirmEdgeTargetRestored",
        ], repo, "EMERGENCY_DEMO_DEACTIVATION_FAILED", true);
        if (result.status === 0) {
          maintenanceActive = false;
          report.configurationRestored = true;
        } else {
          report.status = "CLEANUP_REQUIRED";
        }
      } catch {
        report.status = "CLEANUP_REQUIRED";
      }
    }
    if (!maintenanceActive && !activationUncertain && fixtureReady) {
      try {
        if (bucketReady) {
          const removedObjects = await request(`/storage/v1/object/${names.bucket}`, "DELETE", keys.service, keys.service, { prefixes: ["reopened.txt", "user-locked.txt", "service-locked.txt", "signed-locked.txt"] });
          step("CLEANUP_STORAGE_FILES", [200, 204, 404].includes(removedObjects.status), { http: removedObjects.status });
          const removedBucket = await request(`/storage/v1/bucket/${names.bucket}`, "DELETE", keys.service, keys.service);
          step("CLEANUP_STORAGE_BUCKET", [200, 204, 404].includes(removedBucket.status), { http: removedBucket.status });
          bucketReady = false;
        }
        sql("FIXTURE_CLEANUP", fixtureCleanup(names), "AP09_FIXTURE_CLEAN_END");
        sql("INDEPENDENT_CLEANUP_ABSENCE", "select case when to_regnamespace('" + names.schema + "') is null and to_regnamespace('kgv_ap09_maintenance') is null and to_regclass('public." + names.table + "') is null and to_regclass('public." + names.newTable + "') is null and to_regprocedure('public." + names.rpc + "(integer)') is null and not exists(select 1 from pg_policy where polname='" + names.policy + "') and not exists(select 1 from storage.buckets where id='" + names.bucket + "') and not exists(select 1 from storage.objects where bucket_id='" + names.bucket + "') then 'AP09_CLEANUP_ABSENT_END' else 'AP09_CLEANUP_FAIL_END' end as marker;", "AP09_CLEANUP_ABSENT_END");
        fixtureReady = false;
        report.cleanupVerified = true;
      } catch {
        report.status = "CLEANUP_REQUIRED";
      }
    }
    for (const actor of actors) {
      try { await request("/auth/v1/logout?scope=local", "POST", keys.anon, actor.access); } catch {}
      actor.access = null;
      actor.refresh = null;
    }
    keys = null;
    const clean = report.cleanupVerified && report.configurationRestored && report.edgeRestored && !maintenanceActive && !activationUncertain;
    const complete = clean && ["DEMO_INTEGRATED_MAINTENANCE_OK", "DEMO_INTEGRATED_LOG_REVIEW_REQUIRED"].includes(report.status);
    // Never delete recovery state or local controller evidence after a failed/uncertain run.
    const discardRecovery = complete && report.pendingServerLog.length === 0;
    report.recoveryDirectoryRetained = !discardRecovery;
    if (!discardRecovery) {
      report.recoveryDirectory = work;
      report.encryptedRecoveryStatePresent = existsSync(statePath);
    }
    report.finishedUtc = new Date().toISOString();
    save();
    if (discardRecovery) { try { rmSync(work, { recursive: true, force: true }); } catch {} }
    console.log(report.status);
    process.exitCode = complete ? (report.pendingServerLog.length ? 2 : 0) : 1;
  }
}

function selfTest() {
  const names = fixtureNames("0123456789abcdef");
  const ids = ["00000000-0000-4000-8000-000000000001", "00000000-0000-4000-8000-000000000002"];
  const setup = fixtureSetup(names, ids);
  assert(setup.includes("security definer"));
  assert(setup.includes("enable row level security"));
  assert(fixtureCleanup(names).includes("AP09_FIXTURE_OWNERSHIP"));
  assert(!fixtureCleanup(names).toLowerCase().includes("cascade"));
  assert.throws(() => fixtureNames("bad;drop"));
  console.log("AP09_DEMO_INTEGRATED_STATIC_SELFTEST_OK");
}

if (process.argv[2] === "--self-test") selfTest();
else if (process.argv.length === 3) await main(resolve(process.argv[2]));
else throw new Error("RESULT_PATH_REQUIRED");
