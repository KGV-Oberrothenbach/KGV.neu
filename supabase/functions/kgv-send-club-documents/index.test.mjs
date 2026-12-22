import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";

const source = await readFile(new URL("./index.ts", import.meta.url), "utf8");

test("SMTP test recipient is mandatory on Demo, validated and used only for the technical destination", () => {
  assert.match(source, /const test = String\(Deno\.env\.get\("SMTP_TEST_RECIPIENT"\) \?\? ""\)\.trim\(\)/);
  assert.match(source, /new URL\(url\)\.hostname === "[a-z0-9]+\.supabase\.co" && !test/);
  assert.match(source, /\(test && !address\(test\)\)\) return json\([^;]+503\)/);
  assert.match(source, /const original = String\(member\.email \?\? ""\)\.trim\(\)/);
  assert.match(source, /const recipient = test \|\| original/);
  assert.match(source, /\[DEMO TEST\]/);
  assert.match(source, /DEMO-Testversand; urspr.nglich: " \+ original/);
  assert.match(source, /p_email: original/);
  assert.match(source, /to: \{ name: "", address: recipient \}[\s\S]*attachments/);
  assert.match(source, /mail\.accepted\.some[\s\S]*recipient\.toLowerCase/);
  assert.match(source, /mail\.rejected\.some[\s\S]*recipient\.toLowerCase/);
});

test("Effective club document right and caller-scoped reads guard privileged send and durable reservation", async () => {
  const config = await readFile(new URL("../../config.toml", import.meta.url), "utf8");
  const order = [
    "caller.auth.getUser()",
    'caller.rpc("ap02_has_effective_right"',
    'caller.from("mitglied")',
    'caller.from("vereinsdokument_fassung")',
    "admin = createAdminClient(url)",
    'admin.rpc("fr209_reserve_club_mail"',
    "transport.sendMail(",
    'admin.rpc("create_mitglied_vereinsdokument_bereitstellungen_digital"',
  ].map(value => source.indexOf(value));
  assert.ok(order.every((index, i) => index >= 0 && (i === 0 || index > order[i - 1])));
  assert.match(source, /p_fachrecht: "vereinsunterlagen\.verwalten"/);
  assert.match(source, /permissionError\s*\|\|\s*permitted\s*!==\s*true/);
  assert.match(source, /memberError \|\| !member/);
  assert.match(source, /versions\.length !== ids\.length/);
  assert.match(source, /if \(reserveError\) return json\([^;]+403\)/);
  assert.match(source, /if \(typeof key !== "string" \|\| !key\) return json\([^;]+409\)/);
  assert.doesNotMatch(source, /item\.role\s*===\s*["'](?:admin|vorstand)["']/);
  assert.doesNotMatch(source, /admin[!.]*\.from\("mitglied"\)/);
  const section = config.match(/\[functions\.kgv-send-club-documents\]([\s\S]*?)(?=\n\[|$)/);
  assert.ok(section);
  assert.match(section[1], /verify_jwt\s*=\s*true/);
});

test("club dispatch uses compatible SMTP aliases, validates before reserving", () => {
  for (const name of ["SMTP_HOST","SMTP_Host","SMTP_PASSWORD","smtpPassword","SMTP_PORT","SMTP_FROM","SMTP_From"])
    assert.ok(source.includes(`Deno.env.get("${name}")`));
  assert.match(source, /Number\.isInteger\(port\)/);
  assert.ok(source.indexOf('stage = "SMTP_CONFIG"') < source.indexOf('stage = "RESERVATION"'));
  assert.ok(source.indexOf('stage = "RESERVATION"') < source.indexOf('stage = "SMTP_SEND"'));
});
test("mail errors expose only fixed diagnostics and preserve the reservation fence", () => {
  for (const code of ["PDF_HASH_MISMATCH","PDF_METADATA_MISSING","PDF_DOWNLOAD_FAILED","SMTP_CONFIG_FAILED","DELIVERY_RECORD_FAILED"])
    assert.ok(source.includes(code));
  assert.match(source, /console\.error\("\[kgv-send-club-documents\] dispatch failure", \{ stage, diagnosticCode, reserved: reservation !== null \}\)/);
  assert.match(source, /diagnostic_code: diagnosticCode/);
  assert.match(source, /if \(admin && reservation\).*state: "unknown"/);
});
