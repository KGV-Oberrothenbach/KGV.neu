"use client";
import { useEffect, useState } from "react";
import type { ClubContext } from "../../models/auth/club";
import type { BrowserSession } from "../../lib/supabase-auth";
import { canDispatchContracts, createContractRedispatch, listContractDispatches, listDispatchDocuments, listDispatchRecipients, prepareContractDispatch, sendContractDispatch, type Dispatch, type DispatchDocument, type DispatchRecipient } from "../../repositories/contracts/contract-dispatch-repository";
import { describeContractDispatch } from "../../services/communication/contract-dispatch-state";

const role = (value: string) => ({ hauptmitglied: "Hauptmitglied", nebenmitglied: "Nebenmitglied", gesetzliche_vertretung: "Gesetzliche Vertretung", paechter_1: "Pächter", paechter_2: "Weitere Vertragspartei" }[value] ?? value);

type LoadScope = { club: ClubContext; session: BrowserSession; communicationId: number; requestedId: number | null; revision: number };
type DispatchView = LoadScope & { allowed: boolean; items: Dispatch[]; selected: Dispatch | null; recipients: DispatchRecipient[]; documents: DispatchDocument[] };
type FailedLoad = LoadScope & { error: string };

export function ContractDispatchPanel({ club, session, communicationId, contractType, completed }: { club: ClubContext; session: BrowserSession; communicationId: number; contractType: string; completed: boolean }) {
  const [requestedId, setRequestedId] = useState<number | null>(null);
  const [revision, setRevision] = useState(0);
  const [view, setView] = useState<DispatchView | null>(null);
  const [failedLoad, setFailedLoad] = useState<FailedLoad | null>(null);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState("");
  const refresh = () => setRevision(value => value + 1);

  useEffect(() => {
    if (!completed) return;
    let active = true;
    const scope = { club, session, communicationId, requestedId, revision };
    async function load() {
      try {
        const [allowed, items] = await Promise.all([canDispatchContracts(club, session), listContractDispatches(club, session, communicationId)]);
        const selected = items.find(row => row.id === requestedId) ?? items[0] ?? null;
        const [recipients, documents] = selected
          ? await Promise.all([listDispatchRecipients(club, session, selected.id), listDispatchDocuments(club, session, selected.id)])
          : [[], []];
        if (active) setView({ ...scope, allowed, items, selected, recipients, documents });
      } catch {
        if (active) setFailedLoad({ ...scope, error: "Versandstatus konnte nicht geladen werden. Bitte aktualisieren." });
      }
    }
    void load();
    return () => { active = false; };
  }, [club, session, communicationId, completed, requestedId, revision]);

  if (!completed) return null;
  // Do not display or act on a previous member, tab, session or stale status.
  const isCurrent = (scope: LoadScope | null) => scope !== null && scope.club === club && scope.session === session &&
    scope.communicationId === communicationId && scope.requestedId === requestedId && scope.revision === revision;
  const current = isCurrent(view) ? view : null;
  const error = isCurrent(failedLoad) ? failedLoad?.error : null;
  const selected = current?.selected;
  const display = selected ? describeContractDispatch(selected) : null;

  async function perform(action: () => Promise<void>, fallback: string) {
    if (busy) return;
    setBusy(true);
    setMessage("");
    try { await action(); }
    catch (e) { setMessage(e instanceof Error ? e.message : fallback); }
    finally {
      // Even if the HTTP response was lost, invalidate the old read and ask the
      // server again. No actions until a fresh coherent snapshot is available.
      refresh();
      setBusy(false);
    }
  }

  async function prepare() {
    if (!current?.allowed) return;
    await perform(async () => {
      await prepareContractDispatch(club, session, communicationId);
      setMessage("Versandvorschau wurde serverseitig erstellt.");
    }, "Versandvorbereitung fehlgeschlagen.");
  }

  async function send() {
    if (!current?.allowed || !selected || !display?.canSend) return;
    await perform(async () => {
      const result = await sendContractDispatch(club, session, selected.id);
      setMessage(result.success ? "Der Versand wurde vom SMTP-Server angenommen." : result.message ?? "Versand fehlgeschlagen.");
    }, "Versand fehlgeschlagen.");
  }

  async function redispatch() {
    if (!current?.allowed || !selected || !display?.canRedispatch || !window.confirm("Unterlagen erneut senden? Es wird eine neue Versandinstanz mit aktuellen Empfängerdaten erstellt.")) return;
    await perform(async () => {
      await createContractRedispatch(club, session, selected.id);
      setRequestedId(null);
      setMessage("Neue Versandinstanz vorbereitet.");
    }, "Neuversand konnte nicht vorbereitet werden.");
  }

  return <section className="detail-panel contract-dispatch" aria-label="Vertragsversand">
    <div className="data-toolbar"><div><h2>Vertragsversand</h2><p>{contractType}</p></div>
      <button className="secondary-action" disabled={busy} onClick={refresh}>Versandstatus aktualisieren</button>
      {current?.allowed && !current.items.length && <button disabled={busy} onClick={() => void prepare()}>Unterlagen per E-Mail versenden</button>}
    </div>
    {message && <p className="notice" role="status">{message}</p>}
    {!current && <p className="notice" role="status">{error ?? "Versandstatus wird geladen …"}</p>}
    {current && current.items.length > 0 && <>
      <div className="tabs">{current.items.map(x => <button key={x.id} disabled={busy} className={selected?.id === x.id ? "tab active" : "tab"} onClick={() => setRequestedId(x.id)}>{describeContractDispatch(x).label}{x.erneuterversand_von_id ? " · Neuversand" : ""}</button>)}</div>
      {selected && display && <>
        <p><strong>{display.label}</strong>{selected.erneuterversand_von_id && <> · erneuter Versand</>}</p>
        {display.error && <p className="notice" role="status">{display.error}</p>}
        <h3>Empfänger</h3><ul>{current.recipients.map(x => <li key={x.id}><strong>{x.name_snapshot}</strong> · {role(x.rolle)} · {x.email_snapshot ?? "keine E-Mail-Adresse"} · {x.versand_erlaubt ? x.status : (x.nicht_versandfaehig_grund ?? "nicht versandfähig")}{x.letzter_fehler && <> · {x.letzter_fehler}</>}</li>)}</ul>
        <h3>Dokumente</h3><ul>{current.documents.map(x => <li key={x.sortierung}>{x.bezeichnung_snapshot}{x.bindungsstatus === "papier_ausgehaendigt" ? <> · bereits in Papierform ausgehändigt{x.bemerkung_snapshot ? `: ${x.bemerkung_snapshot}` : ""}</> : <> · Mailanhang{x.dateiname_snapshot ? `: ${x.dateiname_snapshot}` : ""}</>}</li>)}</ul>
        <details><summary>Mailtext anzeigen</summary><pre>{selected.text_snapshot}</pre></details>
        <div className="editor-actions">
          {current.allowed && display.canSend && <button disabled={busy} onClick={() => void send()}>{selected.status === "teilweise_fehlerhaft" ? "Fehlgeschlagene E-Mail erneut senden" : "E-Mail senden"}</button>}
          {current.allowed && display.canRedispatch && <button className="secondary-action" disabled={busy} onClick={() => void redispatch()}>Unterlagen erneut senden</button>}
        </div>
      </>}
    </>}
  </section>;
}
