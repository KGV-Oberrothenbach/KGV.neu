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
