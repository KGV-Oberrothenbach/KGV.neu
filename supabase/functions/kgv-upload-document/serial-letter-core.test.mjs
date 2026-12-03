import assert from 'node:assert/strict';
import {test} from 'node:test';
import {canonical,rowHash,selectedRow,resolveLetter,parseLetterHtml,wrapRuns,canMail,validateRequest} from './serial-letter-core.mjs';
const row={mitgliedId:7,parzelleId:3,empfaengerStatus:'legacy_eindeutig',werte:{zaehler:'X-7',frist:12}};
test('canonical row hash ignores key order but not recipient or field values',async()=>{
 assert.equal(await rowHash(row),await rowHash({werte:{frist:12,zaehler:'X-7'},parzelleId:3,mitgliedId:7,empfaengerStatus:'legacy_eindeutig'}));
 assert.notEqual(await rowHash(row),await rowHash({...row,mitgliedId:8}));
 assert.notEqual(await rowHash(row),await rowHash({...row,werte:{...row.werte,frist:13}}));
 assert.equal(canonical({z:1,a:2}),' {"a":2,"z":1}'.trim());
});
test('export rows require exact approved recipient metadata and approved fields',()=>{
 const raw={mitglied_id:7,parzelle_id:3,serienbrief_empfaenger_status:'legacy_eindeutig',zaehler:'X-7',frist:12,email:'never-export'};
 const def={serienbrief_mitglied_id_feld:'mitglied_id',serienbrief_parzelle_id_feld:'parzelle_id'};
 assert.deepEqual(selectedRow(raw,def,['zaehler','frist']),row);
 assert.equal(selectedRow({...raw,serienbrief_empfaenger_status:'mehrdeutig'},def,['zaehler']),null);
 assert.throws(()=>selectedRow({...raw,mitglied_id:null},def,['zaehler']));
 assert.throws(()=>selectedRow(raw,def,['not_returned']));
});
test('placeholder data is escaped and free fields are formatted, unknowns fail closed',()=>{
 const free=new Map([['datum',{typ:'date',pflicht:true}],['preis',{typ:'number',pflicht:false}]]);
 assert.equal(resolveLetter('{{datum}}: {{preis}}',row,free,{datum:'2026-12-03',preis:'1234.5'}),'03.12.2026: 1.234,5');
 assert.equal(resolveLetter('{{zaehler}}',{...row,werte:{zaehler:'<script>'}},free,{},true),'&lt;script&gt;');
 assert.throws(()=>resolveLetter('{{not_allowed}}',row,free,{}));
 assert.throws(()=>resolveLetter('{{datum}}',row,free,{datum:'2026-02-31'}));
});
test('rich text is parsed into styled runs and list markers, never executable HTML',()=>{
 const lines=parseLetterHtml('<p>Hallo <strong>Fett</strong> <em>Kursiv</em><u>Unter</u></p><ol><li>Erste</li><li>Zweite</li></ol>');
 assert.ok(lines.flat().some(r=>r.bold&&r.text==='Fett'));
 assert.ok(lines.flat().some(r=>r.italic&&r.text==='Kursiv'));
 assert.ok(lines.flat().some(r=>r.underline&&r.text==='Unter'));
 assert.ok(lines.flat().some(r=>r.text==='2. '));
 assert.throws(()=>parseLetterHtml('<script>alert(1)</script>'));
 assert.throws(()=>parseLetterHtml('<img src=x onerror=alert(1)>'));
 assert.throws(()=>parseLetterHtml('<p>&nbsp;</p>'));
});
test('long words are wrapped without dropping characters',()=>{
 const text='abcdefghijklmno';const result=wrapRuns([[{text,bold:true}]],5,s=>s.length);
 assert.equal(result.flat().map(x=>x.text).join(''),text);
 assert.ok(result.every(l=>l.reduce((sum,r)=>sum+r.width,0)<=5));
});
test('mail routing requires an address and explicit consent',()=>{
 assert.equal(canMail('member@example.com',true,false),true);
 assert.equal(canMail('member@example.com',false,true),true);
 assert.equal(canMail('member@example.com',false,false),false);
 assert.equal(canMail('a@b.example\nother@example.com',true,true),false);
 assert.equal(canMail('',true,true),false);
});
test('request validates single canonical selection and safe field names',async()=>{
 const request={export_key:'zaehler_eichfaelligkeit',parameters:{},row_keys:[await rowHash(row)],vorlage:{anredeModus:'briefanrede',betreff:'Betreff',htmlInhalt:'<p>Text</p>',freieFelder:[]},werte:{}};
 assert.equal(validateRequest(request,['zaehler']).size,0);
 assert.throws(()=>validateRequest({...request,row_keys:[...request.row_keys,...request.row_keys]},['zaehler']));
 assert.throws(()=>validateRequest({...request,export_key:'anything'},['zaehler']));
 assert.throws(()=>validateRequest({...request,vorlage:{...request.vorlage,freieFelder:[{schluessel:'zaehler',typ:'text',pflicht:false}]}},['zaehler']));
});
