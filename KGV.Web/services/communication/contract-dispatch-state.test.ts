import test from "node:test";
import assert from "node:assert/strict";
import { describeContractDispatch } from "./contract-dispatch-state.ts";

test("uncertain in-flight dispatch explains the persisted error and blocks sends", () => {
  const state = describeContractDispatch({status:"wird_versendet", letzter_fehler:"Versandstatus unklar; manuelle Klärung erforderlich."});
  assert.match(state.label, /Klärung erforderlich/);
  assert.match(state.error!, /manuelle Klärung/);
  assert.equal(state.canSend, false);
  assert.equal(state.canRedispatch, false);
});
test("ordinary in-flight dispatch is not mistakenly marked failed", () => {
  assert.deepEqual(describeContractDispatch({status:"wird_versendet",letzter_fehler:null}), {label:"Versand läuft",error:null,canSend:false,canRedispatch:false});
});
test("server's retry and explicit redispatch states remain distinct", () => {
  for (const status of ["bereit","fehler","teilweise_fehlerhaft"] as const) {
    const state = describeContractDispatch({status,letzter_fehler:null});
    assert.equal(state.canSend,true);
    assert.equal(state.canRedispatch,false);
  }
  const done = describeContractDispatch({status:"versendet",letzter_fehler:null});
  assert.equal(done.canSend,false);
  assert.equal(done.canRedispatch,true);
});
