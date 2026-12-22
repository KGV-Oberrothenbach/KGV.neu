import { resolveSupabaseConfig } from "../../lib/supabase/client-context";
import { readSupabaseRest } from "../../lib/supabase/rest-client";
import type { ClubContext } from "../../models/auth/club";
import type { BrowserSession } from "../../lib/supabase-auth";
import type { ClubDocumentType, ClubDocumentVersion } from "../../models/club-documents/club-document";

import { clubDocumentSha256, ensureImmutableClubPdf } from "../../services/club-documents/club-document-version-service";

const authHeaders = (club: ClubContext, session: BrowserSession) => ({ apikey: resolveSupabaseConfig(club).publishableKey, Authorization: `Bearer ${session.accessToken}` });
export const getDocumentTypes = (club: ClubContext, session: BrowserSession) => readSupabaseRest<ClubDocumentType>({ club, session }, "vereinsdokument_typ", { select: "code,bezeichnung,pflicht", order: "code" });
export const getVersions = (club: ClubContext, session: BrowserSession, type: string) => readSupabaseRest<ClubDocumentVersion>({ club, session }, "vereinsdokument_fassung", { select: "*", dokumenttyp_code: `eq.${type}`, order: "gueltig_ab.desc" });

export async function uploadAndCreateVersion(club: ClubContext, session: BrowserSession, file: File, values: Pick<ClubDocumentVersion, "dokumenttyp_code" | "fassung" | "gueltig_ab" | "storage_path" | "dateiname">): Promise<ClubDocumentVersion> {
  if (file.type !== "application/pdf" && !/\.pdf$/i.test(file.name)) throw new Error("Es sind ausschließlich PDF-Dateien zulässig.");
  const config = resolveSupabaseConfig(club);
  const content = await file.arrayBuffer();
  const header = new Uint8Array(content, 0, Math.min(5, content.byteLength));
  if (new TextDecoder().decode(header) !== "%PDF-") throw new Error("Es sind ausschließlich PDF-Dateien zulässig.");
  const sha256 = await clubDocumentSha256(content);
  const path = values.storage_path!;
  const encoded = path.split("/").map(encodeURIComponent).join("/");
  await ensureImmutableClubPdf(
    () => fetch(`${config.url}/storage/v1/object/vereinsregelwerke/${encoded}`, { method: "POST", headers: { ...authHeaders(club, session), "Content-Type": "application/pdf", "x-upsert": "false" }, body: content }),
    () => fetch(`${config.url}/storage/v1/object/authenticated/vereinsregelwerke/${encoded}`, { headers: authHeaders(club, session) }),
    sha256,
  );
  const rpc = await fetch(`${config.url}/rest/v1/rpc/create_vereinsdokument_fassung`, { method: "POST", headers: { ...authHeaders(club, session), "Content-Type": "application/json" }, body: JSON.stringify({ p_dokumenttyp_code: values.dokumenttyp_code, p_fassung: values.fassung, p_gueltig_ab: values.gueltig_ab, p_storage_path: path, p_dateiname: values.dateiname, p_sha256: sha256 }) });
  if (!rpc.ok) throw new Error("Die Fassung konnte nicht atomar angelegt werden. Eine identische Wiederholung ist möglich.");
  return await rpc.json() as ClubDocumentVersion;
}
