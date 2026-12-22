// Keep the browser's object URL restricted to the document formats accepted by
// the upload service. Never open HTML, SVG, XML or other active content from a
// changed external file or legacy metadata in an application-origin blob.
const supportedMimeTypes = new Set([
  "application/pdf",
  "image/jpeg",
  "image/png",
  "image/webp",
  "application/msword",
  "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
  "application/vnd.oasis.opendocument.text",
  "application/octet-stream",
]);

export function prepareDocumentBlobForOpen(blob: Blob): Blob {
  if (blob.size === 0) throw new Error("Die Dokumentdatei ist leer.");
  const mimeType = blob.type.split(";")[0].trim().toLowerCase() || "application/octet-stream";
  if (!supportedMimeTypes.has(mimeType)) throw new Error("Dieser Dateityp kann nicht sicher geöffnet werden.");
  // Explicit safe type, including responses with no Content-Type.
  return blob.type === mimeType ? blob : blob.slice(0, blob.size, mimeType);
}
