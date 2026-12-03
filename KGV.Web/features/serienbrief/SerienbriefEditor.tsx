"use client";
import { useRef, useState } from "react";
import { SerienbriefAnrede } from "./SerienbriefAnrede";
import { SerienbriefBetreff } from "./SerienbriefBetreff";
import { SerienbriefBriefbogen } from "./SerienbriefBriefbogen";
import { SerienbriefTextEditor, type SerienbriefTextEditorHandle } from "./SerienbriefTextEditor";
import { SerienbriefFeldkatalog } from "./SerienbriefFeldkatalog";
import { SerienbriefFreifeldForm } from "./SerienbriefFreifeldForm";
import { emptySerienbriefFreifeld, serienbriefFreifeldFehler, serienbriefKeyVorschlag, serienbriefPlaceholderErsetzen, serienbriefPlaceholderVerwendet, type SerienbriefFreifeld, type SerienbriefFreifeldEntwurf } from "./serienbrief-freifeld";
import { insertSerienbriefPlaceholder, serienbriefPlaceholder } from "./serienbrief-placeholder";
import type { SerienbriefExportFeld } from "../../models/serienbrief/serienbrief-export-context";
import { validateVorlage } from "../../services/serienbrief/serienbrief-vorlage-service";

export type SerienbriefEditorState={vorlagenName:string;betreff:string;anredeModus:"briefanrede";htmlInhalt:string;freieFelder:SerienbriefFreifeld[]};
export const emptySerienbriefEditorState=():SerienbriefEditorState=>({vorlagenName:"",betreff:"",anredeModus:"briefanrede",htmlInhalt:"<p></p>",freieFelder:[]});
export function serienbriefEditorErrors(state:SerienbriefEditorState){return {vorlagenName:!state.vorlagenName.trim(),betreff:!state.betreff.trim(),htmlInhalt:!state.htmlInhalt.replace(/<[^>]*>/g,"").replace(/&nbsp;/g," ").trim()};}
export function SerienbriefEditor({onBack,felder,onPreview,initialState,vereinsname="Verein",datum="",onSave,existing=false,busy=false,onDraft,message:externalMessage=""}:{onBack:()=>void;felder:SerienbriefExportFeld[];onPreview?:(state:SerienbriefEditorState)=>void;initialState?:SerienbriefEditorState;vereinsname?:string;datum?:string;onSave?:(state:SerienbriefEditorState,copy:boolean)=>Promise<void>;existing?:boolean;busy?:boolean;onDraft?:(state:SerienbriefEditorState)=>void;message?:string}){
  const [state,setState]=useState(()=>initialState??emptySerienbriefEditorState()),[message,setMessage]=useState(""),[target,setTarget]=useState<"betreff"|"text"|null>(null),[entwurf,setEntwurf]=useState<SerienbriefFreifeldEntwurf|null>(null),[bearbeitetesFeld,setBearbeitetesFeld]=useState<string|null>(null),[schluesselManuell,setSchluesselManuell]=useState(false);
  const subjectRef=useRef<HTMLInputElement>(null),textRef=useRef<SerienbriefTextEditorHandle>(null),errors=serienbriefEditorErrors(state);
  const update=(patch:Partial<SerienbriefEditorState>)=>setState(current=>({...current,...patch,anredeModus:"briefanrede"}));
  const insert=(feld:Pick<SerienbriefExportFeld,"schluessel"|"anzeigename">)=>{const placeholder=serienbriefPlaceholder(feld.schluessel);if(target==="betreff"&&subjectRef.current){const input=subjectRef.current,start=input.selectionStart??state.betreff.length,end=input.selectionEnd??start;update({betreff:insertSerienbriefPlaceholder(state.betreff,start,end,feld.schluessel)});requestAnimationFrame(()=>{input.focus();input.setSelectionRange(start+placeholder.length,start+placeholder.length);});}else if(target==="text")textRef.current?.insert(placeholder);else setMessage("Bitte zuerst Betreff oder Brieftext auswählen.");};
  const newFreeField=()=>{setEntwurf(emptySerienbriefFreifeld());setBearbeitetesFeld(null);setSchluesselManuell(false);};
  const editFreeField=(feld:SerienbriefFreifeld)=>{setEntwurf({...feld});setBearbeitetesFeld(feld.schluessel);setSchluesselManuell(true);};
  const updateEntwurf=(patch:Partial<SerienbriefFreifeldEntwurf>)=>{if("schluessel" in patch)setSchluesselManuell(true);setEntwurf(current=>current?{...current,...patch}:current);};
  const updateName=(anzeigename:string)=>setEntwurf(current=>current?{...current,anzeigename,schluessel:schluesselManuell?current.schluessel:serienbriefKeyVorschlag(anzeigename)}:current);
  const saveFreeField=()=>{if(!entwurf)return;const fehler=serienbriefFreifeldFehler(entwurf,felder.map(feld=>feld.schluessel),state.freieFelder,bearbeitetesFeld??undefined);if(fehler){setMessage(fehler);return;}const key=entwurf.schluessel.trim(),name=entwurf.anzeigename.trim();if(bearbeitetesFeld){update({freieFelder:state.freieFelder.map(feld=>feld.schluessel===bearbeitetesFeld?{...feld,...entwurf,schluessel:key,anzeigename:name}:feld),betreff:serienbriefPlaceholderErsetzen(state.betreff,bearbeitetesFeld,key),htmlInhalt:serienbriefPlaceholderErsetzen(state.htmlInhalt,bearbeitetesFeld,key)});}else update({freieFelder:[...state.freieFelder,{...entwurf,schluessel:key,anzeigename:name,sortierung:state.freieFelder.length+1}]});setEntwurf(null);setMessage("");};
  const deleteFreeField=(feld:SerienbriefFreifeld)=>{if(serienbriefPlaceholderVerwendet(state.betreff,feld.schluessel)||serienbriefPlaceholderVerwendet(state.htmlInhalt,feld.schluessel)){setMessage(`Das Feld „${feld.anzeigename}“ wird in der Vorlage verwendet.`);return;}update({freieFelder:state.freieFelder.filter(item=>item.schluessel!==feld.schluessel)});};
  const valid=(save:boolean)=>{if(entwurf){setMessage("Bitte das freie Feld zuerst speichern oder abbrechen.");return false;}if((save&&errors.vorlagenName)||errors.betreff||errors.htmlInhalt){setMessage("Bitte die Pflichtfelder ausfüllen.");return false;}const unknown=validateVorlage(state,felder.map(f=>f.schluessel)).unknown;if(unknown.length){setMessage(`Unbekannte Platzhalter: ${unknown.join(", ")}`);return false;}return true;};
  const startPreview=()=>{if(valid(false))onPreview?.(state);};
  const save=async(copy:boolean)=>{if(!onSave||!valid(true))return;setMessage("");try{await onSave(state,copy);}catch(cause){setMessage(cause instanceof Error?cause.message:"Vorlage konnte nicht gespeichert werden.");}};
  const back=()=>{onDraft?.(state);onBack();};
  return <section className="data-workspace serienbrief-workspace serienbrief-editor">
    <div className="sb-actions"><button type="button" className="secondary-action" disabled={busy} onClick={back}>Zurück zur Auswahl</button></div>
    <h2>Serienbrief bearbeiten</h2><p>Blau umrandete Felder sind bearbeitbar. Grau gekennzeichnete Angaben werden automatisch ergänzt.</p>
    <label className="sb-field"><span className="sb-field-title">Vorlagenname <small>Nur beim Speichern einer Vorlage erforderlich</small></span><input value={state.vorlagenName} onChange={event=>update({vorlagenName:event.target.value})} placeholder="z. B. Aufforderung zum Zählerwechsel"/></label>
    <div className="sb-grid"><SerienbriefBriefbogen vereinsname={vereinsname} datum={datum}>
      <SerienbriefBetreff value={state.betreff} onChange={betreff=>update({betreff})} inputRef={subjectRef} onActive={()=>setTarget("betreff")}/><SerienbriefAnrede/>
      <SerienbriefTextEditor disabled={busy} ref={textRef} value={state.htmlInhalt} onChange={htmlInhalt=>update({htmlInhalt})} onActive={()=>setTarget("text")}/>
      <p className="sb-help">Briefabschluss bei Bedarf im Brieftext erfassen. Diese Bearbeitungsansicht orientiert sich am Briefbogen; sie ist noch keine maßstabgetreue PDF-Ausgabe.</p>
    </SerienbriefBriefbogen><div className="sb-sidebar"><p className="sb-help">Einfügeziel: <strong>{target==="betreff"?"Betreff":target==="text"?"Brieftext":"Noch nicht ausgewählt"}</strong></p><SerienbriefFeldkatalog felder={felder} freieFelder={state.freieFelder} onInsert={insert} onNewFreeField={newFreeField} onEditFreeField={editFreeField} onDeleteFreeField={deleteFreeField}/>{entwurf&&<SerienbriefFreifeldForm entwurf={entwurf} onChange={updateEntwurf} onNameChange={updateName} onSave={saveFreeField} onCancel={()=>setEntwurf(null)} fehler={serienbriefFreifeldFehler(entwurf,felder.map(feld=>feld.schluessel),state.freieFelder,bearbeitetesFeld??undefined)}/>}</div></div>
    {(message||externalMessage)&&<p className="notice" role="status">{message||externalMessage}</p>}
    <div className="sb-actions">{onSave&&<><button type="button" className="secondary-action" disabled={busy} onClick={()=>void save(!existing)}>{existing?"Änderungen in Vorlage speichern":"Als Vorlage speichern"}</button>{existing&&<button type="button" className="secondary-action" disabled={busy} onClick={()=>void save(true)}>Als neue Vorlage speichern</button>}</>}<button type="button" disabled={busy} onClick={startPreview}>Weiter – nur für diesen Serienbrief</button></div>
  </section>;
}
