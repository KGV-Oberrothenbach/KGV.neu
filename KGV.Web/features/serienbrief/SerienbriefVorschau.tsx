"use client";
import type { ClubContext } from "../../models/auth/club";
import type { BrowserSession } from "../../lib/supabase-auth";
import { SerienbriefLauf } from "./SerienbriefLauf";
import { sanitizeAnnouncementHtml } from "../announcements/announcement-html";
import type { SerienbriefEditorState } from "./SerienbriefEditor";
import { SerienbriefBriefbogen } from "./SerienbriefBriefbogen";
import { briefanrede, resolveSerienbriefText, type SerienbriefEmpfaenger, type SerienbriefRunState } from "./serienbrief-vorschau";
import { bereiteSerienbriefeVor } from "../../services/serienbrief/serienbrief-render-service";
export function SerienbriefVorschau({club,session,exportKey,parameters,vorlage,run,empfaenger,onBack,onEditor,onIndex,vereinsname="Verein",datum="",laufdatum=""}:{club:ClubContext;session:BrowserSession;exportKey:string;parameters:Record<string,unknown>;vorlage:SerienbriefEditorState;run:SerienbriefRunState;empfaenger:Map<number,SerienbriefEmpfaenger>;onBack:()=>void;onEditor:()=>void;onIndex:(index:number)=>void;vereinsname?:string;datum?:string;laufdatum?:string}){
  const row=run.selectedRows[run.previewIndex],member=row?.mitgliedId==null?null:empfaenger.get(row.mitgliedId);
  if(!row||!member)return <section className="data-workspace"><p className="notice">Für den Vorschau-Datensatz fehlen Empfängerdaten.</p><button type="button" onClick={onBack}>Zurück</button></section>;
  const subject=resolveSerienbriefText(vorlage.betreff,row,vorlage,run.freifeldWerte),body=resolveSerienbriefText(vorlage.htmlInhalt,row,vorlage,run.freifeldWerte,true),errors=[...subject.fehler,...body.fehler];
  const preparation=bereiteSerienbriefeVor(run.selectedRows,vorlage,run.freifeldWerte,empfaenger,laufdatum);
  return <section className="data-workspace serienbrief-workspace serienbrief-vorschau"><div className="sb-actions"><button type="button" className="secondary-action" onClick={onEditor}>Zurück zum Editor</button><button type="button" className="secondary-action" onClick={onBack}>Zurück zur Empfängerauswahl</button></div><h2>Serienbriefvorschau – Entwurf</h2><div className="sb-actions"><button type="button" disabled={run.previewIndex===0} onClick={()=>onIndex(run.previewIndex-1)}>Vorheriger Brief</button><span aria-live="polite">{run.previewIndex+1} / {run.selectedRows.length}</span><button type="button" disabled={run.previewIndex===run.selectedRows.length-1} onClick={()=>onIndex(run.previewIndex+1)}>Nächster Brief</button></div>{errors.length>0&&<p className="notice" role="alert">{errors.join(" · ")}</p>}
    <SerienbriefBriefbogen vereinsname={vereinsname} datum={datum} empfaenger={member}><h3>{subject.text}</h3><p>{briefanrede(member)}</p><div className="sb-preview-body" dangerouslySetInnerHTML={{__html:sanitizeAnnouncementHtml(body.text)}}/></SerienbriefBriefbogen>
    <h3>Prüfung des gesamten Serienbrieflaufs</h3><p>{preparation.erfolgreich.length} von {run.selectedRows.length} Schreiben inhaltlich vorbereitet · {preparation.fehler.length} fehlerhaft.</p>{preparation.globaleFehler.map(error=><p className="notice" key={error}>{error}</p>)}{preparation.fehler.map(error=><p className="notice" key={error.rowKey}>Datensatz {error.rowKey}: {error.meldung}</p>)}<SerienbriefLauf club={club} session={session} exportKey={exportKey} parameters={parameters} run={run} vorlage={vorlage} disabled={preparation.fehler.length>0||preparation.globaleFehler.length>0||preparation.erfolgreich.length!==run.selectedRows.length}/>
  </section>;
}
