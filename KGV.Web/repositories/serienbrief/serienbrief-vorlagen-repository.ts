import { readSupabaseRest, writeSupabaseRest } from "../../lib/supabase/rest-client";
import { callSupabaseRpc } from "../../lib/supabase/rpc-client";
import type { ClubContext } from "../../models/auth/club";
import type { BrowserSession } from "../../lib/supabase-auth";
import type { SerienbriefEditorState } from "../../features/serienbrief/SerienbriefEditor";
import type { SerienbriefFreifeld } from "../../features/serienbrief/serienbrief-freifeld";
import { validateVorlage, kompatibilitaet } from "../../services/serienbrief/serienbrief-vorlage-service";
import { sanitizeAnnouncementHtml } from "../../features/announcements/announcement-html";

type VorlageRow = { id: number; name: string; betreff_vorlage: string; html_inhalt: string; aktiv: boolean; geaendert_am: string; grundlayout_template_key: string; grundlayout_version: string };
export type GespeicherteVorlage = VorlageRow & { serienbrief_vorlage_exportfeld: { feldschluessel: string }[]; serienbrief_vorlage_freifeld: SerienbriefFreifeld[] };
export function listSerienbriefVorlagen(club: ClubContext, session: BrowserSession) {
  return readSupabaseRest<GespeicherteVorlage>({ club, session }, "serienbrief_vorlage", {
    select: "id,name,betreff_vorlage,html_inhalt,aktiv,geaendert_am,grundlayout_template_key,grundlayout_version,serienbrief_vorlage_exportfeld(feldschluessel),serienbrief_vorlage_freifeld(schluessel,anzeigename,typ,pflicht,sortierung)",
    order: "name.asc,id.asc", limit: "500",
  });
}
export function editorStateFromVorlage(row: GespeicherteVorlage): SerienbriefEditorState {
  return { vorlagenName: row.name, betreff: row.betreff_vorlage, anredeModus: "briefanrede", htmlInhalt: sanitizeAnnouncementHtml(row.html_inhalt), freieFelder: [...row.serienbrief_vorlage_freifeld].sort((a,b) => a.sortierung-b.sortierung) };
}
export function fehlendeVorlagenfelder(row: GespeicherteVorlage, keys: string[]) {
  const state = editorStateFromVorlage(row);
  return [...new Set([...kompatibilitaet(row.serienbrief_vorlage_exportfeld.map(f=>f.feldschluessel),keys), ...validateVorlage(state,keys).unknown])];
}
export async function saveSerienbriefVorlage(club: ClubContext, session: BrowserSession, state: SerienbriefEditorState, keys: string[], id: number | null) {
  const html = sanitizeAnnouncementHtml(state.htmlInhalt);
  const safeState = { ...state, htmlInhalt: html };
  const validation = validateVorlage(safeState, keys);
  if (!state.vorlagenName.trim() || !state.betreff.trim() || !html.replace(/<[^>]*>/g, "").replace(/&nbsp;/g, " ").trim()) throw new Error("Name, Betreff und Brieftext sind erforderlich.");
  if (validation.unknown.length) throw new Error(`Unbekannte Platzhalter: ${validation.unknown.join(", ")}`);
  const result = await callSupabaseRpc<VorlageRow>({ club, session }, "speichere_serienbrief_vorlage", {
    p_id: id, p_name: state.vorlagenName.trim(), p_betreff_vorlage: state.betreff,
    p_html_inhalt: html, p_aktiv: true, p_exportfelder: validation.exportfelder, p_freifelder: state.freieFelder,
  });
  if (!result || !Number.isSafeInteger(result.id) || (id !== null && result.id !== id)) throw new Error("Speicherung konnte nicht bestätigt werden. Bitte Vorlagen neu laden.");
  return result;
}
export async function setSerienbriefVorlageAktiv(club: ClubContext, session: BrowserSession, row: GespeicherteVorlage, aktiv: boolean) {
  const result = await writeSupabaseRest<VorlageRow>({ club, session }, "serienbrief_vorlage", "PATCH", { aktiv }, { id: `eq.${row.id}`, geaendert_am: `eq.${row.geaendert_am}` });
  if (result.length !== 1 || result[0].aktiv !== aktiv) throw new Error("Vorlage wurde zwischenzeitlich geändert oder der Zugriff fehlt. Bitte neu laden.");
}
