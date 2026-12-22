import type { ClubContext } from "../../models/auth/club";
import type ExcelJS from "exceljs";
// ExcelJS is loaded only when an XLSX export is requested, using its browser bundle.
import type { BrowserSession } from "../../lib/supabase-auth";
import { callSupabaseRpc } from "../../lib/supabase/rpc-client";
import type { AnnualConsumptionSegment, MainSubMeterDifference } from "../../repositories/readings/annual-consumption-repository";
import { jaeExtendedHeaders, type JaeExportInput } from "../../models/export/jae-export";

const natural = new Intl.Collator("de", { numeric: true, sensitivity: "base" });
const medium = (value: string) => value.toLocaleLowerCase("de");
const segmentsSorted = (segments: AnnualConsumptionSegment[]) => [...segments].sort((a, b) => natural.compare(a.parzelle, b.parzelle) || a.von_datum.localeCompare(b.von_datum) || natural.compare(a.medium, b.medium) || natural.compare(a.zaehlernummer, b.zaehlernummer));
const download = (content: ArrayBuffer, fileName: string) => { const url = URL.createObjectURL(new Blob([content], { type: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" })); const link = document.createElement("a"); link.href = url; link.download = fileName; link.click(); URL.revokeObjectURL(url); };

function fillLegacySheet(sheet: ExcelJS.Worksheet, input: JaeExportInput) {
  sheet.getCell("B2").value = `Ablesedaten ${input.year}`;
  for (let row = 5; row <= sheet.rowCount; row++) for (let column = 2; column <= 9; column++) sheet.getCell(row, column).value = null;
  const grouped = new Map<number, AnnualConsumptionSegment[]>(); input.segments.forEach((segment) => { const entries = grouped.get(segment.parzelle_id) ?? []; entries.push(segment); grouped.set(segment.parzelle_id, entries); });
  let row = 5; for (const entries of [...grouped.values()].sort((a, b) => natural.compare(a[0].parzelle, b[0].parzelle))) { const water = entries.find((segment) => medium(segment.medium) === "wasser"); const electricity = entries.find((segment) => medium(segment.medium) === "strom"); const area = input.parcelAreas.get(entries[0].parzelle_id) ?? null; const values = [entries[0].parzelle, water?.startstand ?? null, water?.endstand ?? null, water?.verbrauch ?? null, electricity?.startstand ?? null, electricity?.endstand ?? null, electricity?.verbrauch ?? null, area]; values.forEach((value, index) => { sheet.getCell(row, index + 2).value = value; }); row++; }
}

function createExtendedSheet(workbook: ExcelJS.Workbook, input: JaeExportInput) {
  const sheet = workbook.addWorksheet("JAE erweitert", { pageSetup: { orientation: "landscape", fitToWidth: 1 } }); sheet.views = [{ state: "frozen", ySplit: 1, showGridLines: false }]; sheet.addRow(jaeExtendedHeaders); const header = sheet.getRow(1); header.font = { bold: true, color: { argb: "FFFFFFFF" } }; header.fill = { type: "pattern", pattern: "solid", fgColor: { argb: "FF2E7D32" } }; header.alignment = { horizontal: "center", vertical: "middle" }; header.height = 24;
  for (const segment of segmentsSorted(input.segments)) { sheet.addRow([segment.parzelle, `${segment.zaehler_id}:${segment.von_datum}`, segment.von_datum, segment.bis_datum, segment.pachtbezug, segment.bezug_typ, segment.bezug_typ === "leerstand" ? "Ja" : "Nein", segment.ist_vereinsgarten ? "Ja" : "Nein", segment.medium, segment.zaehlernummer, segment.startstand, segment.endstand, segment.verbrauch, segment.grund, segment.berechenbar ? "Ja" : "Nein", segment.fehlercode, segment.fehlertext, segment.umlagefaehig ? "Ja" : "Nein", input.parcelAreas.get(segment.parzelle_id) ?? null]); }
  sheet.columns.forEach((column) => { column.width = 16; }); sheet.getColumn(5).width = 24; sheet.getColumn(17).width = 42; sheet.getColumn(19).width = 14; sheet.getColumn(3).numFmt = "dd.mm.yyyy"; sheet.getColumn(4).numFmt = "dd.mm.yyyy"; [11, 12, 13, 19].forEach((index) => { sheet.getColumn(index).numFmt = "0.00"; });
  const firstTotal = sheet.rowCount + 2; const usable = input.segments.filter((segment) => segment.umlagefaehig && segment.berechenbar && segment.verbrauch !== null); [["Wasser gesamt umlagefähig", usable.filter((segment) => medium(segment.medium) === "wasser").reduce((total, segment) => total + segment.verbrauch!, 0)], ["Strom gesamt umlagefähig", usable.filter((segment) => medium(segment.medium) === "strom").reduce((total, segment) => total + segment.verbrauch!, 0)]].forEach(([label, value], index) => { const labelCell = sheet.getCell(firstTotal + index, 1); const valueCell = sheet.getCell(firstTotal + index, 2); labelCell.value = label; valueCell.value = value as number; labelCell.font = valueCell.font = { bold: true }; valueCell.numFmt = "0.00"; });
}

function createMainSubMeterSheet(workbook: ExcelJS.Workbook, year: number, rows: MainSubMeterDifference[]) {
  if (workbook.getWorksheet("Haupt-Unterzähler")) workbook.removeWorksheet("Haupt-Unterzähler");
  const sheet = workbook.addWorksheet("Haupt-Unterzähler");
  sheet.addRow(["Abrechnungsjahr", "Medium", "Anlagenbereich", "Hauptzählerverbrauch", "Unterzählerverbrauch", "Differenz", "Einheit", "Berechenbar", "Prüfbedürftig", "Fehlergrund"]);
  sheet.getRow(1).font = { bold: true };
  for (const row of rows) sheet.addRow([year, row.medium, row.anlagenbereich, row.hauptzaehler_verbrauch, row.unterzaehler_verbrauch, row.differenz, row.einheit, row.berechenbar ? "Ja" : "Nein", row.berechenbar && row.pruefbeduerftig ? "Ja" : row.berechenbar ? "Nein" : null, row.fehlertext ?? null]);
  [4,5,6].forEach(index => sheet.getColumn(index).numFmt = "0.00"); sheet.columns.forEach(column => { column.width = 20; }); sheet.getColumn(10).width = 48;
}

export async function createJaeWorkbook(input: JaeExportInput, template: ArrayBuffer, differences: MainSubMeterDifference[] = []) { const { default: excel } = await import("exceljs/dist/exceljs.min.js"); const workbook = new excel.Workbook(); await workbook.xlsx.load(template); const legacy = workbook.getWorksheet("Tabelle1"); if (!legacy) throw new Error("JAE-Vorlage enthält Tabelle1 nicht."); fillLegacySheet(legacy, input); if (workbook.getWorksheet("JAE erweitert")) workbook.removeWorksheet("JAE erweitert"); createExtendedSheet(workbook, input); createMainSubMeterSheet(workbook, input.year, differences); return workbook; }
export async function downloadJaeXlsx(club: ClubContext, session: BrowserSession, year: number) { const [{ segments, differences, parcels }, response] = await Promise.all([callSupabaseRpc<{ segments: AnnualConsumptionSegment[]; differences: MainSubMeterDifference[]; parcels: { id: number; flaeche_qm: number | null }[] }>({ club, session }, "rpc_fr211_jae_export", { p_jahr: year }), fetch("/templates/exports/JAE_Vorlage.xlsx")]); if (!response.ok) throw new Error("JAE-Vorlage konnte nicht geladen werden."); const workbook = await createJaeWorkbook({ year, segments, parcelAreas: new Map(parcels.map((parcel) => [parcel.id, parcel.flaeche_qm])) }, await response.arrayBuffer(), differences); download(await workbook.xlsx.writeBuffer() as ArrayBuffer, `${year}_JAE.xlsx`); }
