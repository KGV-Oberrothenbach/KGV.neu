import test from "node:test";
import assert from "node:assert/strict";
import {clubDocumentSha256, ensureImmutableClubPdf, createClubDocumentStoragePath} from "./club-document-version-service.ts";
const bytes = new TextEncoder().encode("%PDF-1.7 synthetic").buffer as ArrayBuffer;
const expected = await clubDocumentSha256(bytes);
test("successful upload needs no recovery", async () => {
  await ensureImmutableClubPdf(async()=>new Response(null,{status:201}),async()=>{throw Error("unexpected download")},expected);
});
test("immutable existing identical upload can be retried", async () => {
  await ensureImmutableClubPdf(async()=>new Response(null,{status:409}),async()=>new Response(bytes),expected);
});
test("ambiguous upload response recovers matching bytes", async () => {
  await ensureImmutableClubPdf(async()=>{throw Error("connection lost")},async()=>new Response(bytes),expected);
});
test("different content or missing object fails closed", async () => {
  for(const response of [new Response("different"),new Response(null,{status:404})])
    await assert.rejects(ensureImmutableClubPdf(async()=>new Response(null,{status:409}),async()=>response,expected));
});
test("path traversal segments are rejected", () => {
  for(const value of [".","..","a/b","a\\b","  "])
    assert.throws(()=>createClubDocumentStoragePath("satzung",value,"test.pdf"));
  assert.equal(createClubDocumentStoragePath("satzung","v3","test.pdf"),"vereinsunterlagen/satzung/v3/test.pdf");
});
