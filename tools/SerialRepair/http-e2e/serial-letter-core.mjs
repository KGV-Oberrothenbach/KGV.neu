// Pure input and layout functions; never interpret HTML in the PDF runtime.
export const canonical = value => value === null || typeof value !== 'object' ? JSON.stringify(value) : Array.isArray(value) ? '[' + value.map(canonical).join(',') + ']' : '{' + Object.keys(value).sort().map(k => JSON.stringify(k) + ':' + canonical(value[k])).join(',') + '}';
export const sha256 = async bytes => Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',bytes)),b=>b.toString(16).padStart(2,'0')).join('');
export const rowHash = row => sha256(new TextEncoder().encode(canonical(row)));
export const text = value => String(value ?? '').trim();
const keyPattern=/^[a-z][a-z0-9_]*$/;
const uuidPattern=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export const uuid = value => {if(typeof value!=='string'||!uuidPattern.test(value))throw new Error('Ungültige Lauf- oder Brief-ID.');return value;};
export const positiveId = value => {const n=Number(value);if(!Number.isSafeInteger(n)||n<=0)throw new Error('Ungültige Objekt-ID.');return n;};
export function selectedRow(raw,def,keys) {
 const status=raw.serienbrief_empfaenger_status;
 if(!['hauptpaechter','legacy_eindeutig'].includes(status))return null;
 const mid=positiveId(raw[def.serienbrief_mitglied_id_feld]);
 const pid=def.serienbrief_parzelle_id_feld&&raw[def.serienbrief_parzelle_id_feld]!=null?positiveId(raw[def.serienbrief_parzelle_id_feld]):null;
 const werte=Object.fromEntries(keys.map(key=>{if(!Object.hasOwn(raw,key))throw new Error('Exportfeld fehlt.');return [key,raw[key]];}));
 return {mitgliedId:mid,parzelleId:pid,empfaengerStatus:status,werte};
}
const escapeHtml=s=>String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
export function resolveLetter(input,row,free,values,html=false) {
 if(typeof input!=='string'||input.length>30000)throw new Error('Brieftext ist ungültig oder zu lang.');
 return input.replace(/\{\{([a-z][a-z0-9_]*)\}\}/g,(_,key)=>{
  let value;
  if(Object.hasOwn(row.werte,key))value=row.werte[key];
  else if(free.has(key)) {
   const f=free.get(key);value=values[key];
   if(value==null||value==='') {if(f.pflicht)throw new Error('Pflichtfeld fehlt: '+key);return '';}
   if(typeof value!=='string')throw new Error('Ungültiges Freifeld.');
   if(f.typ==='date'){if(!/^\d{4}-\d{2}-\d{2}$/.test(value)||new Date(value).toISOString().slice(0,10)!==value)throw new Error('Ungültiges Datum.');value=value.split('-').reverse().join('.');}
   if(f.typ==='number'){if(!Number.isFinite(Number(value)))throw new Error('Ungültige Zahl.');value=new Intl.NumberFormat('de-DE').format(Number(value));}
  } else throw new Error('Unbekannter Platzhalter: '+key);
  if(value===null||value===undefined||value===''||typeof value==='object')throw new Error('Fehlender oder ungültiger Exportwert: '+key);
  return html?escapeHtml(value):String(value);
 });
}
export function validateRequest(body,keys) {
 if(!body||typeof body!=='object'||body.export_key!=='zaehler_eichfaelligkeit'||!body.parameters||Array.isArray(body.parameters)||typeof body.parameters!=='object')throw new Error('Serienbrief-Export ungültig.');
 if(!Array.isArray(body.row_keys)||body.row_keys.length<1||body.row_keys.length>1000||new Set(body.row_keys).size!==body.row_keys.length||body.row_keys.some(k=>typeof k!=='string'||!/^[0-9a-f]{64}$/.test(k)))throw new Error('Empfängerauswahl ungültig.');
 const v=body.vorlage;if(!v||v.anredeModus!=='briefanrede'||typeof v.betreff!=='string'||!v.betreff.trim()||v.betreff.length>500||typeof v.htmlInhalt!=='string'||v.htmlInhalt.length>30000||!Array.isArray(v.freieFelder)||v.freieFelder.length>100||!body.werte||typeof body.werte!=='object'||Array.isArray(body.werte))throw new Error('Briefvorlage ungültig.');
 const free=new Map();for(const f of v.freieFelder){if(!f||!keyPattern.test(f.schluessel)||keys.includes(f.schluessel)||free.has(f.schluessel)||!['text','number','date'].includes(f.typ)||typeof f.pflicht!=='boolean')throw new Error('Freifelddefinition ungültig.');free.set(f.schluessel,f);}
 for(const [k,val] of Object.entries(body.werte))if(!free.has(k)||typeof val!=='string'||val.length>5000)throw new Error('Freifeldwert ungültig.');
 for(const [k,f] of free)if(f.pflicht&&!text(body.werte[k]))throw new Error('Pflichtfeld fehlt: '+k);
 return free;
}
function entityDecode(s){return s.replace(/&(#x[0-9a-f]+|#\d+|amp|lt|gt|quot|apos|nbsp);/gi,(all,key)=>{if(key[0]==='#'){const n=key[1].toLowerCase()==='x'?parseInt(key.slice(2),16):parseInt(key.slice(1),10);if(!Number.isInteger(n)||n<32||n>0x10ffff||n>=0xd800&&n<=0xdfff)throw new Error('Ungültiges Textzeichen.');return String.fromCodePoint(n);}return ({amp:'&',lt:'<',gt:'>',quot:'"',apos:"'",nbsp:' '})[key.toLowerCase()]??all;});}
// Tokenizer deliberately accepts only the rich-text subset offered in the serial editor.
export function parseLetterHtml(html) {
 const lines=[[]], stack=[], lists=[];let style={bold:false,italic:false,underline:false,strike:false};
 const current=()=>lines.at(-1), newline=(force=false)=>{if(force||current().length)lines.push([]);};
 const add=s=>{if(s)current().push({text:s,...style});};
 const update=()=>{style={bold:stack.some(x=>x==='b'||x==='strong'),italic:stack.some(x=>x==='i'||x==='em'),underline:stack.includes('u'),strike:stack.some(x=>x==='s'||x==='strike')};};
 const parts=html.match(/<[^>]*>|[^<]+|</g)??[];
 for(const part of parts){if(part[0]!=='<'){add(entityDecode(part).replace(/[\r\n\t ]+/g,' '));continue;}
  const match=/^<\s*(\/?)\s*([a-z][a-z0-9]*)\s*\/?\s*>$/i.exec(part);if(!match)throw new Error('Nicht unterstützte HTML-Formatierung im Brieftext.');
  const [,closing,tagRaw]=match,tag=tagRaw.toLowerCase();if(!['p','div','br','strong','b','em','i','u','s','strike','ul','ol','li'].includes(tag))throw new Error('Nicht unterstützte Brieftext-Formatierung: '+tag);
  if(tag==='br'){newline(true);continue;}
  if(tag==='p'||tag==='div'){newline(closing==='/'&&current().length===0);continue;}
  if(tag==='ul'||tag==='ol'){newline();if(closing)lists.pop();else lists.push({tag,count:0});continue;}
  if(tag==='li'){newline();if(!closing){const l=lists.at(-1);add(l?.tag==='ol'?`${++l.count}. `:'• ');}continue;}
  if(closing){const i=stack.lastIndexOf(tag);if(i<0)throw new Error('Ungültige Textformatierung.');stack.splice(i,1);}else stack.push(tag);update();
 }
 while(lines.length&&lines.at(-1).length===0)lines.pop();if(!lines.some(line=>line.some(x=>x.text.trim())))throw new Error('Brieftext ist leer.');return lines;
}
export function wrapRuns(paragraphs,maxWidth,measure) {
 const out=[];for(const p of paragraphs){let line=[],width=0;const flush=()=>{out.push(line);line=[];width=0;};for(const run of p){for(const token of run.text.match(/\s+|\S+/g)??[]){let w=measure(token,run);if(/^\s+$/.test(token)&&!line.length)continue;if(width+w>maxWidth&&line.length)flush();if(/^\s+$/.test(token)&&!line.length)continue;if(w<=maxWidth){line.push({...run,text:token,width:w});width+=w;continue;}for(const ch of token){w=measure(ch,run);if(w>maxWidth)throw new Error('Textzeichen passt nicht ins Feld.');if(width+w>maxWidth&&line.length)flush();line.push({...run,text:ch,width:w});width+=w;}}}flush();}return out;
}
export const canMail=(email,info,billing)=>/^[^\s@,;<>"\\]+@(?:[A-Za-z0-9-]+\.)+[A-Za-z0-9-]+$/.test(text(email))&&(info===true||billing===true);
