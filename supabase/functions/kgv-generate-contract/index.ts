import { createClient } from "npm:@supabase/supabase-js@2";
import { PDFDocument, PDFName, StandardFonts, rgb } from "npm:pdf-lib@1.17.1";
import { usesPersistentMembershipSignatures } from "./membership-application-policy.ts";
import { isEligibleLeaseTenantRecord } from "./lease-contract-policy.ts";
import { buildLeaseV10Fields } from "./pachtvertrag-v10-fields.mjs";
import { buildLeaseEvidenceFields } from "./lease-evidence-fields.mjs";
import {
  assertLeaseSignaturePartyMatch,
  createSupabaseLeaseSignatureStore,
  createSupabaseTemplateStore,
  drawPdfTemplate as drawSharedPdfTemplate,
  loadPersistentLeaseV4Signatures as loadSharedPersistentLeaseV4Signatures,
  loadPublishedPdfTemplate as loadSharedPublishedPdfTemplate,
} from "./pdf-rendering-core.mjs";

const cors = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, apikey, content-type", "Access-Control-Allow-Methods": "POST, OPTIONS" };
const json = (status: number, body: unknown) => new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });
const createRequestId = () => crypto.randomUUID();
const errorResponse = (status: number, errorCode: string, message: string, requestId: string) => json(status, { success: false, error_code: errorCode, message, request_id: requestId });
type ContractType = "mitgliedsantrag" | "mitgliedsvertrag" | "pachtvertrag" | "wartungsvertrag" | "wartungsvertrag_verlaengerung" | "parzellenprotokoll" | "aufnahmebestaetigung";
type LegalRepresentativeRequest = { mode: "existing" | "manual"; member_id?: number; vorname?: string; nachname?: string; adresse_abweichend?: boolean; adresse?: string; plz?: string; ort?: string };
type RequestBody = { action?: "preview" | "finalize" | "sign-existing"; type?: ContractType; member_id?: number; kommunikationsvorgang_id?: number; parcel_id?: number; start_date?: string; member_fee?: number; admission_fee?: number; representative?: LegalRepresentativeRequest; signature_application_member?: string; signature_privacy_member?: string; signature_application_representative?: string; signature_privacy_representative?: string; signature_application_secondary?: string; signature_privacy_secondary?: string; signature_member?: string; signature_secondary?: string; signature_board?: string; signature_board2?: string; has_previous_contract?: boolean; previous_contract_date?: string; include_secondary_member?: boolean; secondary_member_id?: number; effective_date?: string; handover_date?: string; additional_agreements?: string; club_signatory?: string; club_documents_snapshot?: string; protocol_id?: number; protocol_type?: string; protocol_reason?: string; protocol_condition?: string; protocol_agreement?: string; board2_id?: number; companion_name?: string; photos?: string[]; source_document_id?: number; source_kommunikationsvorgang_id?: number; source_revision?: number };
type ClubConfigurationSnapshot = { vereinName: string; kurzname: string; registerangabe: string; strasse: string; plz: string; ort: string; standardEmail: string; standardTelefon: string; website: string; kontoinhaber: string; bankname: string; iban: string; bic: string; verwendungszweckMitgliedsantrag: string; verwendungszweckPachtvertrag: string; dokumentOrt: string; standardHinweistext: string; datenschutzText: string; datenschutzVersion: string; datenschutzStand: string };
type PdfTemplateDescriptor = { templateKey: string; expectedFieldSpecVersions: readonly string[]; expectedRendererVersion: string; requiredFieldsByVersion: Record<string, readonly string[]>; displayName: string };
type PreparedSignaturePosition = { signatur_schluessel: string; status: string; storage_bucket: string | null; storage_path: string | null; signatur_sha256: string | null; unterzeichner_name_snapshot: string | null; vereinsfunktion_bezeichnung_snapshot: string | null; vertretung_id: number | null; vertretene_funktion_bezeichnung_snapshot: string | null };

const membershipApplicationTemplateKey = "mitgliedsantrag";
const membershipApplicationFieldSpecV2 = "mitgliedsantrag-field-spec/v2";
const membershipApplicationFieldSpecV4 = "mitgliedsantrag-field-spec/v4";
const membershipApplicationFieldSpecV5 = "mitgliedsantrag-field-spec/v5";
const membershipApplicationFieldSpecV6 = "mitgliedsantrag-field-spec/v6";
// The v1 field spec is expressed in renderer-neutral top-left coordinates. The
// published MAUI/PdfSharpCore version is therefore the approved source contract
// for the pdf-lib renderer as well; a different version is rejected explicitly.
const membershipApplicationRendererVersion = "top-left/v1";
const membershipApplicationRequiredFieldsV2 = ["ausstellungsdatum", "dokument_ort", "mitglied_name", "mitglied_vorname", "mitglied_geburtsdatum", "mitglied_aufnahme_ab", "mitglied_telefon", "mitglied_mobil", "mitglied_email", "mitglied_anschrift_mehrzeilig", "zweite_partei_bezeichnung", "zweite_partei_name", "zweite_partei_vorname", "zweite_partei_geburtsdatum", "zweite_partei_telefon", "zweite_partei_mobil", "zweite_partei_email", "zweite_partei_anschrift_mehrzeilig", "mitgliedsbeitrag_jaehrlich", "mitgliedsbeitrag_anteilig", "beitragsmonate", "aufnahmegebuehr", "vereinsunterlagen_nachweis", "unterschrift_ort", "unterschrift_datum", "unterschrift_antragsteller", "unterschrift_zweite_partei", "unterschrift_zweite_partei_bezeichnung", "unterschrift_verein", "vereins_unterzeichner", "mitglied_einwilligung_info_mail", "mitglied_einwilligung_rechnung_mail", "mitglied_einwilligung_whatsapp", "mitglied_datenschutz_unterschrift", "mitglied_datenschutz_unterschrift_bezeichnung", "zweite_partei_einwilligung_info_mail", "zweite_partei_einwilligung_rechnung_mail", "zweite_partei_einwilligung_whatsapp", "zweite_partei_datenschutz_unterschrift", "zweite_partei_datenschutz_unterschrift_bezeichnung"];
const membershipApplicationRequiredFieldsV4 = ["unterschrift_antragsteller_antrag", "unterschrift_antragsteller_datenschutz", "unterschrift_zweite_partei_antrag", "unterschrift_zweite_partei_datenschutz", "unterschrift_vorstand_1", "unterschrift_vorstand_2", "vereinsunterzeichner_1", "vereinsunterzeichner_2"];
const membershipApplicationRequiredFieldsV5 = [...membershipApplicationRequiredFieldsV4, "antragsnummer"];
const membershipApplicationRequiredFieldsV6 = [...membershipApplicationRequiredFieldsV5,
  "antrag_aktiv", "antrag_passiv", "antrag_nebenmitglied", "bezugsmitglied", "bezugsparzelle",
  "mitglied_anschrift_einzeilig", "mitglied_telefon_anzeige", "vertreter_ort_datum",
];
const leaseTemplateKey = "pachtvertrag";
const leaseFieldSpecV3 = "pachtvertrag-field-spec/v3";
const leaseFieldSpecV4 = "pachtvertrag-field-spec/v4";
const leaseFieldSpecV5 = "pachtvertrag-field-spec/v5";
const leaseFieldSpecV6 = "pachtvertrag-field-spec/v6";
const leaseFieldSpecV7 = "pachtvertrag-field-spec/v7";
const leaseFieldSpecV8 = "pachtvertrag-field-spec/v8";
const leaseFieldSpecV9 = "pachtvertrag-field-spec/v9";
const leaseFieldSpecV10 = "pachtvertrag-field-spec/v10";
const leaseFieldSpecV11 = "pachtvertrag-field-spec/v11";
const leaseRendererVersion = "top-left/v1";
const leaseRequiredFields = ["paechter_name", "mitgliedsnummer", "paechter_geburtsdatum", "paechter_anschrift", "paechter_kontakt", "zweite_partei_bezeichnung", "zweite_partei_name", "zweite_partei_mitgliedsnummer", "zweite_partei_geburtsdatum", "zweite_partei_anschrift", "zweite_partei_kontakt", "parzelle_nr", "lage_anlage", "flaeche_qm", "vertragsbeginn", "uebergabe_datum", "probephase_bis", "pachtzins_jahr", "pacht_pro_qm", "faelligkeit", "altvertrag_hinweis", "vereinsunterlagen_nachweis", "weitere_vereinbarungen", "ort_datum", "paechter_druckname", "unterschrift_paechter", "unterschrift_vorstand", "unterschrift_zweite_partei", "vereins_unterzeichner"];
const leaseRequiredFieldsV4 = ["unterschrift_paechter_1", "unterschrift_paechter_2", "unterschrift_vorstand_1", "unterschrift_vorstand_2", "vereinsunterzeichner_1", "vereinsunterzeichner_2"];
const leaseRequiredFieldsV5 = ["paechter_name", "mitgliedsnummer", "zweite_partei_name", "zweite_partei_mitgliedsnummer", "unterschrift_paechter_1", "unterschrift_paechter_2", "unterschrift_vorstand_1", "unterschrift_vorstand_2", "vereinsunterzeichner_1", "vereinsunterzeichner_2"];
const leaseRequiredFieldsV6 = ["verein_name", "vereinsregister", "paechter_name", "mitgliedsnummer", "paechter_geburtsdatum", "paechter_anschrift", "zweite_partei_name", "zweite_partei_mitgliedsnummer", "zweite_partei_geburtsdatum", "zweite_partei_anschrift", "vereins_fusszeile", "unterschrift_paechter_1", "unterschrift_paechter_2", "unterschrift_vorstand_1", "unterschrift_vorstand_2", "vereinsunterzeichner_1", "vereinsunterzeichner_2"];
const leaseRequiredFieldsV7 = ["verein_name", "vereinsregister", "paechter_name", "mitgliedsnummer", "paechter_geburtsdatum", "paechter_anschrift", "zweite_partei_name", "zweite_partei_mitgliedsnummer", "zweite_partei_geburtsdatum", "zweite_partei_anschrift", "vereins_anschrift_fusszeile", "vorstand_fusszeile", "unterschrift_paechter_1", "unterschrift_paechter_2", "unterschrift_vorstand_1", "unterschrift_vorstand_2", "vereinsunterzeichner_1", "vereinsunterzeichner_2"];
const leaseRequiredFieldsV8 = ["verein_name", "vereinsregister", "paechter_name", "mitgliedsnummer", "paechter_geburtsdatum", "paechter_anschrift", "zweite_partei_name", "zweite_partei_mitgliedsnummer", "zweite_partei_geburtsdatum", "zweite_partei_anschrift", "vereinsangaben_fusszeile", "vorstand_fusszeile", "unterschrift_paechter_1", "unterschrift_paechter_2", "unterschrift_vorstand_1", "unterschrift_vorstand_2", "vereinsunterzeichner_1", "vereinsunterzeichner_2"];
const leaseRequiredFieldsV9 = [...leaseRequiredFieldsV8, "vertragsnummer"];
const leaseRequiredFieldsV10 = ["vertragsnummer","verein_name","vereinsregister","paechter_name","mitgliedsnummer","paechter_geburtsdatum","paechter_anschrift","zweite_partei_name","zweite_partei_mitgliedsnummer","zweite_partei_geburtsdatum","zweite_partei_anschrift","altvertrag_hinweis","lage_anlage","parzelle_nr","lage_beschreibung","flaeche_qm","flaechenbasis_nachweis","vertragsbeginn","uebergabe_datum","pacht_pro_qm_zahl","flaeche_qm_wiederholung","pachtzins_jahr_zahl","faelligkeit","vereinsangaben_fusszeile","vorstand_fusszeile","weitere_vereinbarungen","ort_datum","unterschrift_paechter_1","unterschrift_paechter_2","vereinsunterzeichner_1","unterschrift_vorstand_1","vereinsunterzeichner_2","unterschrift_vorstand_2","zweite_partei_rolle","zweite_partei_signatur_rolle"];
const membershipApplicationTemplate: PdfTemplateDescriptor = { templateKey: membershipApplicationTemplateKey, expectedFieldSpecVersions: [membershipApplicationFieldSpecV2, membershipApplicationFieldSpecV4, membershipApplicationFieldSpecV5, membershipApplicationFieldSpecV6], expectedRendererVersion: membershipApplicationRendererVersion, requiredFieldsByVersion: { [membershipApplicationFieldSpecV2]: membershipApplicationRequiredFieldsV2, [membershipApplicationFieldSpecV4]: membershipApplicationRequiredFieldsV4, [membershipApplicationFieldSpecV5]: membershipApplicationRequiredFieldsV5, [membershipApplicationFieldSpecV6]: membershipApplicationRequiredFieldsV6 }, displayName: "Mitgliedsantrag" };
const leaseRequiredFieldsV11 = ["vertragsnummer","verein_name","vereinsregister","paechter_name","mitgliedsnummer","paechter_geburtsdatum","paechter_anschrift","zweite_partei_name","zweite_partei_mitgliedsnummer","zweite_partei_geburtsdatum","zweite_partei_anschrift","altvertrag_hinweis","lage_anlage","parzelle_nr","lage_beschreibung","flaeche_qm","flaechenbasis_nachweis","vertragsbeginn","uebergabe_datum","pacht_pro_qm_zahl","flaeche_qm_wiederholung","pachtzins_jahr_zahl","faelligkeit","vereinsangaben_fusszeile","vorstand_fusszeile","weitere_vereinbarungen","ort_datum","unterschrift_paechter_1","unterschrift_paechter_2","vereinsunterzeichner_1","unterschrift_vorstand_1","vereinsunterzeichner_2","unterschrift_vorstand_2","zweite_partei_rolle","zweite_partei_signatur_rolle","kgo_fassung","anlage_kleingartenordnung","nachweis_kleingartenordnung","anlage_beitragsordnung","nachweis_beitragsordnung","anlage_arbeitsordnung","nachweis_arbeitsordnung"];
const leaseTemplate: PdfTemplateDescriptor = { templateKey: leaseTemplateKey, expectedFieldSpecVersions: [leaseFieldSpecV3, leaseFieldSpecV4, leaseFieldSpecV5, leaseFieldSpecV6, leaseFieldSpecV7, leaseFieldSpecV8, leaseFieldSpecV9, leaseFieldSpecV10, leaseFieldSpecV11], expectedRendererVersion: leaseRendererVersion, requiredFieldsByVersion: { [leaseFieldSpecV3]: leaseRequiredFields, [leaseFieldSpecV4]: leaseRequiredFieldsV4, [leaseFieldSpecV5]: leaseRequiredFieldsV5, [leaseFieldSpecV6]: leaseRequiredFieldsV6, [leaseFieldSpecV7]: leaseRequiredFieldsV7, [leaseFieldSpecV8]: leaseRequiredFieldsV8, [leaseFieldSpecV9]: leaseRequiredFieldsV9, [leaseFieldSpecV10]: leaseRequiredFieldsV10, [leaseFieldSpecV11]: leaseRequiredFieldsV11 }, displayName: "Pachtvertrag" };
const maintenanceRequiredFields = ["unterschrift_mitglied", "unterschrift_vorstand_1", "unterschrift_vorstand_2", "vereinsunterzeichner_1", "vereinsunterzeichner_2"];
const maintenanceTemplate: PdfTemplateDescriptor = { templateKey: "wartungsvertrag", expectedFieldSpecVersions: ["wartungsvertrag-field-spec/v1", "wartungsvertrag-field-spec/v2", "wartungsvertrag-field-spec/v3"], expectedRendererVersion: "top-left/v1", requiredFieldsByVersion: { "wartungsvertrag-field-spec/v1": maintenanceRequiredFields, "wartungsvertrag-field-spec/v2": [...maintenanceRequiredFields, "vertragsnummer"], "wartungsvertrag-field-spec/v3": ["vertragsnummer","mitglied_name","mitgliedsnummer","parzelle_nummer","wartungsvertrag_titel","wartungsvertrag_bereich","saisonjahr","wartungsvertrag_beschreibung","arbeitsstundenwirkung","wartungsvertrag_bemerkung","ort_datum","unterschrift_mitglied","vereinsunterzeichner_1","unterschrift_vorstand_1","vereinsunterzeichner_2","unterschrift_vorstand_2"] }, displayName: "Wartungsvertrag" };
const maintenanceExtensionRequiredFields = ["saisonjahr", "mitglied_name", "mitgliedsnummer", "parzelle_nummer", "wartungsvertrag_titel", "wartungsvertrag_beschreibung", "arbeitsstundenwirkung", "wartungsvertrag_bemerkung", "verlaengerungsentscheidung_datum", "verlaengerungsmitteilung_erstellt_am"];
const maintenanceExtensionTemplate: PdfTemplateDescriptor = { templateKey: "wartungsvertrag-verlaengerung", expectedFieldSpecVersions: ["wartungsvertrag-verlaengerung-field-spec/v1", "wartungsvertrag-verlaengerung-field-spec/v2", "wartungsvertrag-verlaengerung-field-spec/v3"], expectedRendererVersion: "top-left/v1", requiredFieldsByVersion: { "wartungsvertrag-verlaengerung-field-spec/v1": maintenanceExtensionRequiredFields, "wartungsvertrag-verlaengerung-field-spec/v2": [...maintenanceExtensionRequiredFields, "vertragsnummer"], "wartungsvertrag-verlaengerung-field-spec/v3": ["vertragsnummer","mitglied_name","mitgliedsnummer","parzelle_nummer","wartungsvertrag_titel","saisonjahr","wartungsvertrag_beschreibung","arbeitsstundenwirkung","wartungsvertrag_bemerkung","verlaengerungsentscheidung_datum","verlaengerungsmitteilung_erstellt_am"] }, displayName: "Wartungsvertragsverlängerung" };
const admissionConfirmationTemplate: PdfTemplateDescriptor = { templateKey: "aufnahmebestaetigung", expectedFieldSpecVersions: ["aufnahmebestaetigung-field-spec/v1"], expectedRendererVersion: "top-left/v1", requiredFieldsByVersion: { "aufnahmebestaetigung-field-spec/v1": ["absender_name", "absender_anschrift", "empfaenger_block", "datum", "betreff", "antragsnummer", "mitgliedsnummer", "mitglied_vorname", "mitglied_name", "mitglied_seit", "anrede", "brieftext", "abschluss", "fusszeile_verein", "fusszeile_bank", "fusszeile_vorstand"] }, displayName: "Aufnahmebestätigung" };

function formatDate(value?: string | null) { if (!value) return ""; const date = new Date(`${value.slice(0, 10)}T12:00:00Z`); return Number.isNaN(date.valueOf()) ? "" : new Intl.DateTimeFormat("de-DE", { timeZone: "UTC" }).format(date); }
function money(value: number) { return new Intl.NumberFormat("de-DE", { style: "currency", currency: "EUR" }).format(value); }
function safe(value: unknown) { return typeof value === "string" ? value.trim() : ""; }
function registerNumber(value: unknown) {
  const text = safe(value);
  const match = text.match(/\bVR\s*\d+\b/i);
  return match ? match[0].replace(/\s+/, " ").toUpperCase() : text;
}
function membershipNumber(person: Record<string, unknown> | null | undefined, required: boolean, role: string) {
  if (!person) return "";
  const value = Number(person.mitgliedsnummer);
  if (!Number.isSafeInteger(value) || value <= 0) {
    if (required) throw new Error(`Für ${role} fehlt eine gültige Mitgliedsnummer.`);
    return "";
  }
  return String(value);
}
function formatLetterheadName(value: string) {
  const words = safe(value).split(/\s+/).filter(Boolean);
  return words.length > 1 ? `${words[0]}\n${words.slice(1).join(" ")}` : safe(value);
}
async function loadImpressumBoardFooter(auth: Awaited<ReturnType<typeof authenticate>>) {
  const { data: slots, error: slotError } = await auth.admin.from("impressum_funktion_slot").select("funktion,sort_order,mitglied_id").not("mitglied_id", "is", null).order("sort_order", { ascending: true });
  if (slotError) throw new Error(`Vorstandsangaben für die Fußzeile konnten nicht geladen werden: ${slotError.message}`);
  const memberIds = [...new Set((slots ?? []).map((slot) => Number(slot.mitglied_id)).filter((id) => Number.isSafeInteger(id) && id > 0))];
  if (!memberIds.length) return "";
  const { data: members, error: memberError } = await auth.admin.from("mitglied").select("id,vorname,name").in("id", memberIds);
  if (memberError) throw new Error(`Vorstandsmitglieder für die Fußzeile konnten nicht geladen werden: ${memberError.message}`);
  const names = new Map((members ?? []).map((member) => [Number(member.id), [safe(member.vorname), safe(member.name)].filter(Boolean).join(" ")]));
  return (slots ?? []).map((slot) => {
    const name = names.get(Number(slot.mitglied_id));
    return name ? `${safe(slot.funktion)}: ${name}` : "";
  }).filter(Boolean).join("\n");
}
function snapshotFromConfiguration(configuration: Record<string, unknown> | null): ClubConfigurationSnapshot {
  if (!configuration) throw new Error("Aktive Vereinskonfiguration fehlt für die Dokumenterzeugung.");
  const snapshot = { vereinName: safe(configuration.vereinsname) || safe(configuration.kurzname), kurzname: safe(configuration.kurzname), registerangabe: safe(configuration.registerangabe), strasse: safe(configuration.strasse), plz: safe(configuration.plz), ort: safe(configuration.ort), standardEmail: safe(configuration.standard_email), standardTelefon: safe(configuration.standard_telefon), website: safe(configuration.website), kontoinhaber: safe(configuration.kontoinhaber), bankname: safe(configuration.bankname), iban: safe(configuration.iban), bic: safe(configuration.bic), verwendungszweckMitgliedsantrag: safe(configuration.verwendungszweck_mitgliedsantrag), verwendungszweckPachtvertrag: safe(configuration.verwendungszweck_pachtvertrag), dokumentOrt: safe(configuration.dokument_ort), standardHinweistext: safe(configuration.standard_hinweistext), datenschutzText: safe(configuration.datenschutz_text), datenschutzVersion: safe(configuration.datenschutz_version), datenschutzStand: safe(configuration.datenschutz_stand) };
  const missing = ["vereinName", "registerangabe", "strasse", "plz", "ort", "standardEmail", "kontoinhaber", "bankname", "iban", "bic", "dokumentOrt"].find((key) => !snapshot[key as keyof ClubConfigurationSnapshot]);
  if (missing) throw new Error(`Aktive Vereinskonfiguration ist unvollständig (${missing}).`);
  return snapshot;
}
function visibleContractFileName(type: ContractType, member: Record<string, unknown>, startDate: string, status: "signiert" | "unsigniert", fachnummer: number | null) {
  const labels: Record<ContractType, string> = { mitgliedsantrag: "Mitgliedsantrag", mitgliedsvertrag: "Mitgliedsvertrag", pachtvertrag: "Pachtvertrag", wartungsvertrag: "Wartungsvertrag", wartungsvertrag_verlaengerung: "Wartungsvertragsverlaengerung", parzellenprotokoll: "Parzellenprotokoll", aufnahmebestaetigung: "Aufnahmebestaetigung" };
  const numberPrefix = type === "mitgliedsantrag" || type === "aufnahmebestaetigung" ? "Antrag" : type === "pachtvertrag" ? "Pachtvertrag" : type === "wartungsvertrag" || type === "wartungsvertrag_verlaengerung" ? "Wartungsvertrag" : "";
  const membershipNo = Number(member.mitgliedsnummer);
  const identifier = Number.isSafeInteger(fachnummer) && fachnummer! > 0 && numberPrefix ? `${numberPrefix}-${fachnummer}` : Number.isSafeInteger(membershipNo) && membershipNo > 0 ? `Mgl-${membershipNo}` : "";
  const date = /^\d{4}-\d{2}-\d{2}$/.test(startDate) ? startDate : "ohne-Datum";
  return [labels[type], identifier, date, status].filter(Boolean).join("_") + ".pdf";
}
async function loadExistingFachnummer(auth: Awaited<ReturnType<typeof authenticate>>, kommunikationsvorgangId: number, type: ContractType) {
  const expected = type === "mitgliedsantrag" ? { art: "mitgliedsantrag", min: 10000, max: 19999 } : type === "pachtvertrag" ? { art: "pachtvertrag", min: 20000, max: 29999 } : type === "wartungsvertrag" || type === "wartungsvertrag_verlaengerung" ? { art: "wartungsvertrag", min: 90000, max: 99999 } : null;
  if (!expected || !Number.isSafeInteger(kommunikationsvorgangId) || kommunikationsvorgangId <= 0) return null;
  const { data, error } = await auth.admin.from("fachnummer_reservierung").select("nummer,art,quelle_id").eq("quelle_art", "kommunikationsvorgang").eq("quelle_id", kommunikationsvorgangId).eq("art", expected.art).maybeSingle();
  if (error) throw new Error(`Fachnummer konnte nicht geladen werden: ${error.message}`);
  const number = Number(data?.nummer);
  return data?.art === expected.art && Number(data?.quelle_id) === kommunikationsvorgangId && Number.isSafeInteger(number) && number >= expected.min && number <= expected.max ? number : null;
}
async function loadMaintenanceContractNumber(auth: Awaited<ReturnType<typeof authenticate>>, wartungsvertragId: number) {
  if (!Number.isSafeInteger(wartungsvertragId) || wartungsvertragId <= 0) return null;
  const { data, error } = await auth.admin.from("v_wartungsvertrag_fachnummer").select("vertragsnummer").eq("wartungsvertrag_id", wartungsvertragId).maybeSingle();
  if (error) throw new Error(`Wartungsvertragsnummer konnte nicht geladen werden: ${error.message}`);
  const number = Number(data?.vertragsnummer);
  return Number.isSafeInteger(number) && number >= 90000 && number <= 99999 ? number : null;
}
function fromDataUrl(value?: string) { if (!value?.startsWith("data:image/png;base64,")) return null; return Uint8Array.from(atob(value.split(",", 2)[1]), (char) => char.charCodeAt(0)); }
function imageFromDataUrl(value?: string) { const match = value?.match(/^data:image\/(png|jpe?g);base64,(.+)$/i); if (!match) return null; return { kind: match[1].toLowerCase() === "png" ? "png" : "jpg", bytes: Uint8Array.from(atob(match[2]), (char) => char.charCodeAt(0)) }; }
function isMinorAt(member: Record<string, unknown>, date: string) { const birth = safe(member.geburtsdatum); if (!birth) return false; const [by, bm, bd] = birth.slice(0, 10).split("-").map(Number); const [year, month, day] = date.split("-").map(Number); let age = year - by; if (month < bm || (month === bm && day < bd)) age--; return age < 18; }
function documentStatus(document: { titel?: string | null; dateiname?: string | null }, type: "mitgliedsantrag" | "pachtvertrag") { const fileName = safe(document.dateiname).split(/[\\/]/).pop() ?? ""; const title = safe(document.titel); const current = new RegExp(`^.+-\\d+-\\d{4}-\\d{2}-\\d{2}-${type}-(signiert|unsigniert)\\.pdf$`, "i").exec(fileName); const legacy = new RegExp(`^${type}-\\((signiert|unsigniert)\\)_\\d{4}-\\d{2}-\\d{2}_\\d{2}-\\d{2}-\\d{2}\\.pdf$`, "i").exec(fileName); const definedTitle = new RegExp(`^${type}(?:\\s*·\\s*Vertrags-Nr\\.\\s*\\d+)?\\s*\\((signiert|unsigniert)\\)$`, "i").exec(title); return (current ?? legacy ?? definedTitle)?.[1].toLocaleLowerCase("de") ?? null; }
async function signExisting(auth: Awaited<ReturnType<typeof authenticate>>, body: RequestBody) { const id=Number(body.source_document_id); const signature=fromDataUrl(body.signature_member); if(!Number.isSafeInteger(id)||id<=0) throw new Error("Quelldokument fehlt."); if(!signature) throw new Error("Eine gültige Signatur ist erforderlich."); const sourceResponse=await fetch(`${Deno.env.get("SUPABASE_URL")}/functions/v1/kgv-upload-document`,{method:"POST",headers:{Authorization:auth.authorization,apikey:Deno.env.get("SUPABASE_ANON_KEY")??"","Content-Type":"application/json"},body:JSON.stringify({action:"download",document_id:id})}); if(!sourceResponse.ok) throw new Error("Quelldokument konnte nicht sicher geladen werden."); const {data:source,error}=await auth.admin.from("dokument").select("mitglied_id,parzelle_id,titel,dateiname,archiviert_at").eq("id",id).is("archiviert_at",null).maybeSingle(); if(error||!source) throw new Error("Dieses Dokument ist für den aktuellen Benutzer nicht freigegeben."); if(documentStatus(source,"pachtvertrag")!=="unsigniert") throw new Error("Als Quelle muss eine vorhandene unsignierte Pachtvertragsfassung ausgewählt werden."); const owner=source.parzelle_id?{kind:"parzelle" as const,id:source.parzelle_id}:source.mitglied_id?{kind:"mitglied" as const,id:source.mitglied_id}:null; if(!owner) throw new Error("Der Dokument-Owner ist ungültig."); const pdf=await PDFDocument.load(await sourceResponse.arrayBuffer()); const page=pdf.addPage([595.28,841.89]); const font=await pdf.embedFont(StandardFonts.Helvetica); page.drawText("Digitale Signatur",{x:48,y:790,size:20,font}); page.drawText("Dokument: Pachtvertrag",{x:48,y:755,size:11,font}); page.drawText("Status: Signiert",{x:48,y:735,size:11,font}); page.drawText(`Quelle: ${safe(source.dateiname)||safe(source.titel)}`,{x:48,y:715,size:10,font}); page.drawText(`Signiert am: ${formatDate(new Date().toISOString())}`,{x:48,y:695,size:10,font}); const image=await pdf.embedPng(signature); const scale=Math.min(300/image.width,120/image.height); page.drawImage(image,{x:48,y:520,width:image.width*scale,height:image.height*scale}); const documentId=await uploadContractDocument(auth,await pdf.save(),owner,"Pachtvertrag (signiert)","Pachtvertrag-signiert.pdf"); return json(200,{success:true,document_id:documentId,message:"Digital signierte Vertragsfassung gespeichert. Die unsignierte Fassung bleibt erhalten."}); }
function isLocalIsoDate(value: unknown) { if (typeof value !== "string") return false; const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value); if (!match) return false; const year = Number(match[1]); const month = Number(match[2]); const day = Number(match[3]); if (month < 1 || month > 12 || day < 1) return false; const date = new Date(year, month - 1, day); return date.getFullYear() === year && date.getMonth() === month - 1 && date.getDate() === day; }
type LegalRepresentativeRelation = { id: number; vertreter_mitglied_id: number; gueltig_ab: string; gueltig_bis: string | null };
function resolveActiveLegalRepresentativeRelation(relations: LegalRepresentativeRelation[], startDate: string) { return relations.filter((relation) => relation.gueltig_ab <= startDate && (!relation.gueltig_bis || relation.gueltig_bis >= startDate)).sort((left, right) => Number(right.gueltig_bis === null) - Number(left.gueltig_bis === null) || right.gueltig_ab.localeCompare(left.gueltig_ab) || right.id - left.id)[0] ?? null; }
function validateRepresentative(representative: LegalRepresentativeRequest | undefined) { if (!representative) throw new Error("Für Minderjährige ist ein gesetzlicher Vertreter erforderlich."); if (representative.mode === "existing") { if (!Number.isSafeInteger(representative.member_id) || representative.member_id! <= 0) throw new Error("Bitte ein vorhandenes Mitglied als gesetzlichen Vertreter auswählen."); return; } if (!safe(representative.vorname) || !safe(representative.nachname)) throw new Error("Bitte Vorname und Nachname des gesetzlichen Vertreters eingeben."); if (representative.adresse_abweichend && (!safe(representative.adresse) || !safe(representative.plz) || !safe(representative.ort))) throw new Error("Bitte die abweichende Anschrift des gesetzlichen Vertreters vollständig eingeben."); }
async function resolveRepresentative(auth: Awaited<ReturnType<typeof authenticate>>, member: Record<string, unknown>, startDate: string, representative: LegalRepresentativeRequest) { if (representative.mode === "existing") { const { data } = await auth.admin.from("mitglied").select("*").eq("id", representative.member_id!).single(); if (!data || data.id === member.id) throw new Error("Gesetzlicher Vertreter konnte nicht geladen werden."); return data; } const parentId = Number(member.hauptmitglied_id) || Number(member.id); const record = { hauptmitglied_id: parentId, vorname: safe(representative.vorname), name: safe(representative.nachname), adresse: representative.adresse_abweichend ? safe(representative.adresse) : safe(member.adresse), plz: representative.adresse_abweichend ? safe(representative.plz) : safe(member.plz), ort: representative.adresse_abweichend ? safe(representative.ort) : safe(member.ort), mitglied_seit: startDate, whatsapp_einwilligung: false, aktiv: true, mitglied_ende: null }; const { data, error } = await auth.admin.from("mitglied").insert(record).select("*").single(); if (error || !data) throw new Error("Gesetzlicher Vertreter konnte nicht als Nebenmitglied angelegt werden."); return data; }
async function saveRepresentativeRelation(auth: Awaited<ReturnType<typeof authenticate>>, memberId: number, representativeId: number, startDate: string) { const { data: relations, error } = await auth.admin.from("mitglied_gesetzlicher_vertreter").select("id,vertreter_mitglied_id,gueltig_ab,gueltig_bis").eq("minderjaehriges_mitglied_id", memberId); if (error) throw error; const current = resolveActiveLegalRepresentativeRelation((relations ?? []) as LegalRepresentativeRelation[], startDate); if (current?.vertreter_mitglied_id === representativeId) { const { error: updateError } = await auth.admin.from("mitglied_gesetzlicher_vertreter").update({ gueltig_ab: startDate, bemerkung: "Automatisch aus Mitgliedsantrag übernommen.", updated_at: new Date().toISOString() }).eq("id", current.id); if (updateError) throw updateError; return; } if (current) { const end = current.gueltig_ab < startDate ? new Date(`${startDate}T12:00:00Z`) : new Date(`${current.gueltig_ab}T12:00:00Z`); if (current.gueltig_ab < startDate) end.setUTCDate(end.getUTCDate() - 1); const { error: endError } = await auth.admin.from("mitglied_gesetzlicher_vertreter").update({ gueltig_bis: end.toISOString().slice(0, 10), updated_at: new Date().toISOString() }).eq("id", current.id); if (endError) throw endError; } const now = new Date().toISOString(); const { error: insertError } = await auth.admin.from("mitglied_gesetzlicher_vertreter").insert({ minderjaehriges_mitglied_id: memberId, vertreter_mitglied_id: representativeId, gueltig_ab: startDate, gueltig_bis: null, bemerkung: "Automatisch aus Mitgliedsantrag übernommen.", created_at: now, updated_at: now }); if (insertError) throw insertError; }

async function authenticate(req: Request) {
  const url = Deno.env.get("SUPABASE_URL") ?? ""; const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const admin = createClient(url, serviceKey, { auth: { persistSession: false } });
  const jwt = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const { data: authData, error } = await admin.auth.getUser(jwt);
  if (error || !authData.user) throw new Error("AUTH:Anmeldung ist abgelaufen.");
  const { data: appUser } = await admin.from("app_user").select("role").eq("user_id", authData.user.id).maybeSingle();
  const role = safe(appUser?.role).toLowerCase();
  return { admin, userId: authData.user.id, role, authorization: req.headers.get("Authorization") ?? "" };
}

async function requireFachrecht(auth: Awaited<ReturnType<typeof authenticate>>, fachrecht: string): Promise<void> {
  const url = Deno.env.get("SUPABASE_URL") ?? "";
  const anon = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
  if (!url || !anon || !auth.authorization.startsWith("Bearer ")) throw new Error("AUTH:Benutzerauthentifizierung fehlt.");
  const caller = createClient(url, anon, {
    global: { headers: { Authorization: auth.authorization } },
    auth: { persistSession: false, autoRefreshToken: false }
  });
  const { data: permitted, error } = await caller.rpc("ap02_has_effective_right", { p_fachrecht: fachrecht });
  if (error || permitted !== true) throw new Error("AUTH:Benanntes Fachrecht fehlt.");
}

async function sha256(bytes: Uint8Array) { const digest = await crypto.subtle.digest("SHA-256", bytes); return Array.from(new Uint8Array(digest), (value) => value.toString(16).padStart(2, "0")).join(""); }
async function loadPublishedPdfTemplate(auth: Awaited<ReturnType<typeof authenticate>>, descriptor: PdfTemplateDescriptor, version: string | null = null) {
  return loadSharedPublishedPdfTemplate(createSupabaseTemplateStore(auth.admin), descriptor, version);
}

async function leaseFrozenEvidence(auth: Awaited<ReturnType<typeof authenticate>>, id: number, memberId: number, parcelId: number, revision: number | null, required: boolean) {
  if (!Number.isSafeInteger(id) || id <= 0) {
    if (required) throw new Error("Der Pachtvertrags-Unterlagennachweis benötigt einen gespeicherten Vorgang.");
    return buildLeaseEvidenceFields(null);
  }
  const { data: process, error } = await auth.admin.from("kommunikationsvorgang")
    .select("id,vorgangstyp,dokumenttyp,mitglied_id,parzelle_id,revision,signatur_revision,status,zugewiesen_an,entwurf_daten")
    .eq("id", id).maybeSingle();
  if (error || !process || process.vorgangstyp !== "vertrag_signatur" || process.dokumenttyp !== "pachtvertrag"
    || Number(process.mitglied_id) !== memberId || Number(process.parzelle_id) !== parcelId || process.zugewiesen_an !== auth.userId)
    throw new Error("AUTH:Kein Zugriff auf den Pachtvertrags-Unterlagennachweis.");
  if (required && (process.status !== "zur_signatur" || Number(process.revision) !== revision || Number(process.signatur_revision) !== revision))
    throw new Error("Der Unterlagennachweis gehört nicht zur eingefrorenen Signaturrevision.");
  if (!required && !["vorbereitet", "zur_signatur"].includes(process.status))
    throw new Error("Der Pachtvertrag befindet sich nicht im Vorschauzustand.");
  const draft = process.entwurf_daten as Record<string, unknown> | null;
  return buildLeaseEvidenceFields(draft?.vereinsunterlagen_nachweis, { required });
}

const membershipV4SignatureFields: Record<string, string> = {
  "member.application": "unterschrift_antragsteller_antrag",
  "member.privacy": "unterschrift_antragsteller_datenschutz",
  "gesetzliche_vertretung.antrag": "unterschrift_zweite_partei_antrag",
  "gesetzliche_vertretung.datenschutz": "unterschrift_zweite_partei_datenschutz",
  "nebenmitglied.antrag": "unterschrift_zweite_partei_antrag",
  "nebenmitglied.datenschutz": "unterschrift_zweite_partei_datenschutz",
  vorstand_1: "unterschrift_vorstand_1",
  vorstand_2: "unterschrift_vorstand_2",
};
const membershipV4RequiredKeys = ["member.application", "member.privacy", "vorstand_1", "vorstand_2"];
const representativeKeys = ["gesetzliche_vertretung.antrag", "gesetzliche_vertretung.datenschutz"];
const secondaryKeys = ["nebenmitglied.antrag", "nebenmitglied.datenschutz"];
const maintenanceSignatureFields: Record<string, string> = { mitglied: "unterschrift_mitglied", vorstand_1: "unterschrift_vorstand_1", vorstand_2: "unterschrift_vorstand_2" };

function snapshotBoardSigner(position: PreparedSignaturePosition) {
  const name = safe(position.unterzeichner_name_snapshot); const functionName = safe(position.vereinsfunktion_bezeichnung_snapshot);
  if (!name || !functionName) throw new Error("Der gespeicherte Vorstandssnapshot ist unvollständig.");
  const represented = safe(position.vertretene_funktion_bezeichnung_snapshot);
  return [name, functionName, position.vertretung_id !== null && represented ? `in Vertretung für ${represented}` : ""].filter(Boolean).join("\n");
}

async function loadPersistentMaintenanceSignatures(auth: Awaited<ReturnType<typeof authenticate>>, kommunikationsvorgangId: number) {
  const { data: vorgang, error: vorgangError } = await auth.admin.from("kommunikationsvorgang").select("id,vorgangstyp,dokumenttyp,status,mitglied_id,wartungsvertrag_zuordnung_id,wartungsvertrag_id,entwurf_daten,signatur_revision").eq("id", kommunikationsvorgangId).maybeSingle();
  if (vorgangError || !vorgang || vorgang.vorgangstyp !== "vertrag_signatur" || vorgang.dokumenttyp !== "wartungsvertrag" || !Number.isSafeInteger(vorgang.signatur_revision) || !Number.isSafeInteger(vorgang.wartungsvertrag_id) || !["zur_signatur", "letzte_pruefung", "erledigt"].includes(vorgang.status)) throw new Error("Der Wartungsvertrags-Signaturvorgang ist ungültig.");
  const revision = Number(vorgang.signatur_revision);
  const { data: complete, error: completeError } = await auth.admin.rpc("prepared_contract_signaturen_vollstaendig", { p_kommunikationsvorgang_id: kommunikationsvorgangId, p_signatur_revision: revision });
  if (completeError || complete !== true) throw new Error("Alle drei persistenten Wartungsvertragsunterschriften müssen vorliegen.");
  const draft = vorgang.entwurf_daten as Record<string, unknown>;
  if (Number(draft.wartungsvertrag_id) !== Number(vorgang.wartungsvertrag_id) || Number(draft.memberId) !== Number(vorgang.mitglied_id)) throw new Error("Der Wartungsvertragssnapshot passt nicht zum Signaturvorgang.");
  let assignmentId: number | null = null;
  if (Number.isSafeInteger(vorgang.wartungsvertrag_zuordnung_id)) {
    const { data: assignment, error: assignmentError } = await auth.admin.from("wartungsvertrag_zuordnungen").select("id,wartungsvertrag_id,vertragspartei_mitglied_id").eq("id", vorgang.wartungsvertrag_zuordnung_id).maybeSingle();
    if (assignmentError || !assignment || Number(assignment.wartungsvertrag_id) !== Number(vorgang.wartungsvertrag_id) || Number(assignment.vertragspartei_mitglied_id) !== Number(vorgang.mitglied_id)) throw new Error("Die Wartungsvertragszuordnung passt nicht zur Vertragspartei.");
    assignmentId = Number(assignment.id);
  } else {
    const { data: change, error: changeError } = await auth.admin.from("wartungsvertrag_grundlegende_aenderung").select("wartungsvertrag_id,vorgaenger_zuordnung_id").eq("kommunikationsvorgang_id", kommunikationsvorgangId).maybeSingle();
    if (changeError || !change || Number(change.wartungsvertrag_id) !== Number(vorgang.wartungsvertrag_id)) throw new Error("Die ausdrückliche grundlegende Änderung fehlt.");
    const { data: predecessor, error: predecessorError } = await auth.admin.from("wartungsvertrag_zuordnungen").select("vertragspartei_mitglied_id").eq("id", change.vorgaenger_zuordnung_id).maybeSingle();
    if (predecessorError || !predecessor || Number(predecessor.vertragspartei_mitglied_id) !== Number(vorgang.mitglied_id)) throw new Error("Die Ausgangszuordnung passt nicht zur Vertragspartei.");
  }
  const { data: rows, error: rowsError } = await auth.admin.from("prepared_contract_signatur").select("signatur_schluessel,status,mitglied_id,storage_bucket,storage_path,signatur_sha256,unterzeichner_name_snapshot,vereinsfunktion_bezeichnung_snapshot,vertretung_id,vertretene_funktion_bezeichnung_snapshot").eq("kommunikationsvorgang_id", kommunikationsvorgangId).eq("signatur_revision", revision).eq("status", "unterschrieben");
  if (rowsError) throw rowsError;
  const positions = new Map((rows ?? []).map((row) => [row.signatur_schluessel, row as PreparedSignaturePosition & { mitglied_id: number | null }]));
  if (["mitglied", "vorstand_1", "vorstand_2"].some((key) => !positions.has(key)) || Number(positions.get("mitglied")!.mitglied_id) !== Number(vorgang.mitglied_id)) throw new Error("Die persistenten Wartungsvertragssignaturen sind unvollständig oder falsch zugeordnet.");
  const signatures: Record<string, string> = {};
  for (const [key, field] of Object.entries(maintenanceSignatureFields)) { const p = positions.get(key)!; if (!p.storage_bucket || !p.storage_path || !p.signatur_sha256) throw new Error("Signatur-Storage-Metadaten fehlen."); const { data, error } = await auth.admin.storage.from(p.storage_bucket).download(p.storage_path); if (error || !data) throw new Error("Signaturdatei konnte nicht aus privatem Storage geladen werden."); const bytes = new Uint8Array(await data.arrayBuffer()); if (!bytes.length || await sha256(bytes) !== p.signatur_sha256) throw new Error("Signaturdatei ist beschädigt oder ihr Hash stimmt nicht."); signatures[field] = pngDataUrl(bytes); }
  return { vorgang, revision, assignmentId, wartungsvertragId: Number(vorgang.wartungsvertrag_id), draft, signatures, board1Snapshot: snapshotBoardSigner(positions.get("vorstand_1")!), board2Snapshot: snapshotBoardSigner(positions.get("vorstand_2")!) };
}

async function loadMaintenanceDraft(auth: Awaited<ReturnType<typeof authenticate>>, kommunikationsvorgangId: number) {
  const { data: vorgang, error } = await auth.admin.from("kommunikationsvorgang").select("id,vorgangstyp,dokumenttyp,status,mitglied_id,wartungsvertrag_id,wartungsvertrag_zuordnung_id,entwurf_daten").eq("id", kommunikationsvorgangId).maybeSingle();
  if (error || !vorgang || vorgang.vorgangstyp !== "vertrag_signatur" || vorgang.dokumenttyp !== "wartungsvertrag" || !["vorbereitet", "zur_signatur", "letzte_pruefung"].includes(vorgang.status) || !Number.isSafeInteger(vorgang.wartungsvertrag_id)) throw new Error("Der Wartungsvertragsentwurf ist nicht verfügbar.");
  const draft = vorgang.entwurf_daten as Record<string, unknown>;
  if (Number(draft.wartungsvertrag_id) !== Number(vorgang.wartungsvertrag_id) || Number(draft.memberId) !== Number(vorgang.mitglied_id)) throw new Error("Der Wartungsvertragssnapshot ist unvollständig.");
  return { vorgang, draft, wartungsvertragId: Number(vorgang.wartungsvertrag_id) };
}

function pngDataUrl(bytes: Uint8Array) {
  let binary = "";
  for (let offset = 0; offset < bytes.length; offset += 0x8000) binary += String.fromCharCode(...bytes.subarray(offset, offset + 0x8000));
  return `data:image/png;base64,${btoa(binary)}`;
}

async function loadPersistentMembershipSignatures(auth: Awaited<ReturnType<typeof authenticate>>, kommunikationsvorgangId: number, memberId: number) {
  const { data: vorgang, error: vorgangError } = await auth.admin.from("kommunikationsvorgang").select("id,vorgangstyp,dokumenttyp,mitglied_id,revision,signatur_revision,final_dokument_id").eq("id", kommunikationsvorgangId).maybeSingle();
  if (vorgangError || !vorgang || vorgang.vorgangstyp !== "vertrag_signatur" || vorgang.dokumenttyp !== "mitgliedsantrag" || Number(vorgang.mitglied_id) !== memberId || !Number.isSafeInteger(vorgang.signatur_revision)) throw new Error("Der Mitgliedsantrags-Signaturvorgang ist ungültig oder gehört nicht zum Mitglied.");
  const revision = Number(vorgang.signatur_revision);
  const { data: complete, error: completeError } = await auth.admin.rpc("prepared_contract_signaturen_vollstaendig", { p_kommunikationsvorgang_id: kommunikationsvorgangId, p_signatur_revision: revision });
  if (completeError) throw new Error(`Vollständigkeit der persistenten Signaturen konnte nicht geprüft werden: ${completeError.message}`);
  if (complete !== true) throw new Error("Alle Pflichtsignaturen des Mitgliedsantrags müssen vor der Finalisierung vorliegen.");
  const { data, error } = await auth.admin.from("prepared_contract_signatur").select("signatur_schluessel,status,storage_bucket,storage_path,signatur_sha256,unterzeichner_name_snapshot,vereinsfunktion_bezeichnung_snapshot,vertretung_id,vertretene_funktion_bezeichnung_snapshot").eq("kommunikationsvorgang_id", kommunikationsvorgangId).eq("signatur_revision", revision).eq("status", "unterschrieben");
  if (error) throw new Error(`Persistente Signaturen konnten nicht geladen werden: ${error.message}`);
  const positions = new Map((data ?? []).map((item) => [item.signatur_schluessel, item as PreparedSignaturePosition]));
  if (membershipV4RequiredKeys.some((key) => !positions.has(key))) throw new Error("Für die Mitgliedsantrags-Finalisierung fehlen erforderliche persistente Signaturen.");
  const hasRepresentative = representativeKeys.some((key) => positions.has(key)); const hasSecondary = secondaryKeys.some((key) => positions.has(key));
  if (hasRepresentative && hasSecondary) throw new Error("Gesetzliche Vertretung und Nebenmitglied dürfen nicht gleichzeitig unterschrieben sein.");
  if (hasRepresentative && representativeKeys.some((key) => !positions.has(key))) throw new Error("Die Signaturen der gesetzlichen Vertretung sind unvollständig.");
  if (hasSecondary && secondaryKeys.some((key) => !positions.has(key))) throw new Error("Die Signaturen des Nebenmitglieds sind unvollständig.");
  const signatures: Record<string, string> = {};
  for (const [key, field] of Object.entries(membershipV4SignatureFields)) {
    const position = positions.get(key); if (!position) continue;
    if (safe(position.storage_bucket) !== "prepared-contract-signatures" || !safe(position.storage_path) || !/^[0-9a-f]{64}$/i.test(safe(position.signatur_sha256))) throw new Error(`Persistente Signatur '${key}' enthält keine gültige Storage-Referenz.`);
    const { data: object, error: storageError } = await auth.admin.storage.from(position.storage_bucket!).download(position.storage_path!);
    if (storageError || !object) throw new Error(`Signaturdatei '${key}' konnte nicht aus dem privaten Storage gelesen werden.`);
    const bytes = new Uint8Array(await object.arrayBuffer());
    if (await sha256(bytes) !== safe(position.signatur_sha256).toLowerCase()) throw new Error(`Integritätsfehler: Die Signaturdatei '${key}' stimmt nicht mit ihrem SHA-256-Hash überein.`);
    signatures[field] = pngDataUrl(bytes);
  }
  const secondPersonKey = hasRepresentative ? representativeKeys[0] : hasSecondary ? secondaryKeys[0] : null;
  return { kommunikationsvorgangId, revision, signatures, board1Snapshot: snapshotBoardSigner(positions.get("vorstand_1")!), board2Snapshot: snapshotBoardSigner(positions.get("vorstand_2")!), secondPersonSnapshot: secondPersonKey ? safe(positions.get(secondPersonKey)?.unterzeichner_name_snapshot) : "", hasRepresentative, hasSecondary };
}

async function loadPersistentLeaseV4Signatures(auth: Awaited<ReturnType<typeof authenticate>>, kommunikationsvorgangId: number, memberId: number, parcelId: number) {
  return loadSharedPersistentLeaseV4Signatures(createSupabaseLeaseSignatureStore(auth.admin), kommunikationsvorgangId, memberId, parcelId);
}

async function drawPdfTemplate(templateBytes: Uint8Array, specs: Array<{ page: number; type: string; name: string; font_size?: number; rect: { x: number; y: number; w: number; h: number } }>, values: Record<string, string>, signatures: Record<string, string | undefined>, secondPrivatePartyRole: "none" | "secondary" | "representative" = "representative") {
  return drawSharedPdfTemplate({ PDFDocument, PDFName, StandardFonts, rgb }, templateBytes, specs, values, signatures, secondPrivatePartyRole);
}

async function appendLeaseSignaturePage(pdfBytes: Uint8Array, member: Record<string, unknown>, signatures: Record<string, string | undefined>, secondPartyLabel?: string) {
  const pdf = await PDFDocument.load(pdfBytes); const page = pdf.addPage([595.28, 841.89]); const font = await pdf.embedFont(StandardFonts.Helvetica); const bold = await pdf.embedFont(StandardFonts.HelveticaBold);
  page.drawText("Digitale Signatur", { x: 42, y: 800, size: 18, font: bold });
  page.drawText("Diese Seite ergänzt die bestehende unsignierte Dokumentfassung.", { x: 42, y: 770, size: 11, font });
  page.drawText(`Mitglied: ${[safe(member.vorname), safe(member.name)].filter(Boolean).join(" ") || "Nicht angegeben"}`, { x: 42, y: 746, size: 10.5, font });
  page.drawText(`Signiert am: ${formatDate(new Date().toISOString())}`, { x: 42, y: 728, size: 10.5, font });
  const signers = [["Unterschrift Pächter/in", signatures.member], ...(secondPartyLabel ? [[secondPartyLabel, signatures.secondary]] : []), ["Unterschrift Vorstand / Verpächter", signatures.board]] as Array<[string, string | undefined]>;
  let y = 690; const height = signers.length > 2 ? 155 : 215;
  for (const [label, signature] of signers) { page.drawRectangle({ x: 42, y: y - height, width: 511, height, borderWidth: .8, borderColor: rgb(.82, .84, .88) }); page.drawText(label, { x: 54, y: y - 22, size: 10, font: bold }); const png = fromDataUrl(signature); if (png) { const image = await pdf.embedPng(png); const maxW = 487, maxH = height - 46, scale = Math.min(maxW / image.width, maxH / image.height); page.drawImage(image, { x: 54 + (maxW - image.width * scale) / 2, y: y - height + 12 + (maxH - image.height * scale) / 2, width: image.width * scale, height: image.height * scale }); } y -= height + 18; }
  return await pdf.save();
}

async function buildSimpleContract(member: Record<string, unknown>, startDate: string, signatures: Record<string, string | undefined>) {
  const pdf = await PDFDocument.create(); const page = pdf.addPage([595.28, 841.89]); const font = await pdf.embedFont(StandardFonts.Helvetica); const bold = await pdf.embedFont(StandardFonts.HelveticaBold);
  page.drawText("Mitgliedsvertrag", { x: 55, y: 780, size: 20, font: bold });
  const memberNumber = Number(member.mitgliedsnummer);
  const memberNumberDisplay = Number.isSafeInteger(memberNumber) && memberNumber > 0 ? String(memberNumber) : "nicht verfügbar";
  const lines = [`Mitgliedsnummer: ${memberNumberDisplay}`, `Name: ${safe(member.vorname)} ${safe(member.name)}`, `Geburtsdatum: ${formatDate(member.geburtsdatum as string) || "-"}`, `Anschrift: ${safe(member.adresse)}, ${safe(member.plz)} ${safe(member.ort)}`, `E-Mail: ${safe(member.email) || "-"}`, `Telefon: ${safe(member.telefon) || safe(member.handy) || "-"}`, `Vertrags-/Eintrittsdatum: ${formatDate(startDate)}`];
  lines.forEach((line, index) => page.drawText(line, { x: 55, y: 730 - index * 28, size: 11, font }));
  page.drawText("Der Vertrag dokumentiert die aktuell im Vereinssystem hinterlegten Stammdaten.", { x: 55, y: 500, size: 10, font });
  const placeSignature = async (data: string | undefined, x: number, label: string) => { page.drawText(label, { x, y: 155, size: 9, font }); const png = fromDataUrl(data); if (png) { const image = await pdf.embedPng(png); const scale = Math.min(190 / image.width, 65 / image.height); page.drawImage(image, { x, y: 175, width: image.width * scale, height: image.height * scale }); } page.drawLine({ start: { x, y: 170 }, end: { x: x + 190, y: 170 }, thickness: 0.6 }); };
  await placeSignature(signatures.member, 55, "Unterschrift Mitglied"); await placeSignature(signatures.board, 330, "Unterschrift Verein");
  return await pdf.save();
}

async function buildParcelProtocol(member: Record<string, unknown>, parcel: Record<string, unknown>, board1: Record<string, unknown>, board2: Record<string, unknown>, body: RequestBody, signatures: Record<string, string | undefined>, memberNumber: string) {
  const pdf = await PDFDocument.create(); const font = await pdf.embedFont(StandardFonts.Helvetica); const bold = await pdf.embedFont(StandardFonts.HelveticaBold);
  const typeTitle = body.protocol_type === "rueckgabe" ? "Rückgabeprotokoll" : body.protocol_type === "begehung" ? "Begehungsprotokoll" : "Übernahmeprotokoll";
  let page = pdf.addPage([595.28, 841.89]); let y = 785;
  const line = (label: string, value: unknown) => { page.drawText(`${label}:`, { x: 48, y, size: 9, font: bold }); page.drawText(safe(value) || "-", { x: 165, y, size: 9, font, maxWidth: 380 }); y -= 20; };
  const paragraph = (title: string, value: unknown) => { const text = safe(value) || "-"; page.drawText(title, { x: 48, y, size: 10, font: bold }); y -= 16; const words = text.split(/\s+/); let current = ""; const lines: string[] = []; for (const word of words) { const candidate = current ? `${current} ${word}` : word; if (font.widthOfTextAtSize(candidate, 9) > 495) { if (current) lines.push(current); current = word; } else current = candidate; } if (current) lines.push(current); for (const textLine of lines) { if (y < 70) { page = pdf.addPage([595.28, 841.89]); y = 785; } page.drawText(textLine, { x: 48, y, size: 9, font }); y -= 13; } y -= 10; };
  page.drawText(typeTitle, { x: 48, y, size: 20, font: bold }); y -= 40;
  line("Protokolldatum", formatDate(body.start_date)); line("Mitglied", `${safe(member.vorname)} ${safe(member.name)}`); line("Mgl.-Nr.", memberNumber); line("Parzelle", `${safe(parcel.garten_nr)} - ${safe(parcel.Anlage)}`); line("Vorstand 1", `${safe(board1.vorname)} ${safe(board1.name)}`); line("Vorstand 2", `${safe(board2.vorname)} ${safe(board2.name)}`); if (body.companion_name) line("Begleitperson", body.companion_name);
  y -= 8; paragraph("Anlass", body.protocol_reason); paragraph("Zustand / Feststellungen", body.protocol_condition); paragraph("Vereinbarungen / Fristen", body.protocol_agreement);
  const placeSignature = async (data: string | undefined, label: string) => { if (y < 160) { page = pdf.addPage([595.28, 841.89]); y = 785; } page.drawText(label, { x: 48, y, size: 9, font: bold }); const png = fromDataUrl(data); if (png) { const image = await pdf.embedPng(png); const scale = Math.min(220 / image.width, 60 / image.height); page.drawImage(image, { x: 48, y: y - 70, width: image.width * scale, height: image.height * scale }); } page.drawLine({ start: { x: 48, y: y - 75 }, end: { x: 268, y: y - 75 }, thickness: 0.6 }); y -= 105; };
  await placeSignature(signatures.member, "Unterschrift Pächter/in"); if (signatures.secondary) await placeSignature(signatures.secondary, "Unterschrift Begleitperson"); await placeSignature(signatures.board, "Unterschrift Vorstand 1"); await placeSignature(signatures.board2, "Unterschrift Vorstand 2");
  for (const [index, source] of (body.photos ?? []).slice(0, 10).entries()) { const imageData = imageFromDataUrl(source); if (!imageData) continue; const photoPage = pdf.addPage([595.28, 841.89]); photoPage.drawText(`Fotoanlage ${index + 1}`, { x: 48, y: 795, size: 14, font: bold }); const image = imageData.kind === "png" ? await pdf.embedPng(imageData.bytes) : await pdf.embedJpg(imageData.bytes); const scale = Math.min(499 / image.width, 700 / image.height); photoPage.drawImage(image, { x: (595.28 - image.width * scale) / 2, y: 60 + (700 - image.height * scale) / 2, width: image.width * scale, height: image.height * scale }); }
  return await pdf.save();
}

async function uploadContractDocument(auth: Awaited<ReturnType<typeof authenticate>>, pdf: Uint8Array, owner: { kind: "mitglied" | "parzelle"; id: number }, title: string, fileName: string, provenance?: { sourceKommunikationsvorgangId: number; sourceRevision: number; sourceWartungsvertragZuordnungId?: number }) {
  const form = new FormData(); form.set("file", new File([pdf], fileName, { type: "application/pdf" })); form.set("owner_kind", owner.kind); form.set("owner_id", String(owner.id)); form.set("titel", title);
  if (provenance) {
    form.set("source_kommunikationsvorgang_id", String(provenance.sourceKommunikationsvorgangId));
    form.set("source_revision", String(provenance.sourceRevision));
    if (provenance.sourceWartungsvertragZuordnungId) form.set("source_wartungsvertrag_zuordnung_id", String(provenance.sourceWartungsvertragZuordnungId));
  }
  const uploadResponse = await fetch(`${Deno.env.get("SUPABASE_URL")}/functions/v1/kgv-upload-document`, { method: "POST", headers: { Authorization: auth.authorization, apikey: Deno.env.get("SUPABASE_ANON_KEY") ?? "" }, body: form });
  const upload = await uploadResponse.json();
  if (!uploadResponse.ok || !Number.isSafeInteger(upload.document_id)) {
    if (provenance) {
      const { data: existing } = await auth.admin.from("dokument").select("id").eq("source_kommunikationsvorgang_id", provenance.sourceKommunikationsvorgangId).eq("source_revision", provenance.sourceRevision).is("archiviert_at", null).maybeSingle();
      if (existing) return existing.id;
    }
    throw new Error(upload.message ?? "Dokument-Upload fehlgeschlagen.");
  }
  return upload.document_id as number;
}

Deno.serve(async (req) => {
  const requestId = createRequestId();
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return errorResponse(405, "BAD_REQUEST", "Methode nicht erlaubt.", requestId);
  try {
    const auth = await authenticate(req); const body = await req.json() as RequestBody; if(body.action === "sign-existing") { await requireFachrecht(auth, "vertrag.vorbereiten"); return await signExisting(auth,body); } const type = body.type; let memberId = Number(body.member_id); const action = body.action ?? "preview";
    const sourceKommunikationsvorgangId = Number(body.kommunikationsvorgang_id ?? body.source_kommunikationsvorgang_id); let sourceRevision = Number(body.source_revision);
    if (!type) return errorResponse(400, "BAD_REQUEST", "Dokumenttyp ist erforderlich.", requestId);
    if (type === "parzellenprotokoll" && action !== "finalize") return errorResponse(400, "BAD_REQUEST", "Parzellenprotokolle können nur als signierte Finaldokumente erzeugt werden.", requestId);
    if (type === "wartungsvertrag_verlaengerung") { await requireFachrecht(auth, "mitgliedschaft.verwalten"); const { data: allowed, error: allowedError } = await auth.admin.rpc("ist_wartungsvertrag_entscheidung_berechtigt", { p_auth_user_id: auth.userId }); if (allowedError || allowed !== true) throw new Error("AUTH:Keine fachliche Berechtigung zur Wartungsvertragsentscheidung."); }
    else await requireFachrecht(auth, type === "pachtvertrag" ? "pachtvertrag.verwalten"
      : type === "parzellenprotokoll" ? "begehung.verwalten"
      : type === "aufnahmebestaetigung" ? "mitgliedschaft.entscheiden"
      : type === "wartungsvertrag" ? "mitgliedschaft.verwalten" : "vertrag.vorbereiten");
    if (action === "finalize" && type === "mitgliedsantrag" && (!Number.isSafeInteger(sourceKommunikationsvorgangId) || sourceKommunikationsvorgangId <= 0)) return errorResponse(400, "BAD_REQUEST", "Kommunikationsvorgang ist für die Finalisierung erforderlich.", requestId);
    if (type === "wartungsvertrag" && action !== "finalize" && action !== "preview") return errorResponse(400, "BAD_REQUEST", "Wartungsverträge werden ausschließlich aus dem persistenten Signaturvorgang erzeugt.", requestId);
    if (type === "aufnahmebestaetigung" && action !== "finalize") return errorResponse(400, "BAD_REQUEST", "Aufnahmebestätigungen werden ausschließlich final nach der positiven Aufnahmeentscheidung erzeugt.", requestId);
    if (type === "wartungsvertrag_verlaengerung" && action !== "finalize") return errorResponse(400, "BAD_REQUEST", "Verlängerungsmitteilungen werden ausschließlich final und ohne Signaturen erzeugt.", requestId);
    if ((type === "wartungsvertrag" || type === "wartungsvertrag_verlaengerung" || type === "aufnahmebestaetigung") && (!Number.isSafeInteger(sourceKommunikationsvorgangId) || sourceKommunikationsvorgangId <= 0)) return errorResponse(400, "BAD_REQUEST", "Kommunikationsvorgang ist für die Dokumentfinalisierung erforderlich.", requestId);
    let membershipTemplateVersion: string | null = null;
    let membershipSignatureRevision: number | null = null;
    let membershipDraft: Record<string, unknown> | null = null;
    if (type === "mitgliedsantrag" && Number.isSafeInteger(sourceKommunikationsvorgangId) && sourceKommunikationsvorgangId > 0) {
      const { data: process, error } = await auth.admin.from("kommunikationsvorgang")
        .select("mitglied_id,zugewiesen_an,status,revision,signatur_revision,mitgliedsantrag_vorlage_version,final_dokument_id,entwurf_daten")
        .eq("id", sourceKommunikationsvorgangId).eq("vorgangstyp", "vertrag_signatur").eq("dokumenttyp", "mitgliedsantrag").maybeSingle();
      if (error) throw error;
      if (!process || process.zugewiesen_an !== auth.userId || !Number.isSafeInteger(process.mitglied_id)
          || (Number.isSafeInteger(memberId) && memberId > 0 && memberId !== Number(process.mitglied_id))) {
        return errorResponse(403, "FORBIDDEN", "Der Mitgliedsantrag ist diesem Benutzer oder Mitglied nicht zugewiesen.", requestId);
      }
      memberId = Number(process.mitglied_id);
      membershipTemplateVersion = process.mitgliedsantrag_vorlage_version;
      membershipSignatureRevision = process.signatur_revision;
      membershipDraft = process.entwurf_daten as Record<string, unknown> | null;
      if (membershipTemplateVersion === "v6") {
        if (!membershipDraft || Number(membershipDraft.memberId) !== memberId || !safe(membershipDraft.startDate)) {
          return errorResponse(409, "CONFLICT", "Der gespeicherte Mitgliedsantrag ist unvollständig.", requestId);
        }
        body.start_date = safe(membershipDraft.startDate);
        const representative = membershipDraft.representative as Record<string, unknown> | null;
        body.representative = representative ? {
          mode: representative.mode === "existing" ? "existing" : "manual",
          member_id: Number(representative.memberId), vorname: safe(representative.vorname), nachname: safe(representative.nachname),
          adresse_abweichend: representative.adresseAbweichend === true || representative.adresse_abweichend === true,
          adresse: safe(representative.adresse), plz: safe(representative.plz), ort: safe(representative.ort),
        } : undefined;
      }
      if (action === "finalize") {
        if (!Number.isSafeInteger(membershipSignatureRevision) || (body.source_revision !== undefined && sourceRevision !== membershipSignatureRevision)) {
          return errorResponse(409, "CONFLICT", "Die Signaturrevision des Mitgliedsantrags stimmt nicht überein.", requestId);
        }
        if (Number.isSafeInteger(process.final_dokument_id) && process.final_dokument_id > 0) {
          return json(200, { success: true, document_id: process.final_dokument_id, message: "Vorhandenes finales Dokument wurde wiederverwendet." });
        }
        if (process.status !== "zur_signatur") return errorResponse(409, "CONFLICT", "Der Mitgliedsantrag ist nicht zur Finalisierung bereit.", requestId);
      }
    }
    const maintenancePreview = type === "wartungsvertrag" && action === "preview" ? await loadMaintenanceDraft(auth, sourceKommunikationsvorgangId) : null;
    const maintenancePersistent = type === "wartungsvertrag" && action === "finalize" ? await loadPersistentMaintenanceSignatures(auth, sourceKommunikationsvorgangId) : null;
    if (maintenancePreview) memberId = Number(maintenancePreview.vorgang.mitglied_id);
    if (maintenancePersistent) { memberId = Number(maintenancePersistent.vorgang.mitglied_id); sourceRevision = maintenancePersistent.revision; }
    if (!Number.isSafeInteger(memberId) || memberId <= 0) return errorResponse(400, "BAD_REQUEST", "Mitglied ist erforderlich.", requestId);
    const { data: member, error: memberError } = await auth.admin.from("mitglied").select("*").eq("id", memberId).single(); if (memberError || !member) throw new Error("Mitglied wurde nicht gefunden.");
    const { data: config } = await auth.admin.from("vereinskonfiguration").select("*").eq("aktiv", true).order("updated_at", { ascending: false }).limit(1).maybeSingle(); const configurationSnapshot = type === "mitgliedsantrag" || type === "pachtvertrag" || type === "wartungsvertrag" || type === "wartungsvertrag_verlaengerung" || type === "aufnahmebestaetigung" ? snapshotFromConfiguration(config) : null;
    const startDate = body.start_date?.slice(0, 10) || (member.mitglied_seit as string | null)?.slice(0, 10) || new Date().toISOString().slice(0, 10);
    const signatures = { member: body.signature_member, secondary: body.signature_secondary, board: body.signature_board, board2: body.signature_board2 };
    if (action === "finalize" && type !== "mitgliedsantrag" && type !== "pachtvertrag" && type !== "wartungsvertrag" && type !== "wartungsvertrag_verlaengerung" && type !== "aufnahmebestaetigung" && (!signatures.member || !signatures.board)) return errorResponse(400, "BAD_REQUEST", "Unterschrift des Mitglieds und des Vereins sind erforderlich.", requestId);
    let pdf: Uint8Array; let title: string; let owner: { kind: "mitglied" | "parzelle"; id: number }; let protocolIdToComplete: number | null = null; let maintenanceAssignmentId: number | null = null; let fachnummer: number | null = null;
    if (type === "mitgliedsantrag") {
      const template = await loadPublishedPdfTemplate(auth, membershipApplicationTemplate, membershipTemplateVersion);
      const isV6 = template.fieldSpecVersion === membershipApplicationFieldSpecV6;
      const hasMainMember = member.hauptmitglied_id !== null && member.hauptmitglied_id !== undefined;
      if (!isV6 && hasMainMember) throw new Error("Für Nebenmitglieder ist ein eigener Mitgliedsantrag ab Vorlage v6 erforderlich.");
      if (isV6 && (!membershipDraft || membershipTemplateVersion !== "v6")) throw new Error("Der Mitgliedsantrag v6 benötigt einen gebundenen Vorgang.");
      if (isV6 && membershipDraft?.includeSecondaryMember === true) throw new Error("Der Mitgliedsantrag v6 ist an genau eine antragstellende Person gebunden.");
      const { data: applicationDocuments, error: applicationDocumentsError } = await auth.admin.from("dokument").select("titel,dateiname").eq("mitglied_id", memberId).is("archiviert_at", null);
      if (applicationDocumentsError) throw applicationDocumentsError;
      if (member.aufnahme_status === "aufgenommen" && (applicationDocuments ?? []).some((document) => documentStatus(document, "mitgliedsantrag") === "signiert")) throw new Error("Für dieses Mitglied liegt bereits ein signierter Mitgliedsantrag vor.");
      const fee = Number(body.member_fee ?? 0); const admission = Number(body.admission_fee ?? 0); const month = new Date(`${startDate}T12:00:00Z`).getUTCMonth() + 1; const months = Math.max(1, 13 - month);
      let representative: Record<string, unknown> | null = null;
      const minor = isMinorAt(member, startDate);
      let secondaryMember: Record<string, unknown> | null = null;
      if (!isV6 && !minor && body.include_secondary_member === true) {
        const { data, error } = await auth.admin.from("mitglied").select("*").eq("hauptmitglied_id", memberId).order("id", { ascending: true }).limit(1).maybeSingle();
        if (error || !data || Number(data.hauptmitglied_id) !== memberId) throw new Error("Das ausgewählte Nebenmitglied ist nicht mehr dem Antragsteller zugeordnet.");
        secondaryMember = data;
      }
      let applicationNumber = "";
      if ((isV6 || template.fieldSpecVersion === membershipApplicationFieldSpecV5) && membershipSignatureRevision !== null) {
        const { data: reservation, error: reservationError } = await auth.admin.from("fachnummer_reservierung").select("nummer,art,quelle_art,quelle_id").eq("quelle_art", "kommunikationsvorgang").eq("quelle_id", sourceKommunikationsvorgangId).maybeSingle();
        if (reservationError || !reservation || reservation.art !== "mitgliedsantrag" || Number(reservation.quelle_id) !== sourceKommunikationsvorgangId || !Number.isSafeInteger(Number(reservation.nummer)) || Number(reservation.nummer) < 10000 || Number(reservation.nummer) > 19999)
          throw new Error("Für den signaturbereiten Mitgliedsantrag fehlt eine gültige reservierte Antragsnummer.");
        applicationNumber = `Antrags-Nr. ${Number(reservation.nummer)}`;
        fachnummer = Number(reservation.nummer);
      }
      const requiredSignatures = [body.signature_application_member, body.signature_board, body.signature_privacy_member, ...(minor ? [body.signature_application_representative, body.signature_privacy_representative] : []), ...(secondaryMember ? [body.signature_application_secondary, body.signature_privacy_secondary] : [])];
      if (minor && template.fieldSpecVersion !== membershipApplicationFieldSpecV4) { validateRepresentative(body.representative); if (body.representative!.mode === "existing") { const { data } = await auth.admin.from("mitglied").select("*").eq("id", body.representative!.member_id!).single(); if (!data || data.id === member.id) throw new Error("Gesetzlicher Vertreter konnte nicht geladen werden."); representative = data; } else { representative = { vorname: safe(body.representative!.vorname), name: safe(body.representative!.nachname), adresse: body.representative!.adresse_abweichend ? safe(body.representative!.adresse) : safe(member.adresse), plz: body.representative!.adresse_abweichend ? safe(body.representative!.plz) : safe(member.plz), ort: body.representative!.adresse_abweichend ? safe(body.representative!.ort) : safe(member.ort) }; } }
      const secondPrivateParty = representative ?? secondaryMember;
      const values: Record<string, string> = { ausstellungsdatum: formatDate(new Date().toISOString()), dokument_ort: configurationSnapshot!.dokumentOrt, mitglied_name: safe(member.name), mitglied_vorname: safe(member.vorname), mitglied_geburtsdatum: formatDate(member.geburtsdatum), mitglied_aufnahme_ab: formatDate(startDate), mitglied_telefon: safe(member.telefon), mitglied_mobil: safe(member.handy), mitglied_email: safe(member.email), mitglied_anschrift_mehrzeilig: `${safe(member.adresse)}\n${safe(member.plz)} ${safe(member.ort)}`.trim(), zweite_partei_bezeichnung: secondPrivateParty ? (representative ? "Gesetzliche Vertretung minderjähriger Antragsteller/in" : "Nebenmitglied") : "", zweite_partei_name: safe(secondPrivateParty?.name), zweite_partei_vorname: safe(secondPrivateParty?.vorname), zweite_partei_geburtsdatum: formatDate(secondPrivateParty?.geburtsdatum), zweite_partei_telefon: safe(secondPrivateParty?.telefon), zweite_partei_mobil: safe(secondPrivateParty?.handy), zweite_partei_email: safe(secondPrivateParty?.email), zweite_partei_anschrift_mehrzeilig: secondPrivateParty ? `${safe(secondPrivateParty.adresse)}\n${safe(secondPrivateParty.plz)} ${safe(secondPrivateParty.ort)}`.trim() : "", mitgliedsbeitrag_jaehrlich: money(fee), mitgliedsbeitrag_anteilig: money(Math.round(fee * months / 12 * 100) / 100), beitragsmonate: String(months), aufnahmegebuehr: money(admission), vereinsunterlagen_nachweis: safe(body.club_documents_snapshot), unterschrift_ort: configurationSnapshot!.dokumentOrt, unterschrift_datum: formatDate(new Date().toISOString()), unterschrift_zweite_partei_bezeichnung: representative ? "Unterschrift gesetzliche Vertretung" : secondaryMember ? "Unterschrift Nebenmitglied" : "", mitglied_einwilligung_whatsapp: member.whatsapp_einwilligung ? "true" : "", mitglied_einwilligung_rechnung_mail: member.email_rechnung_einwilligung ? "true" : "", mitglied_einwilligung_info_mail: member.email_info_einwilligung ? "true" : "" };
      values.antragsnummer = applicationNumber;
      if (isV6) {
        const kind = membershipDraft?.applicationKind;
        if ((kind !== "aktiv" && kind !== "passiv" && kind !== "nebenmitglied") || ((kind === "nebenmitglied") !== hasMainMember)) {
          throw new Error("Die gespeicherte Antragsart passt nicht zur Mitgliedszuordnung.");
        }
        values.antrag_aktiv = kind === "aktiv" ? "true" : "";
        values.antrag_passiv = kind === "passiv" ? "true" : "";
        values.antrag_nebenmitglied = kind === "nebenmitglied" ? "true" : "";
        values.mitglied_anschrift_einzeilig = [safe(member.adresse), [safe(member.plz), safe(member.ort)].filter(Boolean).join(" ")].filter(Boolean).join(", ");
        values.mitglied_telefon_anzeige = safe(member.telefon) || safe(member.handy);
        values.zweite_partei_name = representative ? [safe(representative.vorname), safe(representative.name)].filter(Boolean).join(" ") : "";
        values.vertreter_ort_datum = representative ? [values.unterschrift_ort, values.unterschrift_datum].filter(Boolean).join(", ") : "";
        if (kind === "nebenmitglied") {
          const { data: mainMember, error } = await auth.admin.from("mitglied").select("vorname,name,mitgliedsnummer,hauptmitglied_id")
            .eq("id", member.hauptmitglied_id).maybeSingle();
          if (error || !mainMember || mainMember.hauptmitglied_id !== null) throw new Error("Das zugehörige Hauptmitglied fehlt.");
          const mainName = [safe(mainMember.vorname), safe(mainMember.name)].filter(Boolean).join(" ");
          values.bezugsmitglied = [mainName, mainMember.mitgliedsnummer ? `Mgl.-Nr. ${mainMember.mitgliedsnummer}` : ""].filter(Boolean).join(", ");
        }
      }
      if (usesPersistentMembershipSignatures(action, template.fieldSpecVersion)) {
        const persistent = await loadPersistentMembershipSignatures(auth, sourceKommunikationsvorgangId, memberId);
        sourceRevision = persistent.revision;
        const { data: existing, error: existingError } = await auth.admin.from("dokument").select("id").eq("source_kommunikationsvorgang_id", sourceKommunikationsvorgangId).eq("source_revision", sourceRevision).is("archiviert_at", null).maybeSingle();
        if (existingError) throw existingError;
        if (existing) return json(200, { success: true, document_id: existing.id, message: "Vorhandenes finales Dokument wurde wiederverwendet." });
        if (isV6 && (persistent.hasSecondary || persistent.hasRepresentative !== minor)) throw new Error("Die eingefrorenen Positionen passen nicht zum Mitgliedsantrag v6.");
        if (persistent.hasRepresentative) { values.zweite_partei_bezeichnung = "Gesetzliche Vertretung minderjähriger Antragsteller/in"; values.zweite_partei_name = persistent.secondPersonSnapshot; values.unterschrift_zweite_partei_bezeichnung = "Unterschrift gesetzliche Vertretung"; }
        if (persistent.hasSecondary) { values.zweite_partei_bezeichnung = "Nebenmitglied"; values.zweite_partei_name = persistent.secondPersonSnapshot; values.unterschrift_zweite_partei_bezeichnung = "Unterschrift Nebenmitglied"; }
        values.vereinsunterzeichner_1 = persistent.board1Snapshot; values.vereinsunterzeichner_2 = persistent.board2Snapshot;
        pdf = await drawPdfTemplate(template.pdfBytes, template.fields, values, persistent.signatures, persistent.hasSecondary ? "secondary" : persistent.hasRepresentative ? "representative" : "none");
      } else {
        if (action === "finalize" && requiredSignatures.some((signature) => !fromDataUrl(signature))) return json(400, { message: "Alle erforderlichen Signaturen zum Mitgliedsantrag fehlen." });
        pdf = await drawPdfTemplate(template.pdfBytes, template.fields, values, { unterschrift_antragsteller: body.signature_application_member, unterschrift_zweite_partei: representative ? body.signature_application_representative : body.signature_application_secondary, unterschrift_verein: body.signature_board, mitglied_datenschutz_unterschrift: body.signature_privacy_member, zweite_partei_datenschutz_unterschrift: representative ? body.signature_privacy_representative : body.signature_privacy_secondary }, secondaryMember ? "secondary" : representative ? "representative" : "none");
      }
      title = `Mitgliedsantrag (${action === "finalize" ? "Signiert" : "Unsigniert"})`; owner = { kind: "mitglied", id: memberId };
    } else if (type === "aufnahmebestaetigung") {
      const { data: process, error: processError } = await auth.admin.from("kommunikationsvorgang").select("id,status,vorgangstyp,dokumenttyp,mitglied_id,revision,entwurf_daten").eq("id", sourceKommunikationsvorgangId).maybeSingle();
      if (processError || !process || process.vorgangstyp !== "dokument_erzeugung" || process.dokumenttyp !== "aufnahmebestaetigung" || Number(process.mitglied_id) !== memberId) throw new Error("Die Aufnahmebestätigung ist nicht erzeugungsbereit.");
      sourceRevision = Number(process.revision);
      const { data: existing, error: existingError } = await auth.admin.from("dokument").select("id").eq("source_kommunikationsvorgang_id", sourceKommunikationsvorgangId).eq("source_revision", sourceRevision).is("archiviert_at", null).maybeSingle();
      if (existingError) throw existingError;
      if (existing) {
        const { error: completeError } = await auth.admin.rpc("complete_aufnahmebestaetigung", { p_kommunikationsvorgang_id: sourceKommunikationsvorgangId, p_dokument_id: existing.id });
        if (completeError) throw new Error(`Vorhandene Aufnahmebestätigung konnte nicht abgeschlossen werden: ${completeError.message}`);
        return json(200, { success: true, document_id: existing.id, message: "Vorhandene Aufnahmebestätigung wurde wiederverwendet." });
      }
      if (process.status !== "vorbereitet") throw new Error("Die Aufnahmebestätigung ist nicht erzeugungsbereit.");
      const draft = process.entwurf_daten as Record<string, unknown>;
      const applicationProcessId = Number(draft.mitgliedsantrag_kommunikationsvorgang_id);
      if (!Number.isSafeInteger(applicationProcessId) || applicationProcessId <= 0) throw new Error("Der ursprüngliche Mitgliedsantrag ist für die Aufnahmebestätigung nicht eindeutig hinterlegt.");
      const { data: review, error: reviewError } = await auth.admin.from("mitgliedsaufnahme_vorstandsbearbeitung")
        .select("entscheidung").eq("id", Number(draft.mitgliedsaufnahme_vorstandsbearbeitung_id))
        .eq("kommunikationsvorgang_id", applicationProcessId).maybeSingle();
      if (reviewError || !review || !["angenommen", "abgelehnt"].includes(safe(review.entscheidung))
          || (draft.entscheidung && draft.entscheidung !== review.entscheidung)) {
        throw new Error("Die persistierte Aufnahmeentscheidung gehört nicht zum Dokumentvorgang.");
      }
      const rejected = review.entscheidung === "abgelehnt";
      const admittedOn = safe(draft.aufnahme_am) || safe(member.mitglied_seit);
      if (!rejected && !admittedOn) throw new Error("Die Aufnahmebestätigung benötigt ein Aufnahmedatum.");
      const membershipNo = rejected ? null : membershipNumber(member, true, "das aufgenommene Mitglied");
      const { data: reservation, error: reservationError } = await auth.admin.from("fachnummer_reservierung").select("nummer,art,quelle_art,quelle_id").eq("quelle_art", "kommunikationsvorgang").eq("quelle_id", applicationProcessId).eq("art", "mitgliedsantrag").maybeSingle();
      if (reservationError || !reservation || Number(reservation.quelle_id) !== applicationProcessId || !Number.isSafeInteger(Number(reservation.nummer)) || Number(reservation.nummer) < 10000 || Number(reservation.nummer) > 19999) throw new Error("Für die Aufnahmebestätigung fehlt die gültige reservierte Antragsnummer des Mitgliedsantrags.");
      fachnummer = Number(reservation.nummer);
      const issuedOn = formatDate(safe(draft.entschieden_am) || new Date().toISOString());
      const boardFooter = await loadImpressumBoardFooter(auth);
      const values: Record<string, string> = {
        absender_name: formatLetterheadName(configurationSnapshot!.vereinName),
        absender_anschrift: [configurationSnapshot!.strasse, [configurationSnapshot!.plz, configurationSnapshot!.ort].filter(Boolean).join(" ")].filter(Boolean).join("\n"),
        empfaenger_block: [safe(member.vorname), safe(member.name), safe(member.adresse), [safe(member.plz), safe(member.ort)].filter(Boolean).join(" ")].filter(Boolean).join("\n"),
        datum: [configurationSnapshot!.dokumentOrt, issuedOn].filter(Boolean).join(", den "),
        betreff: rejected ? "Entscheidung zu Ihrem Mitgliedsantrag" : "Aufnahmebestätigung",
        antragsnummer: `Antrags-Nr.: ${Number(reservation.nummer)}`,
        mitgliedsnummer: rejected ? "" : `Mgl.-Nr.: ${membershipNo}`,
        mitglied_vorname: `Vorname: ${safe(member.vorname)}`,
        mitglied_name: `Name: ${safe(member.name)}`,
        mitglied_seit: rejected ? "" : `Aufgenommen am: ${formatDate(admittedOn)}`,
        anrede: `Sehr geehrte/r ${[safe(member.vorname), safe(member.name)].filter(Boolean).join(" ")},`,
        brieftext: rejected ? "der Vorstand hat Ihren Antrag auf Mitgliedschaft abgelehnt." : `wir freuen uns, Ihnen Ihre Aufnahme in den ${configurationSnapshot!.vereinName} zu bestätigen.`,
        abschluss: "Mit freundlichen Grüßen\nDer Vorstand",
        fusszeile_verein: [configurationSnapshot!.vereinName, configurationSnapshot!.strasse, [configurationSnapshot!.plz, configurationSnapshot!.ort].filter(Boolean).join(" "), configurationSnapshot!.registerangabe, configurationSnapshot!.standardEmail].filter(Boolean).join("\n"),
        fusszeile_bank: [configurationSnapshot!.kontoinhaber, configurationSnapshot!.bankname, `IBAN: ${configurationSnapshot!.iban}`, `BIC: ${configurationSnapshot!.bic}`].filter(Boolean).join("\n"),
        fusszeile_vorstand: boardFooter,
      };
      const template = await loadPublishedPdfTemplate(auth, admissionConfirmationTemplate);
      pdf = await drawPdfTemplate(template.pdfBytes, template.fields, values, {}, "none"); title = rejected ? "Ablehnungsmitteilung" : "Aufnahmebestätigung"; owner = { kind: "mitglied", id: memberId };
    } else if (type === "parzellenprotokoll") {
      const parcelId = Number(body.parcel_id); const protocolId = Number(body.protocol_id); const board2Id = Number(body.board2_id);
      if (![parcelId, protocolId, board2Id].every((value) => Number.isSafeInteger(value) && value > 0)) return json(400, { message: "Parzelle, Protokollentwurf und zweiter Vorstand sind erforderlich." });
      if (action === "finalize" && (!signatures.member || !signatures.board || !signatures.board2)) return json(400, { message: "Die erforderlichen Unterschriften fehlen." });
      const [{ data: parcel, error: parcelError }, { data: protocol, error: protocolError }, { data: board2, error: board2Error }] = await Promise.all([auth.admin.from("parzelle").select("*").eq("id", parcelId).single(), auth.admin.from("parzellen_protokoll").select("*").eq("id", protocolId).eq("mitglied_id", memberId).single(), auth.admin.from("mitglied").select("*").eq("id", board2Id).single()]);
      if (parcelError || protocolError || board2Error || !parcel || !protocol || !board2) throw new Error("Protokollkontext konnte nicht vollständig geladen werden.");
      if (Number(protocol.parzelle_id) !== parcelId || Number(protocol.vorstand2_mitglied_id) !== board2Id) throw new Error("Protokoll, Parzelle und zweiter Vorstand stimmen nicht überein.");
      if (protocol.status !== "entwurf" || protocol.dokument_id != null || protocol.abgeschlossen_am != null) throw new Error("Nur ein offener Protokollentwurf darf finalisiert werden.");
      if (safe(protocol.protokoll_datum).slice(0, 10) !== startDate || safe(protocol.protokoll_typ) !== safe(body.protocol_type)) throw new Error("Datum und Art des Protokolls stimmen nicht mit dem gespeicherten Entwurf überein.");
      if (safe(protocol.anlass).trim() !== safe(body.protocol_reason).trim()
          || safe(protocol.zustand_bemerkung).trim() !== safe(body.protocol_condition).trim()
          || safe(protocol.vereinbarung).trim() !== safe(body.protocol_agreement).trim())
        throw new Error("Die Protokollinhalte wurden seit dem Speichern verändert. Bitte den Entwurf erneut speichern.");
      if ((protocol.begleitperson_mitglied_id != null || safe(protocol.begleitperson_name).trim() !== "") && action === "finalize" && !signatures.secondary)
        throw new Error("Für die angegebene Begleitperson fehlt die Unterschrift.");
      const { data: board1 } = await auth.admin.from("mitglied").select("*").eq("id", protocol.vorstand_mitglied_id).single(); if (!board1) throw new Error("Erstes Vorstandsmitglied wurde nicht gefunden.");
      const parcelMemberNumber = membershipNumber(member, true, "Pächter/in 1");
      pdf = await buildParcelProtocol(member, parcel, board1, board2, body, signatures, parcelMemberNumber); title = `${body.protocol_type === "rueckgabe" ? "Rückgabe" : body.protocol_type === "begehung" ? "Begehung" : "Übernahme"}protokoll Garten ${safe(parcel.garten_nr)}`; owner = { kind: "mitglied", id: memberId }; protocolIdToComplete = protocolId;
    } else if (type === "pachtvertrag") {
      const parcelId = Number(body.parcel_id); if (!Number.isSafeInteger(parcelId) || parcelId <= 0) return json(400, { message: "Für den Pachtvertrag ist eine Parzelle erforderlich." });
      if (member.hauptmitglied_id !== null && member.hauptmitglied_id !== undefined) throw new Error("Pachtvertrag kann nur aus dem Hauptmitglied-Kontext erzeugt werden.");
      if (!isEligibleLeaseTenantRecord(member)) throw new Error("Pächter 1 muss ein aktives aufgenommenes Mitglied sein.");
      const [{ data: applicationDocuments }, { data: activeRelationships }, { data: parcel, error: parcelError }, { data: assignment }, { data: season }] = await Promise.all([
        auth.admin.from("dokument").select("titel,dateiname").eq("mitglied_id", memberId).is("archiviert_at", null),
        auth.admin.from("pachtverhaeltnis").select("id").eq("parzelle_id", parcelId).is("beendet_am", null).limit(2),
        auth.admin.from("parzelle").select("*").eq("id", parcelId).single(),
        auth.admin.from("parzellen_belegung").select("id").eq("mitglied_id", memberId).eq("parzelle_id", parcelId).lte("von_datum", startDate).or(`bis_datum.is.null,bis_datum.gte.${startDate}`).limit(1).maybeSingle(),
        auth.admin.from("saison").select("*").eq("jahr", new Date(`${startDate}T12:00:00Z`).getUTCFullYear()).maybeSingle(),
      ]);
      if (!(applicationDocuments ?? []).some((document) => documentStatus(document, "mitgliedsantrag") === "signiert")) return errorResponse(409, "PRECONDITION_FAILED", "Ein Pachtvertrag kann erst nach dem signierten Mitgliedsantrag erstellt werden.", requestId);
      if ((activeRelationships ?? []).length > 1) throw new Error("Für die Parzelle bestehen mehrere aktive Pachtverhältnisse.");
      if ((activeRelationships ?? []).length === 1) { const { data: versions, error } = await auth.admin.from("pachtvertragsfassung").select("id").eq("pachtverhaeltnis_id", activeRelationships![0].id).limit(1); if (error || !(versions ?? []).length) throw new Error("Das aktive Pachtverhältnis besitzt keine Vertragsfassung."); }
      if (parcelError || !parcel) throw new Error("Parzelle wurde nicht gefunden.");
      if (!assignment) throw new Error("Die Parzelle ist zum Vertragsbeginn nicht dem Mitglied zugeordnet.");
      const area = Number(parcel.flaeche_qm); if (!Number.isFinite(area) || area <= 0) throw new Error("Parzellenfläche fehlt oder ist ungültig.");
      const rate = Number(season?.pacht_pro_qm); if (!season || !Number.isFinite(rate) || rate <= 0) throw new Error("Pacht pro Quadratmeter fehlt für die Saison.");
      if (!isLocalIsoDate(season.pacht_faellig_am)) throw new Error(`Für die Saison ${startDate.slice(0, 4)} fehlt pacht_faellig_am.`);
      let representative: Record<string, unknown> | null = null;
      if (isMinorAt(member, startDate)) { const { data: relations } = await auth.admin.from("mitglied_gesetzlicher_vertreter").select("id,vertreter_mitglied_id,gueltig_ab,gueltig_bis").eq("minderjaehriges_mitglied_id", memberId); const relation = resolveActiveLegalRepresentativeRelation((relations ?? []) as LegalRepresentativeRelation[], startDate); if (!relation) throw new Error("Für dieses minderjährige Mitglied ist im signierten Mitgliedsantrag kein gesetzlicher Vertreter hinterlegt."); const { data } = await auth.admin.from("mitglied").select("*").eq("id", relation.vertreter_mitglied_id).maybeSingle(); if (!data) throw new Error("Für dieses minderjährige Mitglied ist im signierten Mitgliedsantrag kein gesetzlicher Vertreter hinterlegt."); representative = data; }
      if (typeof body.has_previous_contract !== "boolean") throw new Error("Bitte entscheiden Sie, ob ein Altvertrag vorliegt."); if (body.has_previous_contract && !isLocalIsoDate(body.previous_contract_date)) throw new Error("Bitte ein gültiges Datum des Altvertrags angeben.");
      let secondary: Record<string, unknown> | null = null; if (!representative && body.include_secondary_member === true) { const secondaryId = Number(body.secondary_member_id); if (!Number.isSafeInteger(secondaryId) || secondaryId <= 0 || secondaryId === memberId) throw new Error("Für Pächter 2 fehlt ein anderes gültiges Mitglied."); const { data, error } = await auth.admin.from("mitglied").select("*").eq("id", secondaryId).maybeSingle(); if (error || !data || !isEligibleLeaseTenantRecord(data)) throw new Error("Pächter 2 muss ein aktives aufgenommenes Mitglied sein."); secondary = data; } const party2 = representative ?? secondary; const annual = Math.round(area * rate * 100) / 100;
      const address = (person: Record<string, unknown> | null | undefined) => [safe(person?.adresse), [safe(person?.plz), safe(person?.ort)].filter(Boolean).join(" ")].filter(Boolean).join(", ");
      const contact = (person: Record<string, unknown> | null | undefined) => [safe(person?.telefon), safe(person?.handy), safe(person?.email)].filter(Boolean).join(" · ");
      const fullName = (person: Record<string, unknown> | null | undefined) => [safe(person?.vorname), safe(person?.name)].filter(Boolean).join(" ");
      const primaryMembershipNumber = membershipNumber(member, true, "Pächter/in 1");
      const secondPartyMembershipNumber = representative ? "" : membershipNumber(party2, Boolean(party2), "Pächter/in 2");
      const probephaseBis = `${String(new Date(`${startDate}T12:00:00Z`).getUTCFullYear() + 1)}-12-31`; const previousNotice = body.has_previous_contract && isLocalIsoDate(body.previous_contract_date) ? `Dieser Pachtvertrag ersetzt die bisherige Vertragsurkunde vom ${formatDate(body.previous_contract_date)}. Das bestehende Pachtverhältnis und dessen ursprünglicher Beginn bleiben hiervon unberührt.` : "";
      const clubFooter = [safe(configurationSnapshot!.vereinName), safe(configurationSnapshot!.strasse), [safe(configurationSnapshot!.plz), safe(configurationSnapshot!.ort)].filter(Boolean).join(" "), safe(configurationSnapshot!.registerangabe)].filter(Boolean).join("\n");
      fachnummer ??= await loadExistingFachnummer(auth, sourceKommunikationsvorgangId, type);
      const values: Record<string, string> = { verein_name: safe(configurationSnapshot!.vereinName), vereinsregister: registerNumber(configurationSnapshot!.registerangabe), vereinsangaben_fusszeile: clubFooter, vorstand_fusszeile: "", paechter_name: fullName(member), mitgliedsnummer: primaryMembershipNumber, paechter_geburtsdatum: formatDate(member.geburtsdatum), paechter_anschrift: address(member), paechter_kontakt: contact(member), zweite_partei_bezeichnung: party2 ? (representative ? "Gesetzliche/r Vertreter/in" : "Mitpächter/in") : "", zweite_partei_name: fullName(party2), zweite_partei_mitgliedsnummer: secondPartyMembershipNumber, zweite_partei_geburtsdatum: formatDate(party2?.geburtsdatum), zweite_partei_anschrift: address(party2), zweite_partei_kontakt: contact(party2), parzelle_nr: safe(parcel.garten_nr) || "nicht verfügbar", lage_anlage: safe(parcel.Anlage), flaeche_qm: String(area).replace(".", ","), vertragsbeginn: formatDate(startDate), uebergabe_datum: isLocalIsoDate(body.handover_date) ? formatDate(body.handover_date) : formatDate(startDate), probephase_bis: formatDate(probephaseBis), pachtzins_jahr: money(annual), pacht_pro_qm: `${new Intl.NumberFormat("de-DE", { minimumFractionDigits: 2, maximumFractionDigits: 2 }).format(rate)} €/m²`, faelligkeit: formatDate(season.pacht_faellig_am), altvertrag_hinweis: previousNotice, vereinsunterlagen_nachweis: safe(body.club_documents_snapshot), weitere_vereinbarungen: safe(body.additional_agreements), ort_datum: [configurationSnapshot!.dokumentOrt, formatDate(new Date().toISOString())].filter(Boolean).join(", "), paechter_druckname: fullName(member), vereins_unterzeichner: safe(body.club_signatory) };
      values.vertragsnummer = fachnummer ? `Vertrags-Nr. ${fachnummer}` : "";
      const template = await loadPublishedPdfTemplate(auth, leaseTemplate);
      if ([leaseFieldSpecV10, leaseFieldSpecV11].includes(template.fieldSpecVersion)) Object.assign(values, buildLeaseV10Fields({ area, rate, annual, hasSecondParty: Boolean(party2), isRepresentative: Boolean(representative), primaryAddress: address(member), secondaryAddress: address(party2) }));
      if (action === "preview" && template.fieldSpecVersion === leaseFieldSpecV11) Object.assign(values, await leaseFrozenEvidence(auth, sourceKommunikationsvorgangId, memberId, parcelId, null, false));
      if (action === "finalize" && [leaseFieldSpecV4, leaseFieldSpecV5, leaseFieldSpecV6, leaseFieldSpecV7, leaseFieldSpecV8, leaseFieldSpecV9, leaseFieldSpecV10, leaseFieldSpecV11].includes(template.fieldSpecVersion)) {
        if (!Number.isSafeInteger(sourceKommunikationsvorgangId) || sourceKommunikationsvorgangId <= 0) return errorResponse(400, "BAD_REQUEST", "Kommunikationsvorgang ist für die Pachtvertrag-Finalisierung erforderlich.", requestId);
        const persistent = await loadPersistentLeaseV4Signatures(auth, sourceKommunikationsvorgangId, memberId, parcelId); sourceRevision = persistent.revision;
        const { data: existing, error: existingError } = await auth.admin.from("dokument").select("id").eq("source_kommunikationsvorgang_id", sourceKommunikationsvorgangId).eq("source_revision", sourceRevision).is("archiviert_at", null).maybeSingle();
        if (existingError) throw existingError; if (existing) return json(200, { success: true, document_id: existing.id, message: "Vorhandenes finales Dokument wurde wiederverwendet." });
        assertLeaseSignaturePartyMatch(persistent.hasSecondParty, Boolean(party2));
        if (template.fieldSpecVersion === leaseFieldSpecV11) Object.assign(values, await leaseFrozenEvidence(auth, sourceKommunikationsvorgangId, memberId, parcelId, persistent.revision, true));
        values.vereinsunterzeichner_1 = persistent.board1Snapshot; values.vereinsunterzeichner_2 = persistent.board2Snapshot;
        values.vorstand_fusszeile = [persistent.board1Snapshot, persistent.board2Snapshot].filter(Boolean).join("\n");
        pdf = await drawPdfTemplate(template.pdfBytes, template.fields, values, persistent.signatures, party2 ? (representative ? "representative" : "secondary") : "none");
      } else {
        if (action === "finalize" && (!signatures.member || !signatures.board || (party2 && !signatures.secondary))) return json(400, { message: "Die erforderlichen Pachtvertragsunterschriften fehlen." });
        pdf = await drawPdfTemplate(template.pdfBytes, template.fields, values, { unterschrift_paechter: action === "finalize" ? signatures.member : undefined, unterschrift_zweite_partei: action === "finalize" && party2 ? signatures.secondary : undefined, unterschrift_vorstand: action === "finalize" ? signatures.board : undefined }, party2 ? (representative ? "representative" : "secondary") : "none");
      }
      title = `Pachtvertrag${fachnummer ? ` · Vertrags-Nr. ${fachnummer}` : ""} (${action === "finalize" ? "Signiert" : "Unsigniert"})`; owner = { kind: "parzelle", id: parcelId };
    } else if (type === "wartungsvertrag_verlaengerung") {
      const { data: process, error: processError } = await auth.admin.from("kommunikationsvorgang").select("id,status,vorgangstyp,dokumenttyp,mitglied_id,wartungsvertrag_id,revision,entwurf_daten,final_dokument_id").eq("id", sourceKommunikationsvorgangId).maybeSingle();
      if (processError) throw processError;
      if (!process || process.vorgangstyp !== "dokument_erzeugung" || process.dokumenttyp !== "wartungsvertrag_verlaengerung" || Number(process.mitglied_id) !== memberId) return errorResponse(403, "FORBIDDEN", "Die Verlängerungsmitteilung ist für diesen Mitgliedsbezug nicht freigegeben.", requestId);
      if (!["vorbereitet", "erledigt"].includes(process.status)) return errorResponse(409, "CONFLICT", "Die Verlängerungsmitteilung ist nicht erzeugungsbereit.", requestId);
      sourceRevision = Number(process.revision);
      const { data: existing, error: existingError } = await auth.admin.from("dokument").select("id").eq("source_kommunikationsvorgang_id", sourceKommunikationsvorgangId).eq("source_revision", sourceRevision).is("archiviert_at", null).maybeSingle();
      if (existingError) throw existingError;
      if (existing) { const { error: completeError } = await auth.admin.rpc("complete_wartungsvertrag_verlaengerungsmitteilung", { p_kommunikationsvorgang_id: sourceKommunikationsvorgangId, p_dokument_id: existing.id }); if (completeError) throw completeError; return json(200, { success: true, document_id: existing.id, message: "Vorhandene Verlängerungsmitteilung wurde wiederverwendet." }); }
      if (process.status === "erledigt") throw new Error("Der abgeschlossenen Verlängerungsmitteilung fehlt ihr Finaldokument.");
      const draft = process.entwurf_daten as Record<string, unknown>;
      if (Number(draft.mitglied_id) !== memberId || safe(draft.template_key) !== maintenanceExtensionTemplate.templateKey || !["v1", "v3"].includes(safe(draft.template_version))) throw new Error("Der unveränderliche Verlängerungssnapshot ist unvollständig.");
      const membershipNumber = Number(member.mitgliedsnummer);
      if (!Number.isSafeInteger(membershipNumber) || membershipNumber <= 0) throw new Error("Für die Wartungsvertragsverlängerung fehlt eine gültige Mitgliedsnummer.");
      fachnummer = await loadMaintenanceContractNumber(auth, Number(process.wartungsvertrag_id));
      if (!Number.isSafeInteger(fachnummer) || fachnummer! < 90000 || fachnummer! > 99999) throw new Error("Für die Wartungsverlängerung fehlt die reservierte Wartungsvertragsnummer.");
      const { data: occupation } = await auth.admin.from("parzellen_belegung").select("parzelle_id").eq("mitglied_id", memberId).lte("von_datum", safe(draft.gueltig_ab)).or(`bis_datum.is.null,bis_datum.gte.${safe(draft.gueltig_ab)}`).order("von_datum", { ascending: false }).limit(1).maybeSingle();
      const { data: parcel } = occupation?.parzelle_id ? await auth.admin.from("parzelle").select("garten_nr").eq("id", occupation.parzelle_id).maybeSingle() : { data: null };
      const values: Record<string, string> = { vertragsnummer: `Wartungsvertrag Nr. ${fachnummer}`, saisonjahr: safe(draft.gueltig_ab).slice(0, 4), mitglied_name: safe(draft.mitglied_name), mitgliedsnummer: String(membershipNumber), parzelle_nummer: safe(parcel?.garten_nr) || "-", wartungsvertrag_titel: safe(draft.wartungsvertrag_titel), wartungsvertrag_beschreibung: safe(draft.wartungsvertrag_beschreibung), arbeitsstundenwirkung: safe(draft.arbeitsstundenwirkung), wartungsvertrag_bemerkung: safe(draft.bemerkung), verlaengerungsentscheidung_datum: formatDate(safe(draft.vorstandsbeschlussdatum)), verlaengerungsmitteilung_erstellt_am: formatDate(new Date().toISOString()) };
      const template = await loadPublishedPdfTemplate(auth, maintenanceExtensionTemplate, safe(draft.template_version));
      pdf = await drawPdfTemplate(template.pdfBytes, template.fields, values, {}, "none"); title = `Wartungsvertragsverlängerung · Wartungsvertrag Nr. ${fachnummer}`; owner = { kind: "mitglied", id: memberId };
    } else if (type === "wartungsvertrag") {
      const draft = maintenancePersistent?.draft ?? maintenancePreview?.draft;
      const wartungsvertragId = maintenancePersistent?.wartungsvertragId ?? maintenancePreview?.wartungsvertragId;
      if (!draft || !wartungsvertragId) throw new Error("Der Wartungsvertragssnapshot konnte nicht geladen werden.");
      fachnummer = await loadMaintenanceContractNumber(auth, wartungsvertragId);
      if (action === "finalize" && (!Number.isSafeInteger(fachnummer) || fachnummer! < 90000 || fachnummer! > 99999)) throw new Error("Für den signierten Wartungsvertrag fehlt die reservierte Vertragsnummer.");
      const gueltigAb = safe(draft.gueltig_ab);
      const { data: occupation } = await auth.admin.from("parzellen_belegung").select("parzelle_id").eq("mitglied_id", memberId).lte("von_datum", gueltigAb).or(`bis_datum.is.null,bis_datum.gte.${gueltigAb}`).order("von_datum", { ascending: false }).limit(1).maybeSingle();
      const { data: parcel } = occupation?.parzelle_id ? await auth.admin.from("parzelle").select("id,garten_nr").eq("id", occupation.parzelle_id).maybeSingle() : { data: null };
      if (action === "finalize") {
        const existingQuery = auth.admin.from("dokument").select("id").eq("source_kommunikationsvorgang_id", sourceKommunikationsvorgangId).eq("source_revision", sourceRevision).is("archiviert_at", null);
        const { data: existing, error: existingError } = maintenancePersistent!.assignmentId === null
          ? await existingQuery.maybeSingle()
          : await existingQuery.eq("source_wartungsvertrag_zuordnung_id", maintenancePersistent!.assignmentId).maybeSingle();
        if (existingError) throw existingError;
        if (existing) {
          const { error: completeError } = await auth.admin.rpc("complete_prepared_wartungsvertrag", { p_kommunikationsvorgang_id: sourceKommunikationsvorgangId, p_dokument_id: existing.id });
          if (completeError) throw new Error(`Vorhandenes Wartungsvertragsdokument konnte nicht abgeschlossen werden: ${completeError.message}`);
          return json(200, { success: true, document_id: existing.id, message: "Vorhandenes finales Wartungsvertragsdokument wurde wiederverwendet." });
        }
      }
      const membershipNumber = Number(member.mitgliedsnummer);
      if (!Number.isSafeInteger(membershipNumber) || membershipNumber <= 0) throw new Error("Für den Wartungsvertrag fehlt eine gültige Mitgliedsnummer.");
      const values: Record<string, string> = {
        vertragsnummer: fachnummer ? `Vertrags-Nr. ${fachnummer}` : "",
        mitglied_name: [safe(member.vorname), safe(member.name)].filter(Boolean).join(" "),
        mitgliedsnummer: String(membershipNumber),
        parzelle_nummer: safe(parcel?.garten_nr) || "-",
        wartungsvertrag_titel: safe(draft.wartungsvertrag_titel),
        wartungsvertrag_bereich: safe(draft.wartungsvertrag_bereich),
        saisonjahr: gueltigAb.slice(0, 4),
        wartungsvertrag_beschreibung: safe(draft.wartungsvertrag_beschreibung),
        arbeitsstundenwirkung: Boolean(draft.befreit_von_pflichtstunden) ? "Befreiung von Pflichtstunden" : Number(draft.arbeitsstunden_gutschrift) > 0 ? `${Number(draft.arbeitsstunden_gutschrift)} Stunden Gutschrift pro Saison` : "Keine Befreiung von Pflichtstunden",
        wartungsvertrag_bemerkung: safe(draft.bemerkung),
        ort_datum: [configurationSnapshot!.dokumentOrt, formatDate(new Date().toISOString())].filter(Boolean).join(", "),
        vereinsunterzeichner_1: maintenancePersistent?.board1Snapshot ?? "",
        vereinsunterzeichner_2: maintenancePersistent?.board2Snapshot ?? "",
      };
      const template = await loadPublishedPdfTemplate(auth, maintenanceTemplate);
      if (action === "preview") {
        pdf = await drawPdfTemplate(template.pdfBytes, template.fields, values, {}, "none");
      } else {
        if (!maintenancePersistent) throw new Error("Die persistenten Wartungsvertragssignaturen konnten nicht geladen werden.");
        pdf = await drawPdfTemplate(template.pdfBytes, template.fields, values, maintenancePersistent.signatures, "none");
      }
      title = `Wartungsvertrag${fachnummer ? ` · Vertrags-Nr. ${fachnummer}` : ""} (${action === "finalize" ? "Signiert" : "Vorschau"})`; owner = { kind: "mitglied", id: memberId }; maintenanceAssignmentId = maintenancePersistent?.assignmentId ?? null;
    } else { pdf = await buildSimpleContract(member, startDate, signatures); title = `Mitgliedsvertrag (${action === "finalize" ? "Signiert" : "Unsigniert"})`; owner = { kind: "mitglied", id: memberId }; }
    fachnummer ??= await loadExistingFachnummer(auth, sourceKommunikationsvorgangId, type);
    const fileName = visibleContractFileName(type, member, startDate, action === "finalize" ? "signiert" : "unsigniert", fachnummer);
    if (action === "preview") return new Response(pdf, { headers: { ...cors, "Content-Type": "application/pdf", "Content-Disposition": `inline; filename="${fileName}"`, "Cache-Control": "private, no-store" } });
    const documentId = await uploadContractDocument(auth, pdf, owner, title, fileName, action === "finalize" && (type === "mitgliedsantrag" || type === "pachtvertrag" || type === "wartungsvertrag" || type === "wartungsvertrag_verlaengerung" || type === "aufnahmebestaetigung") && Number.isSafeInteger(sourceKommunikationsvorgangId) && sourceKommunikationsvorgangId > 0 ? { sourceKommunikationsvorgangId, sourceRevision, ...(maintenanceAssignmentId ? { sourceWartungsvertragZuordnungId: maintenanceAssignmentId } : {}) } : undefined);
    if (type === "aufnahmebestaetigung") {
      const { error } = await auth.admin.rpc("complete_aufnahmebestaetigung", { p_kommunikationsvorgang_id: sourceKommunikationsvorgangId, p_dokument_id: documentId });
      if (error) throw new Error(`Aufnahmebestätigung konnte nicht abgeschlossen werden: ${error.message}`);
    }
    if (type === "wartungsvertrag_verlaengerung") { const { error } = await auth.admin.rpc("complete_wartungsvertrag_verlaengerungsmitteilung", { p_kommunikationsvorgang_id: sourceKommunikationsvorgangId, p_dokument_id: documentId }); if (error) throw new Error(`Verlängerungsmitteilung konnte nicht abgeschlossen werden: ${error.message}`); }
    if (maintenanceAssignmentId) {
      const { error } = await auth.admin.rpc("complete_prepared_wartungsvertrag", { p_kommunikationsvorgang_id: sourceKommunikationsvorgangId, p_dokument_id: documentId });
      if (error) throw new Error(`Wartungsvertrags-Finaldokument konnte nicht abgeschlossen werden: ${error.message}`);
    } else if (type === "wartungsvertrag" && action === "finalize") {
      const { error } = await auth.admin.rpc("complete_prepared_wartungsvertrag", { p_kommunikationsvorgang_id: sourceKommunikationsvorgangId, p_dokument_id: documentId });
      if (error) throw new Error(`Wartungsvertrags-Finaldokument konnte nicht abgeschlossen werden: ${error.message}`);
    }
    if (protocolIdToComplete) {
      const { data: completed, error } = await auth.admin.from("parzellen_protokoll")
        .update({ status: "abgeschlossen", dokument_id: documentId, abgeschlossen_am: new Date().toISOString(), abgeschlossen_von: auth.userId, updated_at: new Date().toISOString() })
        .eq("id", protocolIdToComplete).eq("mitglied_id", memberId).eq("status", "entwurf").is("dokument_id", null)
        .select("id").maybeSingle();
      if (error || !completed) throw new Error("Protokoll konnte nicht einmalig abgeschlossen werden.");
    }
    return json(200, { success: true, document_id: documentId, message: protocolIdToComplete ? "Das signierte Protokoll wurde als Mitgliedsdokument abgelegt." : "Signiertes Vertragsdokument wurde sicher abgelegt." });
  } catch (error) { const rawMessage = error instanceof Error ? error.message : "Vertragsdokument konnte nicht erzeugt werden."; const forbidden = rawMessage.startsWith("AUTH:"); const message = rawMessage.replace(/^AUTH:/, ""); const status = forbidden || message.startsWith("Anmeldung") || message.startsWith("Nur Admin") ? 403 : 500; return errorResponse(status, status === 403 ? "FORBIDDEN" : "INTERNAL_ERROR", message, requestId); }
});
