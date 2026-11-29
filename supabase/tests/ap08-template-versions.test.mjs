import assert from 'node:assert/strict';
import test from 'node:test';
import {readFile,writeFile,mkdir} from 'node:fs/promises';
import {createHash} from 'node:crypto';
import * as pdfLib from 'pdf-lib';
import {drawPdfTemplate,loadPublishedPdfTemplate} from '../functions/kgv-generate-contract/pdf-rendering-core.mjs';
import {buildLeaseV10Fields} from '../functions/kgv-generate-contract/pachtvertrag-v10-fields.mjs';
import {buildLeaseEvidenceFields} from '../functions/kgv-generate-contract/lease-evidence-fields.mjs';
const sha=b=>createHash('sha256').update(b).digest('hex');
const files=async(key,ver)=>{const dir=new URL(`../../KGV.Core/Templates/${key}/${ver}/`,import.meta.url);return Promise.all(['template.pdf','field-spec.json'].map(n=>readFile(new URL(n,dir))));};
const png='data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAPAAAABQCAYAAAAnSfh8AAAEsUlEQVR4nO2d25HbMAwA40x6cCNu7aq41q6Rq8L58GjG1ugBggABULtf+bBeFJYgSCp3ez6ffwCgJn+jbwAA9CAwQGEQGKAwCAxQGAQGKAwCAxQGgQEKg8AAhUFggMIgMEBhEBigMAgMUJj0At8fX8/744svLgA2uGX+GmlP3N+f79voewHISPoMDAD7pBWY7AtwTkqBqXkBZKQTGHkB5KQT+AiGzwCfpBKY7JsP3klu/kXfwAKBko/lnazfDSOhPKTKwEcQNGOhQ61BCoEJljrQkeYiXGDkzQfvpA7hAkug1x8H8tYiVOCtYEHWOJC3HmEC78kbEUQErgw613yECNwijHfQ7C2VXI2rP39V0tTAEb37Omiv+u3xFZ95FoYLfFT3jgwkvnZ6QTvUZqjArYJ6BREZ58WRvOy+qkH4VsqRgXEmLkFKG1RjWAY+WzLyzopk3U9YwpuDIQJr5LEMJsn1rxS8dGbz4C5w9CQJ8n4ieR/Uv3UIWUZaB4RXRiDTyEDQurgKrK2zLAJKKu+VgnfWuvfKm3HcBI5szFkDtYcZg3tr483VNuMMXUbaksi6sVv2WF9F6pZ5iOz1796zbIm8/DvbM1jiInCPLD2NnekDiSxETyJa0fMOl2OrPbMEc4EzfU109MJmfJlSKj176yrC0e9nzMqmAreKZCH72TVHDp3vj6/nkvEzBEjlskG7a65V5irtsYd7DdzSQK2NmSVA3+/jfUY0Mjg0nWN0/Wu9Zi/5SKZ6VjYTeLRMkut539NZwEVJXK3u9d5sM3NWNhHYorfvPTbTRxHr32a4t4xBGbFLriUrZ2yzNW5D6NaHl/5eKq+X5Ecvfm/GOzogsgVihq/CJFm5wvC6+w98a0XR1FuR8p6Jq/2tJT3P7V3/VtiTXuEe13RlYO0w2GrIPaIxNTIerT17DamzrnVXkiJLVm6JEfMhtOahzo5pkddK9N5h3lGtZS1xxrq3krhbjK6VtR2wWuBRGTHD7HbPtY/qYs/nyDT7/U5mabfwXorqHampamDLWmvvWE1Wsb4vzXlaz+9x3t4gsgrCnnNmpvd5Lb+Ua87A1rWWp7wSRs2IesxQR9e9VxN3QZuVPdrLpAb2rue059fU1r3XPLsfq8mtyLo3wzJQBjR7sCXnaqFJ4F65JDuXNOdvPS5qmWc5f6/EEfJeNdtKacmy62N6EAvsMVw768FGrkWODD6PGWrt/Z/Vv4jbhiQrW7ZX1xDa6ka8J8WyDvk0M9SRs/8jrjsT7x21V1uJBPaY6bQ8d+s1ra/TQ4vEIyatKrRZNTzb7FRgr6DZC9zemvqoxtRcYwSSGerozRrZ2gxeHK4DWwaN9ZBM07FkD8LWZ/Lc3211DfCluQbOIG8rVYJQMnp4/633vXieH2zYFXjkFkaPnT+a82ZAsxzRc60Kn8zBPrsCjwikLB1CRkbWvTO011UR7YXumQa3DsJqE1S9eH+nC7UR1cAVevxZA3vJxLM+H/TR/T9ySLCus6jbAF4M+euEi2SWsv3+fN+QF67OkAwMAD6E/H1gALABgQEKg8AAhUFggMIgMEBhEBigMAgMUBgEBigMAgMUBoEBCoPAAIVBYIDC/AcySwVf5XqWoQAAAABJRU5ErkJggg==';
async function render(key,ver,values,role,output){
 const [pdf,spec]=await files(key,ver);const fields=JSON.parse(spec).fields;const version=`${key}-field-spec/${ver}`;
 const catalog={content_type:'application/pdf',field_spec_version:version,renderer_version:'top-left/v1',storage_bucket:'test-fixture',storage_path:'pdf',field_spec_path:'spec',checksum:sha(pdf),field_spec_checksum:sha(spec)};
 const descriptor={templateKey:key,expectedFieldSpecVersions:[version],expectedRendererVersion:'top-left/v1',requiredFieldsByVersion:{[version]:fields.map(f=>f.name)},displayName:key};
 const asset=await loadPublishedPdfTemplate({loadActiveCatalog:async()=>catalog,download:async(_,p)=>p==='pdf'?pdf:spec},descriptor);
 const doc=await pdfLib.PDFDocument.load(pdf);for(const field of fields){const p=doc.getPage(field.page-1),r=field.rect;assert.ok(r.x>=0&&r.y>=0&&r.x+r.w<=p.getWidth()+.02&&r.y+r.h<=p.getHeight()+.02,field.name);}
 const signatures=Object.fromEntries(fields.filter(f=>f.type==='signature'&&(role!=='none'||f.name!=='unterschrift_paechter_2')).map(f=>[f.name,png]));
 const out=await drawPdfTemplate(pdfLib,asset.pdfBytes,asset.fields,values,signatures,role);assert.equal((await pdfLib.PDFDocument.load(out)).getPageCount(),doc.getPageCount());
 if(process.env.AP08_PDF_OUT){await mkdir(process.env.AP08_PDF_OUT,{recursive:true});await writeFile(`${process.env.AP08_PDF_OUT}/${output}.pdf`,out);}
 assert.ok(out.length>10000);
}
const lease={vertragsnummer:'Vertrags-Nr. 20000',verein_name:'KGV Musterverein e.V.',vereinsregister:'12345',paechter_name:'Mika Beispiel',mitgliedsnummer:'12345',paechter_geburtsdatum:'01.01.2012',zweite_partei_name:'Eva Beispiel',zweite_partei_mitgliedsnummer:'',zweite_partei_geburtsdatum:'01.01.1980',parzelle_nr:'42',lage_anlage:'Musteranlage',vertragsbeginn:'01.04.2026',uebergabe_datum:'01.04.2026',faelligkeit:'31.03.2026',ort_datum:'Zwickau, 27.11.2026',vereinsunterzeichner_1:'Beispiel A\nVorsitz',vereinsunterzeichner_2:'Beispiel B\nStellvertretung',vereinsangaben_fusszeile:'KGV Musterverein\nMusterweg 1\n08000 Musterstadt\nVR 12345',vorstand_fusszeile:'Beispiel A\nBeispiel B',altvertrag_hinweis:'Dieser Pachtvertrag ersetzt die bisherige Vertragsurkunde vom 01.01.2020. Das bestehende Pachtverhältnis und dessen ursprünglicher Beginn bleiben hiervon unberührt.',weitere_vereinbarungen:'Synthetischer Prüffall – keine realen Verpflichtungen.'};
const leaseParams={area:123.45,rate:.25,annual:30.86,primaryAddress:'Musterweg 1, 08000 Musterstadt',secondaryAddress:'Musterweg 2, 08000 Musterstadt'};
for(const role of ['none','secondary','representative'])test(`v10 actual shared PDF renderer: ${role}`,async()=>{const hasSecondParty=role!=='none';const values={...lease,...buildLeaseV10Fields({...leaseParams,hasSecondParty,isRepresentative:role==='representative'})};if(!hasSecondParty){values.zweite_partei_name='';values.zweite_partei_geburtsdatum='';}else if(role==='secondary')values.zweite_partei_mitgliedsnummer='12346';await render('pachtvertrag','v10',values,role,`PV-v10-${role}`);});
const maintenance={vertragsnummer:'Vertrags-Nr. 90000',mitglied_name:'Mika Beispiel',mitgliedsnummer:'12345',parzelle_nummer:'42',wartungsvertrag_titel:'Synthetischer Wartungsvertrag',wartungsvertrag_bereich:'Gemeinschaftsanlagen',saisonjahr:'2027',wartungsvertrag_beschreibung:'Synthetischer Prüffall: Sichtkontrolle der Gemeinschaftsanlagen. Festgestellte Schäden dokumentieren.\nKeine realen Vertragsverpflichtungen.',arbeitsstundenwirkung:'Keine Befreiung von Pflichtstunden',wartungsvertrag_bemerkung:'Prüfdaten',ort_datum:'Zwickau, 27.11.2026',vereinsunterzeichner_1:'Beispiel A\nVorsitz',vereinsunterzeichner_2:'Beispiel B\nStellvertretung',verlaengerungsentscheidung_datum:'27.11.2026',verlaengerungsmitteilung_erstellt_am:'27.11.2026'};
test('v3 actual shared renderer: maintenance contract',()=>render('wartungsvertrag','v3',maintenance,'none','WV-v3'));
test('v3 actual shared renderer: renewal notice',()=>render('wartungsvertrag-verlaengerung','v3',maintenance,'none','WVV-v3'));

// AP08 proof repair: these cases are new, old renderer evidence is not repeated.
const proof = [
 {dokumenttyp:'kleingartenordnung',fassung:'20.10.2026',gueltig_ab:'2026-10-20',bereitstellungsart:'digital',bereitgestellt_am:'2026-11-27T13:00:00Z',vereinsdokument_fassung_id:7,bereitstellung_id:17},
 {dokumenttyp:'beitragsordnung',fassung:'DEMO 20.10.2026',gueltig_ab:'2026-10-20',bereitstellungsart:'digital',bereitgestellt_am:'2026-11-27T13:00:00Z',vereinsdokument_fassung_id:6,bereitstellung_id:16},
 {dokumenttyp:'arbeitsordnung',fassung:null,gueltig_ab:null,bereitstellungsart:'papier',bereitgestellt_am:'2026-11-27T13:00:00Z',vereinsdokument_fassung_id:null,bereitstellung_id:null}
];
test('v11 authoritative evidence rejects absent, duplicate and incomplete data',()=>{
 const values=buildLeaseEvidenceFields(proof,{required:true});
 assert.equal(values.kgo_fassung,'20.10.2026');
 assert.equal(values.anlage_kleingartenordnung,'true');
 assert.match(values.nachweis_beitragsordnung,/DEMO 20.10.2026\nDigital bereitgestellt: 27.11.2026/);
 assert.match(values.nachweis_arbeitsordnung,/Fassung nicht dokumentiert\nPapier übergeben: 27.11.2026/);
 assert.equal(buildLeaseEvidenceFields(null).anlage_arbeitsordnung,'');
 assert.throws(()=>buildLeaseEvidenceFields(null,{required:true}));
 assert.throws(()=>buildLeaseEvidenceFields([proof[0],proof[0],proof[2]],{required:true}));
 assert.throws(()=>buildLeaseEvidenceFields([{...proof[0],bereitstellung_id:null},...proof.slice(1)],{required:true}));
 assert.throws(()=>buildLeaseEvidenceFields([{...proof[0],bereitgestellt_am:'2026-02-31'},...proof.slice(1)],{required:true}));
 assert.equal(buildLeaseEvidenceFields([{...proof[0],fassung:'Beschluss 7/2026'},...proof.slice(1)],{required:true}).kgo_fassung,'s. Abs. 09');
});
for(const role of ['none','secondary','representative'])test(`v11 actual shared PDF renderer: ${role}`,async()=>{
 const hasSecondParty=role!=='none';
 const values={...lease,...buildLeaseV10Fields({...leaseParams,hasSecondParty,isRepresentative:role==='representative'}),...buildLeaseEvidenceFields(proof,{required:true}),paechter_geburtsdatum:role==='representative'?'01.01.2012':'01.01.1980',vertragsbeginn:'01.01.2020',uebergabe_datum:'01.04.2026'};
 if(!hasSecondParty){values.zweite_partei_name='';values.zweite_partei_geburtsdatum='';}else if(role==='secondary')values.zweite_partei_mitgliedsnummer='12346';
 await render('pachtvertrag','v11',values,role,`PV-v11-${role}`);
});
test('pinned renewal loads only the recorded published version and fails closed',async()=>{
 const [pdf,spec]=await files('wartungsvertrag-verlaengerung','v1');
 const version='wartungsvertrag-verlaengerung-field-spec/v1';
 const catalog={template_key:'wartungsvertrag-verlaengerung',version:'v1',status:'published',aktiv:false,content_type:'application/pdf',field_spec_version:version,renderer_version:'top-left/v1',storage_bucket:'test-fixture',storage_path:'pdf',field_spec_path:'spec',checksum:sha(pdf),field_spec_checksum:sha(spec)};
 const descriptor={templateKey:catalog.template_key,expectedFieldSpecVersions:[version],expectedRendererVersion:'top-left/v1',requiredFieldsByVersion:{[version]:JSON.parse(spec).fields.map(f=>f.name)},displayName:'Verlängerung'};
 let calls=0;
 const store={loadActiveCatalog:async()=>{throw Error('active lookup forbidden for pinned document');},loadPublishedCatalogVersion:async(key,ver)=>{assert.equal(key,catalog.template_key);assert.equal(ver,'v1');calls++;return catalog;},download:async(_,p)=>p==='pdf'?pdf:spec};
 const result=await loadPublishedPdfTemplate(store,descriptor,'v1');assert.equal(result.catalog.version,'v1');assert.equal(calls,1);
 for(const row of [null,{...catalog,version:'v3'},{...catalog,status:'draft'},{...catalog,template_key:'pachtvertrag'}])await assert.rejects(loadPublishedPdfTemplate({...store,loadPublishedCatalogVersion:async()=>row},descriptor,'v1'),/catalog-load/);
});

for (const kind of ["aktiv", "passiv", "nebenmitglied"]) {
  test(`v6 renders the single applicant form for ${kind}`, async () => {
    const [source, specBytes] = await files("mitgliedsantrag", "v6");
    const { fields } = JSON.parse(specBytes);
    const representative = kind === "nebenmitglied";
    const initials = representative ? { unterschrift_zweite_partei_antrag: png, unterschrift_zweite_partei_datenschutz: png } : {};
    const signatureImages = {
      unterschrift_antragsteller_antrag: png,
      unterschrift_antragsteller_datenschutz: png,
      unterschrift_vorstand_1: png,
      unterschrift_vorstand_2: png,
      ...initials,
    };
    const values = {
      antragsnummer: "Antrags-Nr. 10001",
      mitglied_vorname: "Test",
      mitglied_name: "Antrag",
      antrag_aktiv: kind === "aktiv" ? "true" : "",
      antrag_passiv: kind === "passiv" ? "true" : "",
      antrag_nebenmitglied: kind === "nebenmitglied" ? "true" : "",
      bezugsmitglied: representative ? "Test Bezug" : "",
      zweite_partei_name: representative ? "Test Vertretung" : "",
    };
    const output = await drawPdfTemplate(pdfLib, source, fields, values, signatureImages, representative ? "representative" : "none");
    const document = await pdfLib.PDFDocument.load(output);
    assert.equal(document.getPageCount(), 2);
    assert.equal(document.catalog.get(pdfLib.PDFName.of("AcroForm")), undefined);
    assert.equal(Object.entries(values).filter(([key, value]) => key.startsWith("antrag_") && value === "true").length, 1);
    assert.ok(fields.some(field => field.name === "aufnahme_abgelehnt"));
    assert.ok(fields.some(field => field.name === "aufnahme_bestaetigt"));
    assert.ok(Object.keys(values).every(key => !key.startsWith("aufnahme")));
    // Validate the actual generated PDF content, not merely the requested values.
    const contents = document.getPage(0).node.Contents();
    const refs = contents instanceof pdfLib.PDFArray ? contents.asArray() : [contents];
    const operators = refs.map(ref => {
      const stream = document.context.lookup(ref);
      return stream instanceof pdfLib.PDFRawStream
        ? Buffer.from(pdfLib.decodePDFRawStream(stream).decode()).toString("latin1") : "";
    }).join("\n").toUpperCase();
    const hasText = value => operators.includes(Buffer.from(value, "latin1").toString("hex").toUpperCase());
    for (const label of ["Name, Vorname gesetzliche/r Vertreter/in", "Mitgliedsnummer gesetzliche/r Vertreter/in", "Anschrift gesetzliche/r Vertreter/in", "Telefon / E-Mail gesetzliche/r Vertreter/in"]) {
      assert.equal(hasText(label), false, "Legacy layout overlay: " + label);
    }
    if (representative) assert.equal(hasText("Test Vertretung"), true);
    assert.equal(hasText("Antrags-Nr. 10001"), true);
  });
}
