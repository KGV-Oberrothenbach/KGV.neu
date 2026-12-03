import type { ReactNode } from "react";
import type { SerienbriefEmpfaenger } from "./serienbrief-vorschau";

// Layout is a readable editing approximation, not the canonical PDF renderer.
export function SerienbriefBriefbogen({ vereinsname, empfaenger, datum, children }: { vereinsname: string; empfaenger?: SerienbriefEmpfaenger; datum: string; children: ReactNode }) {
  return <article className="sb-paper" aria-label="Briefansicht">
    <header className="sb-letterhead"><strong>{vereinsname}</strong><small>Briefkopf und Vereinsdaten · automatisch im PDF</small></header>
    <div className="sb-address-row"><address className="sb-automatic">
      <small>Empfängeranschrift · automatisch</small>
      {empfaenger ? <><div>{[empfaenger.vorname, empfaenger.name].filter(Boolean).join(" ")}</div><div>{empfaenger.adresse}</div><div>{[empfaenger.plz, empfaenger.ort].filter(Boolean).join(" ")}</div></> : <><div>Vorname Nachname</div><div>Straße und Hausnummer</div><div>PLZ Ort</div></>}
    </address><div className="sb-date"><small>Briefdatum · automatisch</small><div>{datum}</div></div></div>
    <div className="sb-letter-content">{children}</div>
    <footer className="sb-letterfoot"><span>Vereinsdaten</span><span>Bankverbindung</span><span>Vorstand / Register</span></footer>
  </article>;
}
