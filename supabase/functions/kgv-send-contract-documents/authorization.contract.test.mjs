import assert from "node:assert/strict";
import test from "node:test";
import { readFile } from "node:fs/promises";

const source = await readFile(new URL("./index.ts", import.meta.url), "utf8");

test("contract dispatch validates the caller JWT before the privileged dispatch path", async () => {
  assert.match(source, /authorization\.startsWith\("Bearer "\)/);
  assert.match(source, /createClient\(url, required\("SUPABASE_ANON_KEY"\), \{ global: \{ headers: \{ Authorization: authorization \} \} \}\)/);
  assert.match(source, /caller\.auth\.getUser\(\)/);
  assert.match(source, /Keine gültige Session/);
  assert.match(source, /caller\.rpc\("fr209_claim_contract_dispatch", \{ p_versandinstanz_id: dispatchId \}\)/);
  assert.match(source, /caller\.rpc\("fr213_claim_serial_mail", \{p_dispatch:dispatchId\}\)/);
  assert.match(source, /claims\.sub!==identity\.user\.id/);
  assert.match(source, /claimError \|\| !Array\.isArray\(claim\) \|\| claim\.length !== 1 \|\| String\(claim\[0\]\.id\) !== String\(dispatchId\)/);
  assert.doesNotMatch(source, /caller\.rpc\("claim_contract_dispatch"/);
  const stages = ["caller.auth.getUser()", 'caller.rpc("fr213_claim_serial_mail"', 'caller.rpc("fr209_claim_contract_dispatch"', "claimed = true", 'admin.from("versandinstanz_dokument_snapshot")'].map(value => source.indexOf(value));
  assert.ok(stages.every((index,i) => index >= 0 && (i === 0 || index > stages[i-1])));
  const sql = await readFile(new URL("../../migrations/20261124192619_fr209_vorgaenge_kommunikation.sql", import.meta.url), "utf8");
  assert.match(sql, /ALTER FUNCTION public\.claim_contract_dispatch\(bigint\) RENAME TO fr209_claim_contract_dispatch/);
  assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.fr209_claim_contract_dispatch\(bigint\) TO authenticated/);
  assert.match(sql, /CREATE FUNCTION public\.claim_contract_dispatch[\s\S]*?RAISE EXCEPTION 'Versandclient aktualisieren' USING ERRCODE='PT503'/);
});

test("both dispatch modes bind reservation to verified caller session before SMTP", () => {
  const identity = source.indexOf("caller.auth.getUser()");
  const session = source.indexOf("actorSession = claims.session_id");
  const claim = source.indexOf('caller.rpc("fr213_claim_serial_mail"');
  const reserve = source.indexOf('admin.rpc("fr209_reserve_contract_mail"');
  const send = source.indexOf("transport.sendMail(");
  assert.ok(identity >= 0 && identity < session && session < claim && claim < reserve && reserve < send);
  assert.match(source, /admin\.rpc\("fr213_reserve_serial_mail", \{[^}]*p_session:actorSession\}/);
  assert.match(source, /admin\.rpc\("fr209_reserve_contract_mail", \{[^}]*p_session: actorSession \}/);
  assert.match(source, /if \(reserveError \|\| reserved !== true\) throw new Error\("Reservation denied"\)/);
  assert.doesNotMatch(source, /serialSession/);
});

test("club document dispatch also reserves with verified live session before SMTP", async () => {
  const club = await readFile(new URL("../kgv-send-club-documents/index.ts", import.meta.url), "utf8");
  const stages = ["caller.auth.getUser()", "actorSession = claims.session_id", 'caller.rpc("ap02_has_effective_right"', 'admin.rpc("fr209_reserve_club_mail"', "transport.sendMail("].map(s => club.indexOf(s));
  assert.ok(stages.every((index, i) => index >= 0 && (i === 0 || index > stages[i-1])));
  assert.match(club, /claims\.sub!==identity\.user\.id/);
  assert.match(club, /admin\.rpc\("fr209_reserve_club_mail", \{[^}]*p_session: actorSession \}/);
  assert.match(club, /if \(reserveError\) return json/);
});
