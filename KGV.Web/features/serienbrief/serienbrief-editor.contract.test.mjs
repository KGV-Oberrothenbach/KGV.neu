import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
const read = path => readFileSync(new URL(path, import.meta.url), "utf8");
test("template editor stays local and uses the shared editor", () => {
  const editor = read("./SerienbriefEditor.tsx"), text = read("./SerienbriefTextEditor.tsx"), shared = read("../../components/editors/TextEditor.tsx");
  for (const token of ['anredeModus:"briefanrede"', "vorlagenName", "betreff", "htmlInhalt"]) assert.ok(editor.includes(token));
  assert.doesNotMatch(editor,/supabase|fetch\(|writeSupabase/);
  assert.match(text,/RichTextEditor/);
  for (const command of ["bold","italic","insertUnorderedList"]) assert.ok(shared.includes(command));
});
test("shared editor keeps HTML sanitization, plain-text paste, and explicit read-only mode", () => {
  const shared = read("../../components/editors/TextEditor.tsx");
  assert.match(shared,/sanitizeAnnouncementHtml/);
  assert.match(shared,/contentEditable=\{!disabled\}/);
  assert.match(shared,/getData\("text\/plain"\)/);
  assert.match(shared,/onDrop=\{event => event\.preventDefault\(\)\}/);
  assert.match(shared,/lastEmitted/);
  assert.match(read("../announcements/AnnouncementEditorPanel.tsx"),/RichTextEditor/);
  for (const path of ["../configuration/ClubConfiguration.tsx", "../maintenance/MaintenanceMaterialChangePanel.tsx"]) assert.match(read(path),/PlainTextEditor/);
});
test("template selection and persistence are wired through the existing RPC and right", () => {
  const start = read("./SerienbriefStart.tsx"), repo = read("../../repositories/serienbrief/serienbrief-vorlagen-repository.ts");
  assert.match(start,/vorlage\.verwalten/);
  assert.match(start,/Vorhandene Vorlage verwenden/);
  assert.match(repo,/speichere_serienbrief_vorlage/);
  assert.match(repo,/serienbrief_vorlage_freifeld/);
  assert.match(read("./SerienbriefVorschau.tsx"),/<SerienbriefLauf/);
  const run=read("./SerienbriefLauf.tsx");
  assert.match(run,/serienbrief_begin/);
  assert.match(run,/serienbrief_preview/);
  assert.match(run,/serienbrief_archive/);
  assert.match(run,/fr213_serial_history/);
  assert.match(run,/!reviewed/);
  assert.doesNotMatch(run,/kgv-send-contract-documents/);
});
