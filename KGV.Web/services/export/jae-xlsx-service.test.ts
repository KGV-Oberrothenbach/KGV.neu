import assert from "node:assert/strict";
import test from "node:test";
import { readFile } from "node:fs/promises";
import { createJaeWorkbook } from "./jae-xlsx-service";

const base = { jahr: 2026, parzelle_id: 12, parzelle: "12", mitglied_id: 987654321, pachtbezug: "Pächter Neu", bezug_typ: "paechter" as const, ist_vereinsgarten: false, umlagefaehig: true, zaehler_id: 3, zaehlernummer: "W-3", von_datum: "2026-01-01", bis_datum: "2026-12-31", start_ablesung_id: 1, end_ablesung_id: 2, startstand: 10, endstand: 16, verbrauch: 6, grund: "normal" as const, berechenbar: true, fehlercode: null, fehlertext: null };
test("JAE uses the repository template and preserves its legacy layout", async () => {
  const template = await readFile(new URL("../../public/templates/exports/JAE_Vorlage.xlsx", import.meta.url));
  const workbook = await createJaeWorkbook({ year: 2026, parcelAreas: new Map([[12, 285.34]]), segments: [{ ...base, medium: "Wasser" }, { ...base, medium: "Strom", zaehler_id: 4, zaehlernummer: "S-4", verbrauch: 9 }, { ...base, medium: "Wasser", bezug_typ: "leerstand", mitglied_id: null, pachtbezug: "Leerstand", von_datum: "2026-06-01", berechenbar: false, verbrauch: null, fehlercode: "WECHSELABLESUNG_FEHLT", fehlertext: "Übergangsablesung fehlt." }, { ...base, medium: "Wasser", parzelle: "V12", bezug_typ: "verein", ist_vereinsgarten: true, pachtbezug: "Verein", zaehler_id: 5, verbrauch: 4 }, { ...base, medium: "Wasser", parzelle: "Vereinsgarten nur Text", bezug_typ: "paechter", ist_vereinsgarten: false, zaehler_id: 6, verbrauch: 3, umlagefaehig: false }] }, template.buffer.slice(template.byteOffset, template.byteOffset + template.byteLength));
  const legacy = workbook.getWorksheet("Tabelle1")!; const extended = workbook.getWorksheet("JAE erweitert")!;
  assert.equal(legacy.getCell("B2").value, "Ablesedaten 2026"); assert.equal(legacy.getCell("B4").value, "Garten"); assert.equal(legacy.getCell("I4").value, "Gartengröße"); assert.equal(legacy.getColumn("B").width, 16.42578125); assert.equal(legacy.getRow(4).height, 20.25); assert.equal(legacy.pageSetup.orientation, "landscape"); assert.equal(legacy.getCell("B4").font.bold, true); assert.equal(legacy.getCell("B4").alignment.horizontal, "center"); assert.equal(extended.getCell("F4").value, "leerstand"); assert.equal(extended.getCell("H5").value, "Ja"); assert.equal(extended.getCell("H6").value, "Nein"); assert.equal(extended.getCell("O4").value, "Nein"); assert.equal(extended.getCell("R4").value, "Ja"); assert.equal(extended.getCell("A8").value, "Wasser gesamt umlagefähig"); assert.equal(extended.getCell("B8").value, 10);
  workbook.eachSheet((sheet) => sheet.eachRow((row) => row.eachCell((cell) => assert.doesNotMatch(cell.text, /987654321/, "mitglied_id must remain internal"))));
});

test("JAE exports four server-side main/sub-meter rows without formulas", async () => {
  const template = await readFile(new URL("../../public/templates/exports/JAE_Vorlage.xlsx", import.meta.url));
  const rows = [["strom","Nord",40,30,10,"kWh",true,false,null],["strom","Süd",20,25,-5,"kWh",true,true,null],["wasser","Nord",10,10,0,"m³",true,false,null],["wasser","Süd",null,null,null,"m³",false,false,"Ablesung fehlt"]].map(([medium,anlagenbereich,hauptzaehler_verbrauch,unterzaehler_verbrauch,differenz,einheit,berechenbar,pruefbeduerftig,fehlertext]) => ({ jahr:2026,medium,anlagenbereich,hauptzaehler_verbrauch,unterzaehler_verbrauch,differenz,einheit,berechenbar,pruefbeduerftig,fehlercode:fehlertext?"ENDABLESUNG_FEHLT":null,fehlertext })) as any;
  const workbook = await createJaeWorkbook({ year:2026,parcelAreas:new Map(),segments:[] },template.buffer.slice(template.byteOffset,template.byteOffset+template.byteLength),rows);
  const sheet=workbook.getWorksheet("Haupt-Unterzähler")!; assert.equal(sheet.rowCount,5); assert.equal(sheet.getCell("F3").value,-5); assert.equal(sheet.getCell("I3").value,"Ja"); assert.equal(sheet.getCell("F4").value,0); assert.equal(sheet.getCell("H5").value,"Nein"); assert.equal(sheet.getCell("I5").value,null); assert.equal(sheet.getCell("J5").value,"Ablesung fehlt"); assert.equal(sheet.getCell("F2").formula,undefined);
});

test("JAE document workbook serializes and reopens without streaming dependencies", async () => {
  const template = await readFile(new URL("../../public/templates/exports/JAE_Vorlage.xlsx", import.meta.url));
  const workbook = await createJaeWorkbook({ year: 2026, parcelAreas: new Map(), segments: [] }, template.buffer.slice(template.byteOffset, template.byteOffset + template.byteLength));
  const bytes = await workbook.xlsx.writeBuffer();
  const reopened = new (workbook.constructor as { new (): typeof workbook })();
  await reopened.xlsx.load(bytes);
  assert.equal(reopened.getWorksheet("Tabelle1")?.getCell("B2").value, "Ablesedaten 2026");
  assert.ok(reopened.getWorksheet("JAE erweitert"));
  assert.ok(reopened.getWorksheet("Haupt-Unterzähler"));
});

test("JAE loads the official browser workbook lazily, never the Node document entry", async () => {
  const source = await readFile(new URL("./jae-xlsx-service.ts", import.meta.url), "utf8");
  assert.doesNotMatch(source, /^import (?!type\b).*from ["']exceljs(?:\/[^"']*)?["']/m);
  assert.doesNotMatch(source, /exceljs\/lib\//);
  assert.match(source, /await import\("exceljs\/dist\/exceljs\.min\.js"\)/);
});
