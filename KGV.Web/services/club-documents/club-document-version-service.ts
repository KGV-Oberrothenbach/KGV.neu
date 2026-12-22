import type { ClubDocumentVersion } from "../../models/club-documents/club-document";

export function getValidClubDocumentVersion(versions: ClubDocumentVersion[], documentType: string, date: string): ClubDocumentVersion | null {
  const matches = versions.filter((version) => version.dokumenttyp_code === documentType && version.gueltig_ab <= date && (version.gueltig_bis === null || version.gueltig_bis >= date));
  if (matches.length > 1) throw new Error(`Mehrere gültige Fassungen für ${documentType} am ${date}.`);
  return matches[0] ?? null;
}

export function predecessorEnd(successorStart: string): string {
  const date = new Date(`${successorStart}T00:00:00Z`); date.setUTCDate(date.getUTCDate() - 1); return date.toISOString().slice(0, 10);
}

export function createClubDocumentStoragePath(documentType: string, version: string, fileName: string): string {
  if (!documentType || !version || !fileName || !/\.pdf$/i.test(fileName)) throw new Error("Dokumenttyp, Fassung und eine PDF-Datei sind erforderlich.");
  if ([documentType, version, fileName].some((value) => /[\\/]/.test(value) || value === "." || value === ".." || !value.trim())) throw new Error("Dokumenttyp, Fassung und Dateiname dürfen keinen Pfadtrenner enthalten.");
  return `vereinsunterlagen/${documentType}/${version}/${fileName}`;
}

export async function clubDocumentSha256(content: ArrayBuffer): Promise<string> {
  return Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256", content))).map(x => x.toString(16).padStart(2, "0")).join("");
}

export async function ensureImmutableClubPdf(
  upload: () => Promise<Response>, download: () => Promise<Response>, expectedSha256: string,
): Promise<void> {
  try {
    if ((await upload()).ok) return;
  } catch { /* An interrupted upload may already have reached Storage. */ }
  const existing = await download();
  if (!existing.ok || await clubDocumentSha256(await existing.arrayBuffer()) !== expectedSha256)
    throw new Error("Die PDF konnte nicht unveränderlich gespeichert werden.");
}
