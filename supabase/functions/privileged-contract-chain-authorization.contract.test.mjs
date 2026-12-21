import assert from "node:assert/strict";
import test from "node:test";
import { readFile } from "node:fs/promises";
const lease = await readFile(new URL("./kgv-complete-prepared-lease-contract/index.ts", import.meta.url), "utf8");
const discard = await readFile(new URL("./kgv-discard-prepared-contract/index.ts", import.meta.url), "utf8");
const documentUpload = await readFile(new URL("./kgv-upload-document/index.ts", import.meta.url), "utf8");
for (const [name, source, rights, rpc, actor] of [
  ["prepared lease completion",lease,["pachtvertrag.verwalten"],"complete_prepared_pachtvertrag","p_created_by"],
  ["prepared contract discard",discard,["mitglied.anlegen","dokument.verwalten"],"discard_prepared_contract","p_discarded_by"],
]) {
  test(`${name} validates JWT and named rights before privileged RPC`, () => {
    assert.match(source, /authorization\.startsWith\("Bearer "\)/);
    assert.match(source, /caller\.auth\.getUser\(\)/);
    for (const right of rights) assert.ok(source.includes(`p_fachrecht: "${right}"`));
    assert.doesNotMatch(source, /caller\.rpc\("has_effective_permission"/);
    assert.ok(source.includes(`admin.rpc("${rpc}"`));
    assert.ok(source.includes(`${actor}: user`));
  });
}
const archiveStart = documentUpload.indexOf('if (action === "archive")');
const archiveEnd = documentUpload.indexOf('if (action === "reserve_historical_contract_number")');
assert.ok(archiveStart >= 0 && archiveEnd > archiveStart);
const archive = documentUpload.slice(archiveStart, archiveEnd);
const authStart = documentUpload.indexOf('async function requireAdmin(authHeader');
const authEnd = documentUpload.indexOf('async function requireHistoricalContractRegistration');
assert.ok(authStart >= 0 && authEnd > authStart);
const archiveAuth = documentUpload.slice(authStart, authEnd);
const archiveSql = await readFile(new URL("../migrations/20261124173955_fr2_08_document_security_cutover.sql", import.meta.url), "utf8");
const sessionSql = await readFile(new URL("../migrations/20261127224942_ap07_archive_verified_session.sql", import.meta.url), "utf8");

test("archive verifies caller, named archive right, password and session before service-only RPC", () => {
  assert.match(documentUpload, /supabaseAdmin\.auth\.getUser\(jwt\)/);
  assert.match(archiveAuth, /await authenticateDocumentUser\(authHeader\)/);
  assert.match(archiveAuth, /p_fachrecht: "dokument\.archivieren"/);
  assert.match(archiveAuth, /if \(permissionError \|\| permitted !== true\)/);
  assert.match(archive, /const documentId = Number\(payload\.document_id\)/);
  assert.match(archive, /!Number\.isSafeInteger\(documentId\) \|\| documentId <= 0/);
  const steps = [
    "await requireAdmin(authHeader)",
    "if (!auth.ok)",
    "if (!await verifyArchivePassword(password))",
    "claims.sub !== auth.userId",
    "sessionId = claims.session_id",
    '.rpc("fr208_archive_dokument_service"',
  ].map(step => archive.indexOf(step));
  assert.ok(steps.every((step, index) => step >= 0 && (index === 0 || step > steps[index - 1])));
  assert.match(archive, /p_dokument_id: documentId, p_actor: auth\.userId, p_reason: reason, p_session_id: sessionId/);
  assert.doesNotMatch(archive, /payload\.(?:session_id|actor)/);
  assert.match(archive, /Number\(archivedId\) !== documentId/);
});

test("archive RPC locks current document, checks scope and protects signed or linked agreements before update", () => {
  const start = archiveSql.indexOf("CREATE OR REPLACE FUNCTION public.fr208_archive_dokument_service(");
  const end = archiveSql.indexOf("REVOKE ALL ON FUNCTION public.fr208_archive_dokument_service(", start);
  assert.ok(start >= 0 && end > start);
  const rpc = archiveSql.slice(start, end);
  const guards = [
    "auth.role() IS DISTINCT FROM 'service_role'",
    "WHERE d.id=p_dokument_id FOR UPDATE",
    "ap02_has_effective_right('dokument.archivieren')",
    "ap02_can_read_mitglied(v_d.mitglied_id::bigint)",
    "can_access_own_lease_parcel(v_d.parzelle_id::bigint)",
    "v_d.unterzeichnet IS TRUE",
    "public.pachtvertragsfassung WHERE dokument_id=v_d.id",
    "public.dokument_wartungsvertrag_zuordnung WHERE dokument_id=v_d.id",
    "UPDATE public.dokument",
  ].map(guard => rpc.indexOf(guard));
  assert.ok(guards.every((guard, index) => guard >= 0 && (index === 0 || guard > guards[index - 1])));
  assert.match(sessionSql, /p_session_id IS NULL/);
  assert.match(sessionSql, /NOT public\.fr212_actor_session_valid\(\)/);
  assert.match(sessionSql, /REVOKE ALL ON FUNCTION public\.fr208_archive_dokument_service\(bigint,uuid,text,uuid\) FROM PUBLIC,anon,authenticated/);
  assert.match(sessionSql, /GRANT EXECUTE ON FUNCTION public\.fr208_archive_dokument_service\(bigint,uuid,text,uuid\) TO service_role/);
  assert.match(sessionSql, /REVOKE EXECUTE ON FUNCTION public\.fr208_archive_dokument_service\(bigint,uuid,text\) FROM service_role/);
});
