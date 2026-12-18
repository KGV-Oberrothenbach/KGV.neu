import type { CommunicationArea } from "../../models/communication/communication-item";

// The allowed areas come from the server, not from a role label or one broad bit.
const menuKeys = {
  signature: "signatures", documents: "documents", board: "board", mail: "mailOutbox",
  sent: "sent", print: "printOutput", history: "history",
} as const satisfies Record<CommunicationArea, string>;
type MenuKey = (typeof menuKeys)[CommunicationArea];
const orderedAreas = Object.keys(menuKeys) as CommunicationArea[];

export function parseCommunicationAreas(raw: unknown): CommunicationArea[] {
  // Array.from visits sparse positions as undefined instead of skipping them.
  if (!Array.isArray(raw) || Array.from(raw).some(area => typeof area !== "string" || !orderedAreas.includes(area as CommunicationArea))
      || new Set(raw).size !== raw.length) throw new Error("Ungültige Vorgangsberechtigungen.");
  return orderedAreas.filter(area => raw.includes(area));
}

export function communicationMenuKeys(areas: readonly CommunicationArea[]): MenuKey[] {
  return orderedAreas.filter(area => areas.includes(area)).map(area => menuKeys[area]);
}
