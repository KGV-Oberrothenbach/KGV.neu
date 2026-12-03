import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {test} from 'node:test';
const read=p=>readFileSync(new URL('../../'+p,import.meta.url),'utf8');
test('serial run writes are reserved to the authenticated service and scoped by actor, export and session',()=>{
 const s=read('supabase/migrations/20261203171000_serial_letter_workflow.sql');
 assert.match(s,/ENABLE ROW LEVEL SECURITY/);assert.match(s,/REVOKE ALL ON public\.fr213_serial_run,public\.fr213_serial_letter FROM PUBLIC,anon,authenticated,service_role/);
 assert.match(s,/fr212_actor_session_valid/);assert.match(s,/fr211_assert_export_source_read/);assert.match(s,/r\.actor IS DISTINCT FROM p_actor/);assert.match(s,/UNIQUE\(run_id,row_key\)/);assert.match(s,/drive_file_id text UNIQUE/);
 assert.match(s,/p_verified_hash/);assert.match(s,/fr209_mail_reservation/);
});
test('preview is read-only and the existing Drive and SMTP flows are reused',()=>{
 const s=read('supabase/functions/kgv-upload-document/serial-letter.ts');
 assert.ok(s.indexOf("if(action==='serienbrief_preview')return pdfReply(bytes)")<s.indexOf("'fr213_reserve_serial_file'"));
 assert.match(s,/rpc\(auth\.supabaseUser,'rpc_execute_export'/);assert.match(s,/verifyDrive\(drive,reserved\.drive_file_id,hash\)/);
 const upload=read('supabase/functions/kgv-upload-document/index.ts');assert.match(upload,/handleSerialLetter/);assert.match(upload,/uploadFileToDrive\(/);
 const send=read('supabase/functions/kgv-send-contract-documents/index.ts');assert.match(send,/fr213_claim_serial_mail/);assert.match(send,/fr213_reserve_serial_mail/);assert.match(send,/fr209_reserve_contract_mail/);
});
test('print completion is an independently scoped idempotent server operation',()=>{
 const s=read('supabase/migrations/20261203164735_independent_print_completion.sql');assert.match(s,/fr212_actor_session_valid/);assert.match(s,/druck\.verwalten/);assert.doesNotMatch(s,/ap02_has_effective_right\('vorgang\.bearbeiten'\)/);assert.match(s,/gedruckt_von=auth\.uid\(\)/);assert.match(s,/FOR UPDATE/);
 const web=read('KGV.Web/repositories/communication/communication-repository.ts');assert.match(web,/"fr213_complete_print"/);assert.doesNotMatch(web,/gedruckt_am: new Date/);
 assert.match(read('KGV.Infrastructure/Services/PreparedContractRepository.cs'),/rpc\/fr213_complete_print/);
});
