import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { edgeHarness, loadSerial } from './edge-test-runtime.mjs';
const read = p => readFileSync(new URL('../' + p, import.meta.url), 'utf8');
const md5 = value => createHash('md5').update(value, 'utf8').digest('hex');
const lf = value => value.replace(/\r\n/g, '\n');

test('Navigation precondition accepts only equivalent LF/CRLF decision bodies', () => {
  const original = lf(read('migrations/20261128225417_ap08_membership_v6_decision_documents.sql'));
  const body = original.match(/create or replace function public\.entscheide_mitgliedsaufnahme\([\s\S]*?as \$\$([\s\S]*?)\$\$;/i)?.[1];
  assert.ok(body);
  const expected = '2850528e53db04aee2006c58cc784629';
  assert.equal(md5(body), expected);
  const crlf = body.replace(/\n/g, '\r\n');
  assert.equal(md5(crlf), '1dbe32909ed221c94e4e19972c28c9d7');
  assert.equal(md5(lf(crlf)), expected);
  assert.notEqual(md5(lf(body + '\n-- changed function body')), expected);
  const migration = lf(read('migrations/20261203150309_granular_communication_navigation.sql'));
  assert.ok(migration.includes(expected));
  assert.ok(migration.includes('md5(replace(prosrc,chr(13)||chr(10),chr(10)))'));
  assert.ok(migration.includes('IS DISTINCT FROM x.body_hash'));
  assert.ok(migration.includes('NAVIGATION_ANCHOR'));
  assert.ok(migration.includes('NAVIGATION_POLICY_PRECONDITION'));
});

test('Actual serial module is loaded and rejects an invalid session before RPC or Drive', async () => {
  const { handleSerialLetter } = loadSerial();
  assert.equal(typeof handleSerialLetter, 'function');
  const auth = { userId: '11111111-1111-4111-8111-111111111111' };
  const denied = await handleSerialLetter(auth, 'Bearer invalid', { action: 'serienbrief_preview' }, {});
  assert.equal(denied.status, 403);
  assert.match((await denied.json()).message, /Sitzung/);
});

test('Serial action routed through the real upload edge rejects invalid token before side effects', async () => {
  const h = edgeHarness({ invalidToken: true });
  const response = await h.request(new Request('https://synthetic.supabase.invalid/functions/v1/kgv-upload-document', {
    method: 'POST', headers: { authorization: 'Bearer invalid', 'content-type': 'application/json' },
    body: JSON.stringify({ action: 'serienbrief_preview' }),
  }));
  assert.equal(response.status, 401);
  assert.equal(h.calls.rpc.length, 0);
  assert.equal(h.calls.driveAttempts.length, 0);
  assert.equal(h.calls.uploads.length, 0);
});
