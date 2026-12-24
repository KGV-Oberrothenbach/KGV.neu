"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import type { BrowserSession } from "../../lib/supabase-auth";
import { callSupabaseRpc } from "../../lib/supabase/rpc-client";
import { FachrechtV2 } from "../../security/fachrechte-v2";
import { useSelectedClub } from "../auth/AuthProvider";
import "./rollenstandardrechte.css";

type Role = [string, string, string];
function matrixRoles(cells: Cell[]): Role[] {
  return Array.from(new Map(cells.map(c => [`${c.rollentyp}:${c.rollencode}`, [c.rollentyp,c.rollencode,c.rollentitel] as Role])).values()).sort((a,b) => a[0].localeCompare(b[0]) || a[2].localeCompare(b[2],"de"));
}
const groups = ["Mitglieder & Mitgliedschaft", "Parzellen, Pacht & Wertermittlung", "Zähler & Ablesungen", "Finanzen & Jahresabschluss", "Arbeitsstunden & Arbeitseinsätze", "Dokumente & Vorlagen", "Verträge, Vorgänge & Kommunikation", "Vereinsorganisation", "Auswertungen & Export", "Benutzer & Systemsicherheit"];
const knownCodes = new Set<string>(Object.values(FachrechtV2));
type Cell = { rollentyp: string; rollencode: string; rollentitel: string; code: string; gruppe: string; titel: string; erlaubt: boolean; editierbar: boolean };
const cellKey = (cell: Cell) => `${cell.rollentyp}:${cell.rollencode}:${cell.code}`;
function validate(raw: unknown): Cell[] {
  if (!Array.isArray(raw) || raw.length === 0 || raw.length % 55 !== 0 || knownCodes.size !== 55) throw new Error("Unvollständige Rollenstandardmatrix.");
  const keys = new Set<string>();
  const metadata = new Map<string, string>();
  const cells = raw.map(item => {
    if (!item || typeof item !== "object" || Array.isArray(item)) throw new Error("Ungültige Matrixzelle.");
    const c = item as Cell;
    const key = `${c.rollentyp}:${c.rollencode}:${c.code}`;
    if (!(["verein","mitglied","zusatzrolle"].includes(c.rollentyp)) || typeof c.rollencode !== "string" || !c.rollencode || !knownCodes.has(c.code) || keys.has(key) || !/^[A-J]$/.test(c.gruppe) || typeof c.titel !== "string" || typeof c.rollentitel !== "string" || typeof c.erlaubt !== "boolean" || typeof c.editierbar !== "boolean") throw new Error("Ungültige Rollenstandardmatrix.");
    const info = `${c.gruppe}:${c.titel}`;
    if (metadata.has(c.code) && metadata.get(c.code) !== info) throw new Error("Widersprüchliche Fachrechtedaten.");
    metadata.set(c.code, info); keys.add(key);
    return c;
  });
  if (matrixRoles(cells).length * 55 !== cells.length) throw new Error("Unvollständige Standardmatrix.");
  return cells;
}

export function Rollenstandardrechte({ session, canManageRights }: { session: BrowserSession; canManageRights: boolean }) {
  const club = useSelectedClub();
  const [cells, setCells] = useState<Cell[] | null>(null);
  const [pending, setPending] = useState<Record<string, boolean>>({});
  const [message, setMessage] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const locked = useRef(false);
  const epoch = useRef(0);
  const load = useCallback(async () => {
    const version = ++epoch.current;
    setError("");
    setCells(null);
    setPending({});
    try {
      const rows = validate(await callSupabaseRpc<unknown>({ club, session }, "ap02_list_function_defaults", {}));
      if (epoch.current === version) setCells(rows);
    } catch (e) {
      if (epoch.current === version) setError(e instanceof Error ? e.message : "Rollenstandardrechte konnten nicht geladen werden.");
    }
  }, [club, session]);
  useEffect(() => { void load(); return () => { epoch.current++; }; }, [load]);
  const pendingCount = Object.keys(pending).length;
  function change(cell: Cell) {
    if (!canManageRights || !cell.editierbar || locked.current) return;
    const key = cellKey(cell);
    setPending(current => {
      const next = { ...current };
      if (key in next) delete next[key];
      else next[key] = !cell.erlaubt;
      return next;
    });
    setMessage(""); setError("");
  }
  async function save() {
    if (!cells || !canManageRights || locked.current || !pendingCount) return;
    const changes = cells.filter(cell => cellKey(cell) in pending).map(cell => ({
      rollentyp: cell.rollentyp, rollencode: cell.rollencode, fachrecht: cell.code,
      erlaubt: pending[cellKey(cell)], erwartet: cell.erlaubt
    }));
    locked.current = true; setBusy(true); setError(""); setMessage("");
    const version = epoch.current;
    try {
      const count = await callSupabaseRpc<number>({ club, session }, "ap02_set_function_defaults", { p_changes: changes });
      if (epoch.current === version) {
        setPending({});
        setMessage(`${count} Änderungen gespeichert.`);
        await load();
      }
      window.dispatchEvent(new Event("kgv-fachrechte-changed"));
    } catch (e) {
      if (epoch.current === version) setError(e instanceof Error ? e.message : "Speichern fehlgeschlagen.");
    } finally { locked.current = false; setBusy(false); }
  }
  const roles = matrixRoles(cells ?? []);
  const rights = cells?.filter(c => c.rollentyp === roles[0]?.[0] && c.rollencode === roles[0]?.[1]) ?? [];
  const byKey = new Map(cells?.map(c => [`${c.rollentyp}:${c.rollencode}:${c.code}`, c]) ?? []);
  return <section className="data-workspace rollenstandardrechte" aria-label="Rollenstandardrechte">
    <h2>Standardrechte der Vereinsfunktionen</h2>
    <p>Änderungen gelten sofort für alle betroffenen Funktionsträger. Individuelle Ausnahmen bleiben erhalten.</p>
    {message && <p role="status" className="notice">{message}</p>}
    {error && <p role="alert" className="notice">{error}</p>}
    {cells === null && !error && <p role="status">Lade Rollenstandardrechte …</p>}
    {cells && <div className="data-table-wrap rollenstandard-matrix"><table><thead><tr><th>Fachrecht</th>{roles.map(r => <th scope="col" key={`${r[0]}:${r[1]}`}>{r[2]}</th>)}</tr></thead><tbody>
      {groups.map((title, index) => {
        const code = String.fromCharCode(65 + index);
        return <GroupRows key={code} group={code} title={title} rights={rights.filter(r => r.gruppe === code).sort((a,b) => a.code.localeCompare(b.code))} roles={roles} byKey={byKey} pending={pending} canChange={canManageRights && !busy} onChange={change} />;
      })}
    </tbody></table></div>}
    {canManageRights && cells && <div className="rollenstandard-save"><p role="status">{pendingCount ? `${pendingCount} ungespeicherte Änderungen` : "Keine ungespeicherten Änderungen"}</p><button type="button" disabled={busy || !pendingCount} onClick={() => void save()}>{busy ? "Wird gespeichert …" : "Speichern"}</button><button type="button" className="secondary-action" disabled={busy || !pendingCount} onClick={() => setPending({})}>Abbrechen</button></div>}
  </section>;
}
function GroupRows({ group, title, rights, roles, byKey, pending, canChange, onChange }: { group: string; title: string; rights: Cell[]; roles: Role[]; byKey: Map<string, Cell>; pending: Record<string, boolean>; canChange: boolean; onChange: (cell: Cell) => void }) {
  return <><tr className="rollenstandard-gruppe"><th colSpan={roles.length + 1}>{group} · {title}</th></tr>{rights.map(right => <tr key={right.code}><th scope="row"><strong>{right.titel}</strong><small>{right.code}</small></th>{roles.map(r => {
    const cell = byKey.get(`${r[0]}:${r[1]}:${right.code}`)!;
    const draft = cellKey(cell) in pending;
    const allowed = draft ? pending[cellKey(cell)] : cell.erlaubt;
    return <td key={`${r[0]}:${r[1]}`} className={draft ? "rollenstandard-pending" : undefined}><input type="checkbox" aria-label={`${right.titel} – ${r[2]}`} title={cell.editierbar ? (draft ? "Ungespeichert: " : "") + (allowed ? "Erlaubt" : "Nicht erlaubt") : "Geschützter Standard"} checked={allowed} disabled={!canChange || !cell.editierbar} onChange={() => onChange(cell)} />{!cell.editierbar && <span aria-label="Geschützt" title="Geschützt"> 🔒</span>}</td>;
  })}</tr>)}</>;
}
