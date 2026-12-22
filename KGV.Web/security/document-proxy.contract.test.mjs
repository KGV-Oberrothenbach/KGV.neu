import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

const edgeFunction = await readFile(new URL("../../supabase/functions/kgv-upload-document/index.ts", import.meta.url), "utf8");
const webRepository = await readFile(new URL("../repositories/documents/document-file-repository.ts", import.meta.url), "utf8");
const mauiDocuments = await readFile(new URL("../../KGV.Maui/Pages/DokumentePage.xaml.cs", import.meta.url), "utf8");
const mauiMemberDetail = await readFile(new URL("../../KGV.Maui/Pages/MemberDetailPage.cs", import.meta.url), "utf8");
const mauiContractFlow = await readFile(new URL("../../KGV.Maui/Pages/PachtvertragFlowHelper.cs", import.meta.url), "utf8");
const mauiDocumentStorage = await readFile(new URL("../../KGV.Maui/Services/Documents/DocumentStorage.cs", import.meta.url), "utf8");
const infrastructure = await readFile(new URL("../../KGV.Infrastructure/Services/SupabaseService.cs", import.meta.url), "utf8");

assert.match(webRepository, /action:\s*"download",\s*document_id:\s*document\.id/);
assert.match(webRepository, /response\.blob\(\)/);
assert.doesNotMatch(webRepository, /drive\.google\.com|webViewLink|web_view_link/i);

assert.match(mauiDocuments, /DownloadDokumentContentAsync\(document\)/);
for (const source of [mauiDocuments, mauiMemberDetail, mauiContractFlow]) {
  assert.doesNotMatch(source, /ResolveDokumentOpenUrlAsync\(document/);
}
assert.match(mauiDocumentStorage, /FileSystem\.CacheDirectory/);
assert.match(mauiDocumentStorage, /OpenFileRequest/);
assert.match(mauiDocuments, /OpenTemporaryFileAsync/);

const documentResolver = infrastructure.slice(
  infrastructure.indexOf("ResolveDokumentOpenUrlAsync"),
  infrastructure.indexOf("ResolveAblesungFotoOpenUrlAsync"),
);
assert.match(documentResolver, /DriveFileId[\s\S]{0,180}return null/);
assert.doesNotMatch(documentResolver, /BuildGoogleDriveFileViewUrl/);

assert.match(edgeFunction, /select\("id,mitglied_id,parzelle_id,drive_file_id,dateiname,mime_type,archiviert_at"\)/);
const readStart = edgeFunction.indexOf("async function mayReadDocument(");
const readEnd = edgeFunction.indexOf("async function downloadDriveDocument(", readStart);
assert.ok(readStart >= 0 && readEnd > readStart);
const readGuard = edgeFunction.slice(readStart, readEnd);
assert.match(readGuard, /auth\.supabaseUser\.from\("dokument"\)/);
assert.match(readGuard, /\.eq\("id", documentId\)\.is\("archiviert_at", null\)\.maybeSingle\(\)/);
assert.doesNotMatch(readGuard, /auth\.supabaseAdmin\.from/);
assert.match(readGuard, /if \(error\) throw new Error/);
assert.match(edgeFunction, /authenticateDocumentUser\(authHeader\)[\s\S]*mayReadDocument\(auth, documentId\)[\s\S]*errorResponse\(403, "FORBIDDEN"/);
const downloadStart = edgeFunction.indexOf('if (action !== "download" && action !== "download_historical_contract")');
const downloadSection = edgeFunction.slice(downloadStart);
assert.ok(downloadStart >= 0);
for (const guard of ["mayReadDocument(auth, documentId)", "mayUseHistoricalContractDocument(auth, documentId, false)"]) {
  assert.ok(downloadSection.indexOf(guard) >= 0);
  assert.ok(downloadSection.indexOf(guard) < downloadSection.indexOf("getGoogleAccessToken()"));
}
assert.match(downloadSection, /action === "download_historical_contract"[\s\S]*requireHistoricalContractRegistration/);
assert.doesNotMatch(edgeFunction, /webViewLink|web_view_link/);

// R05: the same current-session proxy is mandatory for every document backend.
const bytesStart = infrastructure.indexOf("public Task<byte[]?> DownloadDokumentContentAsync");
const bytesEnd = infrastructure.indexOf("private async Task<byte[]?> DownloadDokumentFromProxyAsync", bytesStart);
assert.ok(bytesStart >= 0 && bytesEnd > bytesStart);
const bytesMethod = infrastructure.slice(bytesStart, bytesEnd);
assert.match(bytesMethod, /return DownloadDokumentFromProxyAsync\(document\.Id\);/);
assert.doesNotMatch(bytesMethod, /DriveFileId|StoragePath|CreateSignedUrl|ResolveDokumentOpenUrlAsync|GetByteArrayAsync/);
const proxy = infrastructure.slice(bytesEnd, infrastructure.indexOf("private static DokumentUploadRequest", bytesEnd));
assert.match(proxy, /GetAccessTokenAsync/);
assert.match(proxy, /new \{ action, document_id = documentId \}/);
assert.match(proxy, /AuthenticationHeaderValue\("Bearer", token\)/);
assert.match(infrastructure, /DownloadDokumentFromProxyAsync\(documentId, "download_historical_contract"\)/);
const storageDownload = downloadSection.slice(downloadSection.indexOf("if (!driveFileId)"), downloadSection.indexOf("getGoogleAccessToken()"));
assert.match(storageDownload, /document\.bucket !== "dokumente"/);
assert.match(storageDownload, /\.from\("dokumente"\)\.download\(document\.storage_path\)/);
assert.match(storageDownload, /"Cache-Control": "private, no-store"/);
assert.doesNotMatch(storageDownload, /payload\.(storage_path|bucket)/);

assert.match(webRepository, /URL\.createObjectURL\(prepareDocumentBlobForOpen\(await response\.blob\(\)\)\)/);
