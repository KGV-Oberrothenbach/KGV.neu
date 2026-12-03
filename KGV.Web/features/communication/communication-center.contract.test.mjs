import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
const root = new URL("../../", import.meta.url);
const [navigation, page, service, repository, feature] = await Promise.all([
  readFile(new URL("services/workspace/navigation-service.ts", root), "utf8"),
  readFile(new URL("app/page.tsx", root), "utf8"),
  readFile(new URL("services/communication/communication-service.ts", root), "utf8"),
  readFile(new URL("repositories/communication/communication-repository.ts", root), "utf8"),
  readFile(new URL("features/communication/CommunicationCenter.tsx", root), "utf8"),
]);
assert.match(navigation, /canAccessCommunication/);
assert.match(navigation, /openProcessCount/);
assert.match(navigation, /groups\.processes/);
assert.match(page, /const hasRight = \(code: string\) => hasFachrechtV2\(fachrechteV2, code\)/);
assert.match(page, /const canAccessCommunication = communicationAreas\.some/); assert.match(navigation, /communicationMenuKeys\(capabilities\.communicationAreas\)/);
assert.doesNotMatch(page, /const canAccessCommunication\s*=\s*context\.role/);
assert.match(page, /refreshOpenProcessCount/);
assert.match(page, /effectiveActiveId === "signaturen"/);
assert.match(page, /effectiveActiveId === "verlauf"/);
assert.match(page, /isOpenCommunicationWorkItem/);
assert.doesNotMatch(page, /context\.role === "user"[^\n]*CommunicationCenter/);
assert.match(service, /vertrag_signatur[\s\S]*entwurf,vorbereitet,zur_signatur/);
assert.match(service, /vorgangstyp: "eq\.mail"[\s\S]*mail_bereit,wird_versendet,fehler/);
assert.match(service, /vorgangstyp: "eq\.druck"[\s\S]*druck_bereit,fehler/);
assert.match(service, /status: "in\.\(erledigt,abgebrochen,verworfen\)"/);
assert.match(service, /isOpenCommunicationWorkItem/);
assert.match(service, /isHistoryCommunicationItem/);
assert.match(service, /zugewiesen_an: `eq\.\$\{userId\}`/);
assert.match(service, /zugewiesen_an: "is\.null"/);
assert.match(repository, /callSupabaseRpc<CommunicationItem\[\]>\(\{ club, session \}, "fr209_claim_kommunikationsvorgang", \{ p_id: id \}\)/);
assert.match(repository, /zugewiesen_an: `eq\.\$\{userId\}`/);
assert.match(repository, /callSupabaseRpc<CommunicationItem\[\]>\(\{ club, session \}, "fr209_release_kommunikationsvorgang", \{ p_id: id \}\)/);
assert.match(service, /wartungsvertrag_verlaengerung/);
assert.match(feature, /fehlertext/);
assert.match(feature, /Druck erledigt/);
assert.match(feature, /showAllHistory/);
assert.doesNotMatch(feature, /tabs\.map/);
assert.match(repository, /gedruckt_am/);
assert.match(repository, /callSupabaseRpc<CommunicationItem\[\]>\(\{ club, session \}, "fr213_complete_print", \{ p_id: id \}\)/);
assert.doesNotMatch(repository, /gedruckt_am: new Date/);
assert.doesNotMatch(feature, /createSignedUrl|publicUrl|storage\.from/);
assert.match(repository, /rows\.length !== 1 \|\| rows\[0\]\.id !== id \|\| rows\[0\]\.zugewiesen_an !== userId/);
assert.match(repository, /rows\.length !== 1 \|\| rows\[0\]\.id !== id \|\| rows\[0\]\.zugewiesen_an !== null/);
