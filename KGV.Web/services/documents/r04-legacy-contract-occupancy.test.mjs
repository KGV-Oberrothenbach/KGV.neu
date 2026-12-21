import assert from "node:assert/strict";
import test from "node:test";
import { loadHistoricalContractLegacyOccupancies, registerHistoricalContract } from "../../repositories/documents/historical-contract-registration-repository.ts";

test("Legacy occupancy lookup and registration keep IDs separate and old drafts use the old RPC", async () => {
  const calls = [];
  const original = globalThis.fetch;
  globalThis.fetch = async (url, opts) => {
    calls.push({url, body: JSON.parse(opts.body)});
    return new Response("[]", {status:200});
  };
  const club={supabaseUrl:"https://synthetic.invalid",supabasePublishableKey:"test"};
  const session={accessToken:"test"};
  const input={operationId:"operation",documentId:10,documentTypeCode:"historischer_pv_folgevertrag",contractDate:"2010-01-01",
    signed:true,leaseRelationshipIds:[30],previousEndDates:{},partyMemberIds:[1],membershipEnds:[],activityStatusChanges:[]};
  try {
    await loadHistoricalContractLegacyOccupancies(club,session,1);
    await registerHistoricalContract(club,session,input);
    await registerHistoricalContract(club,session,{...input,legacyOccupancyIds:[20,21]});
    assert.ok(calls[0].url.endsWith("/get_historical_contract_legacy_occupancies"));
    assert.deepEqual(calls[0].body,{p_mitglied_id:1});
    assert.ok(calls[1].url.endsWith("/register_historischen_pachtvertrag"));
    assert.equal("p_belegung_ids" in calls[1].body,false);
    assert.ok(calls[2].url.endsWith("/register_historischen_pachtvertrag_mit_belegung"));
    assert.deepEqual(calls[2].body,{...calls[1].body,p_belegung_ids:[20,21]});
  } finally { globalThis.fetch=original; }
});

test("New lease signing calls imported validation and maintenance nonextension sends the selected board date",async()=>{
  const {readFile}=await import("node:fs/promises");
  const lease=await readFile(new URL("../../features/contracts/LeaseContractFlow.tsx",import.meta.url),"utf8");
  const maintenance=await readFile(new URL("../../features/maintenance/MaintenanceContinuationPanel.tsx",import.meta.url),"utf8");
  assert.match(lease,/import\s*\{[^}]*\bvalidateLeaseContractDraft\b[^}]*\}\s*from "\.\.\/\.\.\/services\/contracts\/lease-service"/);
  assert.match(lease,/validateLeaseContractDraft\(\{ \.\.\.data, leaseRelationship: relationship \}, draft\)/);
  assert.match(maintenance,/boardDecisionDate: initiator === "mitglied" \? undefined : boardDate/);
});
