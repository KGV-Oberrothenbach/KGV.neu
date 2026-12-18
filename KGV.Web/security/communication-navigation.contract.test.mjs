import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {parseCommunicationAreas,communicationMenuKeys} from '../services/communication/communication-navigation.ts';
const read = p => readFileSync(new URL('../../'+p,import.meta.url),'utf8');
test('specific areas are mapped without expanding a right into the entire group',()=>{
  assert.deepEqual(communicationMenuKeys(parseCommunicationAreas([])),[]);
  assert.deepEqual(communicationMenuKeys(parseCommunicationAreas(['print'])),['printOutput']);
  assert.deepEqual(communicationMenuKeys(parseCommunicationAreas(['sent','mail'])),['mailOutbox','sent']);
  assert.deepEqual(communicationMenuKeys(parseCommunicationAreas(['board'])),['board']);
  assert.deepEqual(communicationMenuKeys(parseCommunicationAreas(['signature','documents','mail','sent','print','history'])),['signatures','documents','mailOutbox','sent','printOutput','history']);
  for(const raw of [null,{},['admin'],['print','print'],[false]]) assert.throws(()=>parseCommunicationAreas(raw));
});
test('Web area snapshot drives routing and revocation without legacy fallback',()=>{
  const auth=read('KGV.Web/features/auth/AuthProvider.tsx');const page=read('KGV.Web/app/page.tsx');const nav=read('KGV.Web/services/workspace/navigation-service.ts');
  assert.match(auth,/loadMyCommunicationAreas/);assert.match(auth,/setCommunicationAreas\(\[\]\)/);assert.match(auth,/setCommunicationAreas\(areas\)/);
  assert.match(nav,/communicationMenuKeys\(capabilities\.communicationAreas\)/);
  assert.match(nav,/group\.items\.length > 0/);
  for(const [id,area] of Object.entries({signaturen:'signature',dokumente:'documents',vorstand:'board',mailausgang:'mail',versendet:'sent',druckausgabe:'print',verlauf:'history'}))
    assert.ok(page.includes(`effectiveActiveId === "${id}" && communicationAreas.includes("${area}")`));
  assert.match(page,/allowedNavigationIds\.has\(activeId\)/);
  assert.match(page,/canManage=\{hasRight\("vorgang.bearbeiten"\)\}/);
});
test('Both MAUI shells use same scoped route set; read does not grant writes',()=>{
  for(const name of ['AdminShell','UserShell']) assert.match(read(`KGV.Maui/${name}.cs`),/CommunicationNavigation\.CreateGroup/);
  const map=read('KGV.Maui/CommunicationNavigation.cs');assert.match(map,/HasCommunicationArea\(entry.Area\)/);assert.match(map,/allowed\.Length == 0/);
  const page=read('KGV.Maui/Pages/KommunikationPage.cs');assert.match(page,/HasCommunicationArea\(FixedArea\)/);assert.match(page,/CanManageCommunicationWorkflows/);assert.match(page,/FachrechteV2.DruckVerwalten/);
  assert.match(read('KGV.Maui/App.xaml.cs'),/HasSameCommunicationAreas/);
});
test('native MAUI flyout exposes every authorized communication route directly',()=>{
  const map=read('KGV.Maui/CommunicationNavigation.cs');
  assert.match(map,/var group = new FlyoutItem\s*\{[^}]*FlyoutDisplayOptions\s*=\s*FlyoutDisplayOptions\.AsMultipleItems\s*\}/);
  assert.match(map,/foreach \(var entry in allowed\)/);
  assert.match(map,/group\.Items\.Add\(new ShellContent \{ Title = entry\.Title, Route = entry\.Route,/);
  assert.match(map,/\("Vorstand", CommunicationAreaRoutes\.Board, CommunicationArea\.Board\)/);
  assert.match(map,/\("Druckausgabe", CommunicationAreaRoutes\.Print, CommunicationArea\.Print\)/);
});
test('server gates preserve board object scope and require explicit decision right',()=>{
  const sql=read('supabase/migrations/20261203150309_granular_communication_navigation.sql');
  assert.match(sql,/fr212_actor_session_valid/);assert.match(sql,/darf_mitgliedsaufnahme_lesen\(v.bearbeitung_id\)/);assert.match(sql,/if public.kann_mitgliedsaufnahme_entscheiden\(\) is not true then/);assert.match(sql,/GRANT EXECUTE ON FUNCTION public.fr209_my_communication_areas\(\),public.fr209_list_board_reviews\(bigint\) TO authenticated/);assert.doesNotMatch(sql,/GRANT\s+(SELECT|ALL)\s+ON\s+TABLE/i);
});

test('all 128 communication area combinations preserve exact scope and canonical order', () => {
  const expected = [
    ['signature', 'signatures'], ['documents', 'documents'], ['board', 'board'],
    ['mail', 'mailOutbox'], ['sent', 'sent'], ['print', 'printOutput'], ['history', 'history'],
  ];
  for (let mask = 0; mask < (1 << expected.length); mask++) {
    const allowed = expected.filter((_, index) => (mask & (1 << index)) !== 0);
    const codes = allowed.map(([code]) => code);
    const keys = allowed.map(([, key]) => key);
    const reversed = [...codes].reverse();
    assert.deepEqual(parseCommunicationAreas(reversed), codes, `area mask ${mask}`);
    assert.deepEqual(communicationMenuKeys(reversed), keys, `menu mask ${mask}`);
    for (const code of codes) {
      const remaining = reversed.filter(value => value !== code);
      assert.deepEqual(
        communicationMenuKeys(parseCommunicationAreas(remaining)),
        allowed.filter(([value]) => value !== code).map(([, key]) => key),
        `revocation mask ${mask}, ${code}`,
      );
    }
  }
});

test('malformed area snapshots never grant even the otherwise valid areas', () => {
  for (const raw of [
    undefined, 'print', { 0: 'print', length: 1 }, ['Print'], ['print '],
    ['print', null], ['print', undefined], ['print', 0], ['print', {}],
    ['signature', 'print', 'signature'], new Array(1), ['print', , 'sent'],
  ]) {
    assert.throws(() => parseCommunicationAreas(raw), /Ungültige Vorgangsberechtigungen/);
  }
});
