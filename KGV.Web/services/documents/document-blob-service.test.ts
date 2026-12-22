import test from "node:test";
import assert from "node:assert/strict";
import { prepareDocumentBlobForOpen } from "./document-blob-service.ts";

test("PDF and existing supported document formats keep content", async () => {
  for (const type of ["application/pdf","image/jpeg","image/png","image/webp","application/msword","application/vnd.openxmlformats-officedocument.wordprocessingml.document","application/vnd.oasis.opendocument.text","application/octet-stream"]) {
    const blob = new Blob(["synthetic bytes"], { type });
    const checked = prepareDocumentBlobForOpen(blob);
    assert.equal(checked.type, type);
    assert.equal(await checked.text(), "synthetic bytes");
  }
});
test("missing and parameterized MIME become explicit allowed types", () => {
  assert.equal(prepareDocumentBlobForOpen(new Blob(["x"])).type, "application/octet-stream");
  assert.equal(prepareDocumentBlobForOpen(new Blob(["x"],{type:"Application/PDF; charset=binary"})).type, "application/pdf");
});
test("active and unexpected MIME types fail closed", () => {
  for (const type of ["text/html","image/svg+xml","application/xhtml+xml","application/xml","text/xml","application/javascript","text/plain","application/json","application/zip"]) {
    assert.throws(() => prepareDocumentBlobForOpen(new Blob(["x"],{type})), /Dateityp/);
  }
});
test("empty response cannot become a document object URL", () => {
  assert.throws(() => prepareDocumentBlobForOpen(new Blob([],{type:"application/pdf"})), /leer/);
});
