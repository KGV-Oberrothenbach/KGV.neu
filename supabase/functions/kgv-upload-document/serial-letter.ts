import type { SupabaseClient } from "npm:@supabase/supabase-js@2";
import { canonical, canMail, parseLetterHtml, positiveId, resolveLetter, rowHash, selectedRow, sha256, text, uuid, validateRequest } from "./serial-letter-core.mjs";
import { renderSerialPdf } from "./serial-letter-pdf.ts";

type Auth = {userId:string;supabaseAdmin:SupabaseClient;supabaseUser:SupabaseClient};
type Drive = { allocate:()=>Promise<string>;upload:(memberId:number,name:string,bytes:Uint8Array,id:string)=>Promise<void>;download:(id:string)=>Promise<Uint8Array> };
class SerialError extends Error {constructor(message:string,public status=400){super(message);}}
const one=<T>(data:T|T[]|null):T=>{if(Array.isArray(data)){if(data.length!==1)throw new SerialError("Eindeutige Serverantwort fehlt.",409);return data[0];}if(!data)throw new SerialError("Serverantwort fehlt.",409);return data;};
function rpcError(error:{code?:string;message?:string}){const denied=error.code==='42501';throw new SerialError(denied?'Serienbrief oder Ausgabe nicht freigegeben.':error.code==='55000'?'Laufzustand hat sich geändert. Bitte neu laden.':'Serienbriefdaten konnten nicht verarbeitet werden.',denied?403:409);}
async function rpc(client:SupabaseClient,name:string,args:Record<string,unknown>={}){const {data,error}=await client.rpc(name,args);if(error)rpcError(error);return data;}
function sessionId(header:string,actor:string){try{const part=header.replace(/^Bearer\s+/i,'').split('.')[1];const base=part.replace(/-/g,'+').replace(/_/g,'/');const claims=JSON.parse(atob(base.padEnd(Math.ceil(base.length/4)*4,'=')));if(claims.sub!==actor)throw new Error();return uuid(claims.session_id);}catch{throw new SerialError('Gültige Sitzung erforderlich.',403);}}
const reply=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers:{'Content-Type':'application/json','Access-Control-Allow-Origin':'*','Access-Control-Allow-Headers':'authorization, x-client-info, apikey, content-type'}});
const pdfReply=(bytes:Uint8Array)=>new Response(new Uint8Array(bytes),{headers:{'Content-Type':'application/pdf','Cache-Control':'no-store','Access-Control-Allow-Origin':'*','Content-Disposition':'inline; filename="Serienbrief.pdf"'}});
const memberColumns='id,vorname,name,adresse,plz,ort,email,email_info_einwilligung,email_rechnung_einwilligung';
async function template(admin:SupabaseClient,expected?:{template_sha256:string;spec_sha256:string}){
 const {data,error}=await admin.from('pdf_template_catalog').select('storage_path,field_spec_path,checksum,field_spec_checksum,field_spec_version,renderer_version').eq('template_key','briefbogen-allgemein').eq('version','v2').eq('status','published').maybeSingle();
 if(error||!data)throw new SerialError('Briefbogen v2 wurde noch nicht veröffentlicht.',409);
 if(data.field_spec_version!=='briefbogen-allgemein-field-spec/v2'||data.renderer_version!=='top-left/v1')throw new SerialError('Briefbogen-Version stimmt nicht.',409);
 const download=async(path:string)=>{const {data,error}=await admin.storage.from('pdf-templates').download(path);if(error||!data)throw new SerialError('Briefbogen-Datei fehlt.',409);return new Uint8Array(await data.arrayBuffer());};
 const [bytes,specBytes]=await Promise.all([download(data.storage_path),download(data.field_spec_path)]);
 const template_sha256=await sha256(bytes),spec_sha256=await sha256(specBytes);
 if(template_sha256!==data.checksum||spec_sha256!==data.field_spec_checksum||expected&&(template_sha256!==expected.template_sha256||spec_sha256!==expected.spec_sha256))throw new SerialError('Briefbogen-Prüfsumme stimmt nicht.',409);
 const parsed=JSON.parse(new TextDecoder().decode(specBytes));
 return {bytes,spec:Array.isArray(parsed)?parsed:parsed.fields,template_sha256,spec_sha256};
}
async function getRun(admin:SupabaseClient,id:string){const {data,error}=await admin.from('fr213_serial_run').select('*').eq('id',id).maybeSingle();if(error)throw new SerialError('Serienbrieflauf konnte nicht gelesen werden.',409);return data;}
function snapshot(member:Record<string,unknown>,config:Record<string,unknown>,contacts:Record<string,unknown>[],subject:string,body:string,date:string,mailtext:string){
 const name=[text(member.vorname),text(member.name)].filter(Boolean).join(' '),street=text(member.adresse),city=[text(member.plz),text(member.ort)].filter(Boolean).join(' ');
 if(!name||!street||!text(member.plz)||!text(member.ort))throw new SerialError('Eine Empfängeranschrift ist unvollständig.',409);
 const club=text(config.vereinsname),address=[text(config.strasse),[text(config.plz),text(config.ort)].filter(Boolean).join(' ')].filter(Boolean).join(', ');
 if(!club||!address)throw new SerialError('Vereinsanschrift fehlt.',409);
 const email=text(member.email).toLowerCase();
 const fields={absender_name:club,absender_anschrift:address,empfaenger_block:[name,street,city].join('\n'),datum:[text(config.dokument_ort)||text(config.ort),date.split('-').reverse().join('.')].filter(Boolean).join(', '),betreff:subject,anrede:`Sehr geehrte/r Gartenfreund/in ${name},`,brieftext:body,abschluss:'',fusszeile_verein:[address,text(config.standard_email),text(config.standard_telefon),text(config.website)].filter(Boolean).join('\n'),fusszeile_bank:[text(config.kontoinhaber),text(config.iban),text(config.bic),text(config.bankname)].filter(Boolean).join('\n'),fusszeile_vorstand:[...contacts.map(c=>[text(c.bezeichnung),text(c.vorname),text(c.nachname)].filter(Boolean).join(' ')),text(config.registerangabe)].filter(Boolean).join('\n')};
 return {date,fields,recipient_name:name,email,mail_allowed:canMail(email,member.email_info_einwilligung,member.email_rechnung_einwilligung),mailtext};
}
async function begin(auth:Auth,sid:string,body:Record<string,any>){
 const id=uuid(body.run_id);const exportKey=body.export_key;
 await rpc(auth.supabaseUser,'fr213_assert_serial_access',{p_export:exportKey});
 const request={export_key:exportKey,parameters:body.parameters,row_keys:body.row_keys,vorlage:body.vorlage,werte:body.werte};
 const existing=await getRun(auth.supabaseAdmin,id);
 if(existing){if(existing.actor!==auth.userId||existing.export_key!==exportKey||canonical(existing.request)!==canonical(request))throw new SerialError('Lauf-ID nicht freigegeben.',403);return id;}
 const {data:def,error:defError}=await auth.supabaseAdmin.from('app_export_definition').select('export_key,serienbrief_mitglied_id_feld,serienbrief_parzelle_id_feld').eq('export_key',exportKey).maybeSingle();
 const {data:cols,error:colError}=await auth.supabaseAdmin.from('app_export_column_definition').select('column_key').eq('export_key',exportKey).eq('serienbrief_freigegeben',true).order('sortierung');
 if(defError||colError||!def||!cols?.length)throw new SerialError('Serienbrief-Feldkatalog fehlt.',409);
 const keys=cols.map(c=>c.column_key as string),free=validateRequest(request,keys);
 const rows=await rpc(auth.supabaseUser,'rpc_execute_export',{p_export_key:exportKey,p_parameters:body.parameters});
 if(!Array.isArray(rows))throw new SerialError('Export liefert keine Datensätze.',409);
 const matches=new Map<string,any>();const wanted=new Set<string>(body.row_keys);
 for(const raw of rows){const row=selectedRow(raw,def,keys);if(!row)continue;const hash=await rowHash(row);if(!wanted.has(hash))continue;if(matches.has(hash))throw new SerialError('Mehrdeutige Exportauswahl.',409);matches.set(hash,row);}
 if(matches.size!==wanted.size)throw new SerialError('Exportdaten haben sich geändert. Bitte Export neu laden.',409);
 const t=await template(auth.supabaseAdmin);
 const {data:config,error:configError}=await auth.supabaseAdmin.from('vereinskonfiguration').select('vereinsname,strasse,plz,ort,standard_email,standard_telefon,website,registerangabe,kontoinhaber,iban,bic,bankname,dokument_ort').eq('aktiv',true).maybeSingle();
 if(configError||!config)throw new SerialError('Vereinskonfiguration fehlt.',409);
 const contacts=await rpc(auth.supabaseAdmin,'impressum_kontakte');
 const mailtext=await rpc(auth.supabaseAdmin,'vertragsversand_mailtext_snapshot');
 if(typeof mailtext!=='string'||!mailtext.trim())throw new SerialError('Standard-Mailtext fehlt.',409);
 const date=new Intl.DateTimeFormat('sv-SE',{timeZone:'Europe/Berlin',year:'numeric',month:'2-digit',day:'2-digit'}).format(new Date());
 const memberIds=[...new Set([...matches.values()].map(r=>r.mitgliedId as number))],members=new Map<number,Record<string,unknown>>();
 for(let i=0;i<memberIds.length;i+=100){const {data,error}=await auth.supabaseUser.from('mitglied').select(memberColumns).in('id',memberIds.slice(i,i+100));if(error)throw new SerialError('Empfängerdaten nicht freigegeben.',403);for(const m of data??[])members.set(Number(m.id),m);}
 const jobs=[];for(const hash of body.row_keys){const row=matches.get(hash),m=members.get(row.mitgliedId);if(!m)throw new SerialError('Empfänger nicht freigegeben.',403);const subject=resolveLetter(body.vorlage.betreff,row,free,body.werte).trim(),html=resolveLetter(body.vorlage.htmlInhalt,row,free,body.werte,true);if(!subject||subject.length>500||/[\r\n]/.test(subject)||/\{\{|\}\}/.test(subject+html))throw new SerialError('Betreff oder Platzhalter ungültig.');parseLetterHtml(html);jobs.push({row_key:hash,mitglied_id:row.mitgliedId,parzelle_id:row.parzelleId,snapshot:snapshot(m,config,Array.isArray(contacts)?contacts:[],subject,html,date,mailtext)});}
 // The exact run is frozen only after all recipient rows and placeholders validate.
 return await rpc(auth.supabaseAdmin,'fr213_begin_serial_run',{p_actor:auth.userId,p_session:sid,p_run:id,p_export:exportKey,p_request:request,p_template:t.template_sha256,p_spec:t.spec_sha256,p_jobs:jobs});
}
async function load(auth:Auth,sid:string,id:string){return one<any>(await rpc(auth.supabaseAdmin,'fr213_load_serial_letter',{p_actor:auth.userId,p_session:sid,p_letter:id}));}
async function verifyDrive(drive:Drive,id:string,hash:string){const bytes=await drive.download(id);if(await sha256(bytes)!==hash)throw new SerialError('Archivdatei stimmt nicht mit dem reservierten PDF überein.',409);return bytes;}
export async function handleSerialLetter(auth:Auth,header:string,body:Record<string,any>,drive:Drive){
 try{
  const sid=sessionId(header,auth.userId),action=body.action;
  if(action==='serienbrief_begin')return reply({run_id:await begin(auth,sid,body)});
  if(action==='serienbrief_output_download'){
   const id=positiveId(body.output_id),documentId=await rpc(auth.supabaseUser,'fr213_serial_output_document',{p_id:id});if(!documentId)throw new SerialError('Ausgabe nicht freigegeben.',403);
   const {data,error}=await auth.supabaseAdmin.from('fr213_serial_letter').select('document_id,drive_file_id,pdf_sha256').eq('output_id',id).maybeSingle();if(error||!data||data.document_id!==documentId||!data.drive_file_id||!data.pdf_sha256)throw new SerialError('Ausgabedokument fehlt.',409);
   return pdfReply(await verifyDrive(drive,data.drive_file_id,data.pdf_sha256));
  }
  if(action!=='serienbrief_preview'&&action!=='serienbrief_archive')throw new SerialError('Unbekannte Serienbriefaktion.');
  const id=uuid(body.letter_id),l=await load(auth,sid,id);
  if(l.document_id){if(action==='serienbrief_archive')return reply({letter_id:id,document_id:l.document_id,output_id:l.output_id});return pdfReply(await verifyDrive(drive,l.drive_file_id,l.pdf_sha256));}
  const run=await getRun(auth.supabaseAdmin,l.run_id);if(!run||run.actor!==auth.userId)throw new SerialError('Lauf nicht freigegeben.',403);
  const t=await template(auth.supabaseAdmin,run),bytes=await renderSerialPdf(t.bytes,t.spec,l.snapshot.fields,l.snapshot.date),hash=await sha256(bytes);
  if(action==='serienbrief_preview')return pdfReply(bytes);
  // No archive call is made by the preview action. Freeze bytes and the preallocated Drive ID before upload.
  const reserved=one<any>(await rpc(auth.supabaseAdmin,'fr213_reserve_serial_file',{p_actor:auth.userId,p_session:sid,p_letter:id,p_hash:hash,p_size:bytes.length,p_drive:l.drive_file_id??await drive.allocate(),p_name:`Serienbrief_${id}.pdf`}));
  if(!reserved.document_id){await drive.upload(Number(l.mitglied_id),reserved.file_name,bytes,reserved.drive_file_id);await verifyDrive(drive,reserved.drive_file_id,hash);}
  const done=one<any>(await rpc(auth.supabaseAdmin,'fr213_finish_serial_letter',{p_actor:auth.userId,p_session:sid,p_letter:id,p_verified_hash:hash}));
  return reply({letter_id:id,document_id:done.document_id,output_id:done.output_id});
 }catch(error){if(error instanceof SerialError)return reply({message:error.message},error.status);console.error('[serienbrief] Verarbeitung fehlgeschlagen',error instanceof Error?error.name:'unknown');return reply({message:'Serienbriefverarbeitung fehlgeschlagen. Den bestehenden Lauf erneut öffnen; nicht neu erstellen.'},409);}
}
