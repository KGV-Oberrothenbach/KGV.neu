import assert from "node:assert/strict";
import test from "node:test";
import { type ExportDefinition } from "../../models/export/export-definition";
import { type ExportFilter } from "../../models/export/export-filter";
import { executeExportWithDataAccess } from "./export-service";

const columns = [{ export_key: "x", column_key: "garten_nr", label_kurz: null, label_lang: null, sortierung: 10, standard_sichtbar: true, ist_sortierspalte: true }];
const filter = (overrides: Partial<ExportFilter> = {}): ExportFilter => ({ export_key: "x", filter_key: "jahr", label: "Jahr", typ: "select", optionen_json: null, parameter_name: "p_jahr", wert_typ: "integer", standardwert_json: null, pflicht: false, sortierung: 10, ...overrides });
const definition = (overrides: Partial<ExportDefinition> = {}): ExportDefinition => ({ export_key: "x", titel: "Test", beschreibung: null, quelle_typ: "rpc", quelle_name: "rpc_export_test", aktiv: true, standard_sortierung: "garten_nr", standard_ausgabe: "csv", erlaubt_csv: true, erlaubt_pdf: true, ...overrides });

test("executes all normal RPC export definitions through metadata without export-key branches", async () => {
  const called: Array<{ exportKey: string; parameters: Record<string, unknown> }> = [];
  const data = { executeRpcExport: async (exportKey: string, parameters: Record<string, unknown>) => { called.push({ exportKey, parameters }); return [{ garten_nr: "10" }, { garten_nr: "2" }]; }, readTableOrViewExport: async () => { throw new Error("RPC-Exporte dürfen nicht über einen View-Pfad geladen werden."); } };
  const cases: Array<{ exportKey: string; filters: ExportFilter[]; values: Record<string, string>; parameters: Record<string, unknown> }> = [
    { exportKey: "arbeitsstunden_uebersicht", filters: [filter()], values: { jahr: "2026" }, parameters: { p_jahr: 2026 } },
    { exportKey: "jahresablesung_status", filters: [filter()], values: { jahr: "2026" }, parameters: { p_jahr: 2026 } },
    { exportKey: "datenschutz_aktive_mitglieder", filters: [], values: {}, parameters: {} },
    { exportKey: "zaehler_eichfaelligkeit", filters: [filter({ filter_key: "medium", parameter_name: "p_medium", wert_typ: "string" })], values: { medium: "wasser" }, parameters: { p_medium: "wasser" } },
  ];
  for (const entry of cases) {
    const result = await executeExportWithDataAccess(data, { definition: definition({ export_key: entry.exportKey, quelle_name: `rpc_export_${entry.exportKey}_json` }), filters: entry.filters, columns, values: entry.values });
    assert.equal(result.recordCount, 2);
    assert.deepEqual(result.rows, [{ garten_nr: "10" }, { garten_nr: "2" }]);
  }
  assert.deepEqual(called, cases.map(({ exportKey, parameters }) => ({ exportKey, parameters })));
});

test("executes RFID through its metadata-driven RPC and keeps all result rows", async () => {
  const data = { executeRpcExport: async (exportKey: string, parameters: Record<string, unknown>) => { assert.equal(exportKey, "rfid_status"); assert.deepEqual(parameters, {}); return Array.from({ length: 501 }, (_, index) => ({ garten_nr: String(index + 1) })); }, readTableOrViewExport: async () => { throw new Error("RFID darf nicht über einen View-Pfad geladen werden."); } };
  const result = await executeExportWithDataAccess(data, { definition: definition({ export_key: "rfid_status", quelle_typ: "rpc", quelle_name: "rpc_export_rfid_status" }), filters: [], columns, values: {} });
  assert.equal(result.recordCount, 501);
  assert.equal(result.rows.length, 501);
  assert.equal(result.standardSortierung, "garten_nr");
});

test("uses the server-side member list RPC and validates required typed filters", async () => {
  let calls = 0;
  const data = { executeRpcExport: async (exportKey: string, parameters: Record<string, unknown>) => { calls++; assert.equal(exportKey, "mitgliederliste"); assert.deepEqual(parameters, {}); return [{ gaerten: "2, 10" }]; }, readTableOrViewExport: async () => { throw new Error("Die Mitgliederliste muss über das Export-Gateway geladen werden."); } };
  const memberList = definition({ export_key: "mitgliederliste", quelle_name: "rpc_export_mitgliederliste_json", standard_sortierung: "name" });
  const result = await executeExportWithDataAccess(data, { definition: memberList, filters: [], columns, values: {} });
  assert.equal(result.rows[0].gaerten, "2, 10");
  await assert.rejects(() => executeExportWithDataAccess(data, { definition: memberList, filters: [filter({ filter_key: "ansicht", label: "Ansicht", parameter_name: "p_ansicht", wert_typ: "string", pflicht: true })], columns, values: { ansicht: null } }), /Ansicht.*erforderlich/);
  assert.equal(calls, 1, "Fehlende Pflichtfilter müssen vor dem Gateway-Aufruf abgewiesen werden.");
});

test("normalizes boolean, integer, string and null RPC values", async () => {
  let payload: Record<string, unknown> = {};
  const data = { executeRpcExport: async (_source: string, parameters: Record<string, unknown>) => { payload = parameters; return []; }, readTableOrViewExport: async () => [] };
  await executeExportWithDataAccess(data, { definition: definition(), filters: [filter({ filter_key: "jahr", parameter_name: "p_jahr", wert_typ: "integer" }), filter({ filter_key: "offen", parameter_name: "p_offen", wert_typ: "boolean" }), filter({ filter_key: "text", parameter_name: "p_text", wert_typ: "string" }), filter({ filter_key: "leer", parameter_name: "p_leer", wert_typ: "string" })], columns, values: { jahr: "2026", offen: "false", text: "abc", leer: "" } });
  assert.deepEqual(payload, { p_jahr: 2026, p_offen: false, p_text: "abc", p_leer: null });
});
