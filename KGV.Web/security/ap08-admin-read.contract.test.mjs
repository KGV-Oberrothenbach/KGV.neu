import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync,readdirSync} from 'node:fs';
const read = p => readFileSync(new URL('../../'+p,import.meta.url),'utf8');
test('AP08-R4: admin default adds only eight named read rights',()=>{
  const dir=new URL('../../supabase/migrations/',import.meta.url);
  const files=readdirSync(dir).filter(x=>x.endsWith('_ap08_admin_standard_read_rights.sql'));
  assert.equal(files.length,1);
  const sql=readFileSync(new URL(files[0],dir),'utf8');
  const insert=sql.split('INSERT INTO public.zusatzrolle_fachrecht')[1];
  assert.match(insert,/WHERE aktiv AND operation = 'lesen'/);
  const codes=[...insert.matchAll(/'([a-z_]+\.lesen)'/g)].map(m=>m[1]);
  assert.deepEqual(codes,['arbeitsstunden.lesen','auswertung.lesen','dokument.lesen','finanzen.lesen','mitglied.lesen','parzelle.lesen','vorgang.lesen','zaehler.lesen']);
  assert.doesNotMatch(insert,/\.verwalten|\.bearbeiten|\.ausfuehren|\.versenden/);
});
test('MAUI read navigation does not authorize actions',()=>{
  const shell=read('KGV.Maui/AdminShell.cs');
  assert.match(shell,/CommunicationNavigation\.CreateGroup/); assert.match(shell,/HasCommunicationArea\(entry.Area\)/);
  const p=read('KGV.Maui/Pages/KommunikationPage.cs');
  assert.match(p,/HasCommunicationArea\(FixedArea\) != true/);
  assert.match(p,/if \(!CanManage \|\| FixedArea != CommunicationArea.Signatures\)/);
  assert.match(p,/if \(!CanManage \|\| !item.IsUnassigned\) return;/);
  assert.match(p,/CanClaim => CanManage && IsUnassigned/);
  assert.match(p,/CanDiscard => CanManage && IsMine/);
  assert.match(p,/CanPrint => _userContext.CurrentUserContext\?\.HasFachrecht\(FachrechteV2.DruckVerwalten\)/);
});
test('Web read navigation does not authorize mutation',()=>{
  const app=read('KGV.Web/app/page.tsx');
  assert.match(app,/canAccessCommunication = communicationAreas\.some/);
  assert.equal([...app.matchAll(/canManage=\{hasRight\("vorgang.bearbeiten"\)\} canPrint=\{hasRight\("druck.verwalten"\)\}/g)].length,7);
  const p=read('KGV.Web/features/communication/CommunicationCenter.tsx');
  for(const name of ['claim','release']) assert.ok(p.includes(`async function ${name}(item: CommunicationItem) { if (!canManage) return;`));
  assert.match(p,/if \(!canManage\) return;\s*if \(\(!isPreparedContract/);
  assert.match(p,/if \(!canPrint\) return;/);
  assert.match(p,/!canManage \? "–" : isPreparedContract/);
  const board=read('KGV.Web/features/communication/MembershipBoardReviewList.tsx');
  assert.match(board,/votesReviewId === selected.bearbeitung_id && currentMemberId !== null && votes.some/);
  assert.match(board,/if \(!selected \|\| !canVote\) return;/);
  const dispatch=read('KGV.Web/features/communication/ContractDispatchPanel.tsx');
  // R05: a right from an outdated member/session/snapshot must not authorize any mutation.
  assert.match(dispatch,/const current = isCurrent\(view\) \? view : null/);
  assert.match(dispatch,/scope\.club === club && scope\.session === session/);
  assert.match(dispatch,/scope\.communicationId === communicationId && scope\.requestedId === requestedId && scope\.revision === revision/);
  assert.match(dispatch,/\[allowed, items\] = await Promise\.all\(\[canDispatchContracts\(club, session\)/);
  assert.match(dispatch,/if \(active\) setView\(\{ \.\.\.scope, allowed,/);
  assert.match(dispatch,/async function prepare\(\)\s*\{\s*if \(!current\?\.allowed\) return;/);
  assert.match(dispatch,/async function send\(\)\s*\{\s*if \(!current\?\.allowed \|\| !selected \|\| !display\?\.canSend\) return;/);
  assert.match(dispatch,/async function redispatch\(\)\s*\{\s*if \(!current\?\.allowed \|\| !selected \|\| !display\?\.canRedispatch \|\| !window\.confirm\(/);
});
