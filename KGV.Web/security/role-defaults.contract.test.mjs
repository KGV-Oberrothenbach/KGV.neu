import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
const src = p => readFileSync(new URL(p,import.meta.url),'utf8');
test('role matrix is routed through named effective rights and guarded RPCs',()=>{
 const page=src('../app/page.tsx');const nav=src('../services/workspace/navigation-service.ts');const matrix=src('../features/user-access/Rollenstandardrechte.tsx');
 assert.match(page,/canReadRoleDefaults: hasRight\("berechtigungen\.lesen"\)/);
 assert.match(page,/effectiveActiveId === "rollenstandardrechte" && hasRight\("berechtigungen\.lesen"\)/);
 assert.match(nav,/capabilities\.canReadRoleDefaults/);
 assert.match(nav,/group\.items\.length > 0/);
 assert.match(matrix,/raw\.length !== 385/);
 assert.match(matrix,/ap02_list_role_defaults/);
 assert.match(matrix,/ap02_set_role_defaults/);
 assert.match(matrix,/erwartet: cell\.erlaubt/);
 assert.match(matrix,/!canManageRights \|\| !cell\.editierbar/);
});
test('both clients use the atomic reset and refresh rights',()=>{
 for(const p of ['../features/user-access/FachrechteV2Administration.tsx','../../KGV.Maui/Pages/FachrechteV2AdministrationPage.cs']){
  const code=src(p);assert.match(code,/ap02_reset_to_role_standard/);assert.match(code,/Auf Rollenstandard zurücksetzen/);assert.match(code,/ap02_assign_main_role/);
 }
 assert.match(src('../features/auth/AuthProvider.tsx'),/kgv-fachrechte-changed/);
 assert.match(src('../../KGV.Maui/App.xaml.cs'),/RefreshFachrechteAfterAdministrationAsync/);
 const shell=src('../../KGV.Maui/AdminShell.cs');assert.match(shell,/visibleEntries\.Length == 0/);assert.match(shell,/CanReadRoleManagement\(managementContext\)/);assert.match(shell,/role_defaults/);
});
test('existing role mapping tables remain the only default store, system rights locked and audit required',()=>{
 const sql=src('../../supabase/migrations/20261203081013_role_defaults_and_audited_reset.sql');
 assert.match(sql,/fr212_actor_session_valid/);assert.match(sql,/p_erwartet/);assert.match(sql,/berechtigungs_audit/);assert.match(sql,/v_protected AND zusatzrolle_code='admin'/);assert.match(sql,/DELETE FROM public\.app_user_fachrecht_override/);assert.match(sql,/Geschuetztes Systemrecht/);assert.doesNotMatch(sql,/CREATE TABLE/i);
});

test('role defaults are drafted locally and saved once through an atomic audited RPC',()=>{
 const web=src('../features/user-access/Rollenstandardrechte.tsx');
 const maui=src('../../KGV.Maui/Pages/RollenstandardrechtePage.cs');
 const sql=src('../../supabase/migrations/20261224121000_role_defaults_batch_save.sql');
 for(const code of [web,maui]){
  assert.match(code,/Alle Änderungen speichern/);
  assert.match(code,/Begründung für alle Änderungen/);
  assert.match(code,/ap02_set_role_defaults/);
  assert.doesNotMatch(code,/"ap02_set_role_default"/);
 }
 assert.match(web,/setPending/);
 assert.match(maui,/_pending\.Remove/);
 assert.match(sql,/SECURITY INVOKER/);
 assert.match(sql,/ap02_can_manage_rights/);
 assert.match(sql,/jsonb_to_recordset/);
 assert.match(sql,/Doppelte Matrixzelle/);
 assert.match(sql,/ap02_set_role_default\(v_change/);
 assert.match(sql,/ORDER BY rollentyp,rollencode,fachrecht/);
 assert.doesNotMatch(sql,/EXCEPTION WHEN/i);
});
