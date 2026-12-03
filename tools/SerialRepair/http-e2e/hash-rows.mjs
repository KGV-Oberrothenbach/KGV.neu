import { rowHash, selectedRow } from './serial-letter-core.mjs';
let input='';
for await (const chunk of process.stdin) input+=chunk;
const all=JSON.parse(input);
if(!Array.isArray(all))throw new Error('Export array required');
const rows=all.filter(r=>[990003301,990003302].includes(r?.mitglied_id));
const expected = new Map([[990003301,'FR213-SB-DRUCK'],[990003302,'FR213-SB-MAIL']]);
const keys=['parzelle','vorname','nachname','medium','zaehlernummer','eichdatum','eichfaellig_am','faelligkeitsstatus'];
const def={serienbrief_mitglied_id_feld:'mitglied_id',serienbrief_parzelle_id_feld:'parzelle_id'};
if(!Array.isArray(rows)||rows.length!==2)throw new Error('Exactly two fixture rows required');
const seen=new Set(),result=[];
for(const r of rows){
  const id=r.mitglied_id;
  if(!expected.has(id)||seen.has(id)||r.parzelle_id!==id||r.zaehler_id!==id||r.zaehlernummer!==expected.get(id)||r.serienbrief_empfaenger_status!=='legacy_eindeutig'||r.nachname!=='FR213-SB-E2E')throw new Error('Fixture mismatch');
  seen.add(id);
  result.push({memberId:id,rowKey:await rowHash(selectedRow(r,def,keys))});
}
result.sort((a,b)=>a.memberId-b.memberId);
process.stdout.write(JSON.stringify(result));
