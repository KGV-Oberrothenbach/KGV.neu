import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import ts from "typescript";

// Like capabilities.test.mjs, execute the actual application modules with
// TypeScript's CommonJS transpilation. Native Node ESM cannot resolve the
// bundler-style extensionless import ./permissions in serienbrief-access.ts.
function compileModule(path: string, resolveImport: (name: string) => unknown) {
  const source = readFileSync(new URL(path, import.meta.url), "utf8");
  const compiled = ts.transpileModule(source, {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 },
  }).outputText;
  const compiledModule = { exports: {} };
  new Function("exports", "module", "require", compiled)(compiledModule.exports, compiledModule, resolveImport);
  return compiledModule.exports;
}
const permissions = compileModule("./permissions.ts", name => { throw new Error(`Unexpected permission import: ${name}`); });
const { canUseSerialLetters } = compileModule("./serienbrief-access.ts", name => {
  if (name === "./permissions") return permissions;
  throw new Error(`Unexpected serial-letter access import: ${name}`);
}) as typeof import("./serienbrief-access");

test("FR2-09: Serienbrief-Erstellung is independent of Vorgang bearbeiten and old roles", () => {
  const context = (effectivePermissions: number) => ({ role: "admin" as const, effectivePermissions });
  assert.equal(canUseSerialLetters(context(0)), false);
  assert.equal(canUseSerialLetters(context(2 ** 30)), false);
  assert.equal(canUseSerialLetters(context(2 ** 32)), true);
  assert.equal(canUseSerialLetters({ role: "user", effectivePermissions: 2 ** 32 }), true);
  assert.equal(canUseSerialLetters(null), false);
});
