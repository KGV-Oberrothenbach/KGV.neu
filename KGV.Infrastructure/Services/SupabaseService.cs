using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using KGV.Core.Diagnostics;
using KGV.Core.Interfaces;
using KGV.Core.Models;
using KGV.Core.Security;
using KGV.Core.Utilities;
using KGV.Infrastructure.Models;
using Microsoft.Extensions.Logging;
using Supabase;
using Supabase.Postgrest.Exceptions;

namespace KGV.Infrastructure.Services
{
    public class SupabaseService : ISupabaseService
    {
        private const string DokumentUploadFunctionName = "kgv-upload-document";
        private const string GenerateExportPdfFunctionName = "kgv-generate-export-pdf";
        private const string MitgliedVereinsunterlagenVersandFunctionName = "kgv-send-club-documents";
        private const string AllowUserMeterReadingSubmissionsSettingKey = "allow_user_meter_reading_submissions";
        private const string MeterReadingPhotoRequiredSettingKey = "meter_reading_photo_required";
        private readonly ISupabaseClientFactory _clientFactory;
        private readonly ILogger<SupabaseService>? _logger;
        private readonly Func<UserContext?>? _currentUserContextAccessor;
        private readonly IAuthService _authService;
        private readonly IPdfTemplateProvider _pdfTemplateProvider;
        private readonly string _supabaseUrl;
        private readonly string _publishableKey;
        private readonly HttpClient _documentUploadHttpClient;
        private Client? _client;

        public SupabaseService(
            ISupabaseClientFactory clientFactory,
            ILogger<SupabaseService>? logger,
            Func<UserContext?>? currentUserContextAccessor,
            IAuthService authService,
            IPdfTemplateProvider pdfTemplateProvider,
            string supabaseUrl,
            string publishableKey,
            Func<HttpClient>? documentHttpClientFactory = null)
        {
            _clientFactory = clientFactory ?? throw new ArgumentNullException(nameof(clientFactory));
            _logger = logger;
            _currentUserContextAccessor = currentUserContextAccessor;
            _authService = authService ?? throw new ArgumentNullException(nameof(authService));
            _pdfTemplateProvider = pdfTemplateProvider ?? throw new ArgumentNullException(nameof(pdfTemplateProvider));
            _supabaseUrl = (supabaseUrl ?? string.Empty).Trim();
            _publishableKey = (publishableKey ?? string.Empty).Trim();
            _documentUploadHttpClient = documentHttpClientFactory?.Invoke() ?? new HttpClient
            {
                Timeout = TimeSpan.FromMinutes(3)
            };
        }

        public async Task<DokumentUploadResult> CreatePachtvertragDokumentAsync(PachtvertragDokumentRequest request)
        {
            if (request == null)
                return DokumentUploadResult.Fail("Bitte zuerst einen gültigen Pachtvertrag vorbereiten.", "VALIDATION");

            try
            {
                var context = await ResolvePachtvertragRequestAsync(request);
                var paechter2 = ResolvePachtvertragPaechter2(request, context.SecondaryMember, context.IstMinderjaehrig, context.GesetzlicherVertreterSnapshot);

                var uploadRequest = await PachtvertragDokumentFactory.CreateUploadRequestAsync(
                    context.Member,
                    paechter2,
                    context.Parzelle,
                    context.Saison,
                    context.Vertragsbeginn,
                    altvertragDatum: request.AltvertragDatum,
                    context.GesetzlicherVertreterSnapshot,
                    context.VereinskonfigurationSnapshot,
                    request.Status, _pdfTemplateProvider);

                return await CreateDokumentAsync(uploadRequest);
            }
            catch (DocumentPipelineException ex)
            {
                LogDocumentPipelineFailure(ex);
                return DokumentUploadResult.Fail(ex.Message, ex.DiagnosticCode);
            }
            catch (InvalidOperationException ex)
            {
                _logger?.LogWarning(ex, "CreatePachtvertragDokumentAsync(request) validation failed");
                return DokumentUploadResult.Fail(ex.Message, "VALIDATION");
            }
            catch (Exception ex)
            {
                _logger?.LogError(ex, "CreatePachtvertragDokumentAsync(request) failed");
                return DokumentUploadResult.Fail("Pachtvertrag konnte aktuell nicht erzeugt werden.", "UNEXPECTED");
            }
        }

        public Client Client => _client ?? throw CreateUnavailableException();

        public async Task InitializeAsync()
        {
            _client = await _clientFactory.CreateAsync();
        }

        public async Task<List<string>> GetSeasonsAsync()
        {
            var saisons = await GetSaisonRecordsAsync();
            return saisons
                .OrderByDescending(x => x.Jahr)
                .Select(x => x.Jahr.ToString())
                .ToList();
        }

        // Export definitions & execution
        public Task<List<AppExportDefinitionRecord>> GetExportDefinitionsAsync() => ExecuteAsync(
            "GetExportDefinitionsAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                // new schema: export_key and titel
                var resp = await client.From<AppExportDefinitionRecord>().Where(x => x.Aktiv == true).Get();
                return resp?.Models?.OrderBy(x => x.Titel).ToList() ?? new List<AppExportDefinitionRecord>();
            },
            new List<AppExportDefinitionRecord>());

        public Task<List<AppExportFilterDefinitionRecord>> GetExportFilterDefinitionsAsync(string exportKey) => ExecuteAsync(
            "GetExportFilterDefinitionsAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var resp = await client.From<AppExportFilterDefinitionRecord>().Where(x => x.ExportKey == exportKey).Get();
                return resp?.Models?.OrderBy(x => x.Sortierung).ToList() ?? new List<AppExportFilterDefinitionRecord>();
            },
            new List<AppExportFilterDefinitionRecord>());

        public Task<List<AppExportColumnDefinitionRecord>> GetExportColumnDefinitionsAsync(string exportKey) => ExecuteAsync(
            "GetExportColumnDefinitionsAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var resp = await client.From<AppExportColumnDefinitionRecord>().Where(x => x.ExportKey == exportKey).Get();
                return resp?.Models?.OrderBy(x => x.Sortierung).ToList() ?? new List<AppExportColumnDefinitionRecord>();
            },
            new List<AppExportColumnDefinitionRecord>());

        public Task<List<System.Collections.Generic.Dictionary<string, string>>> RunExportRpcAsync(string rpcName, object? parameters = null) => ExecuteAsync(
            "RunExportRpcAsync",
            async () =>
            {
                if (string.IsNullOrWhiteSpace(rpcName))
                    return new List<System.Collections.Generic.Dictionary<string, string>>();

                // The Supabase client can expose PostgREST RPC array items as JsonElement
                // instances whose backing document has already been disposed on Android.
                // Read export RPCs directly so their JSON payload is materialized while the
                // HTTP response is still alive.
                try
                {
                    return await RunExportRpcViaHttpAsync(rpcName, parameters);
                }
                catch (Exception ex)
                {
                    _logger?.LogDebug(ex, "Direct HTTP export RPC {Rpc} failed; falling back to the Supabase client", rpcName);
                }

                var client = await EnsureClientAsync();
                // Log RPC call with parameter summary for diagnostics
                try
                {
                    var paramSummary = "";
                    try
                    {
                        if (parameters is System.Collections.IDictionary dict)
                        {
                            var parts = new List<string>();
                            foreach (var key in dict.Keys)
                            {
                                var v = dict[key];
                                parts.Add($"{key}={(v==null?"null":v.ToString())}");
                            }
                            paramSummary = string.Join(", ", parts);
                        }
                        else if (parameters != null)
                        {
                            paramSummary = parameters.ToString() ?? string.Empty;
                        }
                    }
                    catch { }

                    _logger?.LogInformation("Calling RPC {Rpc} with params: {Params}", rpcName, paramSummary);

                    // Try to deserialize RPC response as an array of JsonElement first (robust for array responses)
                    try
                    {
                        var respArray = await client.Rpc<System.Text.Json.JsonElement[]>(rpcName, parameters);
                        if (respArray != null)
                        {
                                var rawList = new List<System.Text.Json.JsonElement>(respArray.Length);
                                foreach (var e in respArray)
                                {
                                    try { rawList.Add(e.Clone()); } catch { rawList.Add(e); }
                                }

                                _logger?.LogInformation("RPC {Rpc} returned {Count} rows (array). RespArrayType={Type}", rpcName, rawList.Count, respArray?.GetType().FullName);

                                // If any item is not an object (or undefined), attempt an early raw-string fallback to avoid producing empty value wrappers
                                bool hasNonObject = rawList.Any(it => it.ValueKind != System.Text.Json.JsonValueKind.Object);
                                if (hasNonObject)
                                {
                                    try
                                    {
                                        _logger?.LogDebug("RunExportRpcAsync {Rpc} detected non-object items in array; attempting early raw-string fallback", rpcName);
                                        var rawStringEarly = await client.Rpc<string>(rpcName, parameters);
                                        if (!string.IsNullOrWhiteSpace(rawStringEarly))
                                        {
                                            _logger?.LogDebug("RunExportRpcAsync {Rpc} earlyRawLen={Len}", rpcName, rawStringEarly.Length);
                                            try
                                            {
                                                using var docEarly = System.Text.Json.JsonDocument.Parse(rawStringEarly);
                                                var rt = docEarly.RootElement;
                                                if (rt.ValueKind == System.Text.Json.JsonValueKind.Array)
                                                {
                                                    var earlyMapped = new List<System.Collections.Generic.Dictionary<string, string>>();
                                                    foreach (var a in rt.EnumerateArray())
                                                    {
                                                        try { earlyMapped.Add(UnwrapJsonElementToDictionary(a)); } catch { earlyMapped.Add(new System.Collections.Generic.Dictionary<string, string> { ["value"] = a.ToString() }); }
                                                    }
                                                    if (earlyMapped.Count > 0)
                                                    {
                                                        try { _logger?.LogInformation("RunExportRpcAsync {Rpc} early raw-string fallback produced {Count} rows", rpcName, earlyMapped.Count); } catch {}
                                                        return earlyMapped;
                                                    }
                                                }
                                                else if (rt.ValueKind == System.Text.Json.JsonValueKind.Object)
                                                {
                                                    try { return new List<System.Collections.Generic.Dictionary<string, string>> { UnwrapJsonElementToDictionary(rt) }; } catch { }
                                                }
                                            }
                                            catch (Exception exEarlyParse)
                                            {
                                                _logger?.LogDebug(exEarlyParse, "RunExportRpcAsync {Rpc} early raw-string parse failed", rpcName);
                                            }
                                        }
                                    }
                                    catch (Exception exEarlyRpc)
                                    {
                                        _logger?.LogDebug(exEarlyRpc, "RunExportRpcAsync {Rpc} early raw-string RPC failed", rpcName);
                                    }
                                }

                                // Diagnostic: detailed info about first 1-2 items (only when debug enabled)
                                if (_logger?.IsEnabled(Microsoft.Extensions.Logging.LogLevel.Debug) == true)
                                {
                                    try
                                    {
                                        for (int ii = 0; ii < Math.Min(2, rawList.Count); ii++)
                                        {
                                            var item = rawList[ii];
                                            var kind = item.ValueKind.ToString();
                                            var raw = string.Empty;
                                            try { raw = item.GetRawText(); } catch { raw = TruncateSafe(item.ToString(), 500); }
                                            _logger?.LogDebug("RunExportRpcAsync {Rpc} item[{Idx}] Type={Type} ValueKind={Kind} RawLen={Len} RawSample={Sample}", rpcName, ii, item.GetType().FullName, kind, raw?.Length ?? 0, TruncateSafe(raw, 800));

                                            if (item.ValueKind == System.Text.Json.JsonValueKind.Object)
                                            {
                                                try
                                                {
                                                    var keys = item.EnumerateObject().Select(p => p.Name).ToArray();
                                                    _logger?.LogDebug("RunExportRpcAsync {Rpc} item[{Idx}] objectKeys={Keys}", rpcName, ii, string.Join(',', keys));
                                                    foreach (var p in item.EnumerateObject())
                                                    {
                                                        try
                                                        {
                                                            var pv = p.Value.GetRawText();
                                                            _logger?.LogDebug("RunExportRpcAsync {Rpc} item[{Idx}] prop={Prop} kind={Kind} raw={Raw}", rpcName, ii, p.Name, p.Value.ValueKind.ToString(), TruncateSafe(pv, 400));
                                                        }
                                                        catch { }
                                                    }
                                                }
                                                catch { }
                                            }
                                        }
                                    }
                                    catch { }
                                }

                            // Convert JsonElements into stable dictionaries<string,string>
                                var mapped = new List<System.Collections.Generic.Dictionary<string, string>>();
                            foreach (var je in rawList)
                            {
                                try
                                {
                                    var dict = UnwrapJsonElementToDictionary(je);
                                    mapped.Add(dict);
                                }
                                catch
                                {
                                    mapped.Add(new System.Collections.Generic.Dictionary<string, string> { ["value"] = je.ToString() });
                                }
                            }

                            try { _logger?.LogDebug("RunExportRpcAsync {Rpc} mappedSample={Sample}", rpcName, mapped.Count>0?FormatDictSample(mapped[0]):"(none)"); } catch {}

                            // If mapping produced only empty 'value' wrappers, try a raw-string fallback to get the real payload
                            if (mapped.Count > 0 && mapped.All(d => d.Count == 1 && d.ContainsKey("value") && string.IsNullOrWhiteSpace(d["value"])))
                            {
                                try
                                {
                                    _logger?.LogWarning("RunExportRpcAsync {Rpc} detected only empty 'value' wrappers; attempting raw-string fallback", rpcName);
                                    var rawString = await client.Rpc<string>(rpcName, parameters);
                                    if (!string.IsNullOrWhiteSpace(rawString))
                                    {
                                        _logger?.LogDebug("RunExportRpcAsync {Rpc} rawStringLen={Len} rawSample={Sample}", rpcName, rawString.Length, TruncateSafe(rawString, 1000));
                                        try
                                        {
                                            using var doc = System.Text.Json.JsonDocument.Parse(rawString);
                                            var root = doc.RootElement;
                                            var fallback = new List<System.Collections.Generic.Dictionary<string, string>>();
                                            if (root.ValueKind == System.Text.Json.JsonValueKind.Array)
                                            {
                                                foreach (var arrItem in root.EnumerateArray())
                                                {
                                                    try { fallback.Add(UnwrapJsonElementToDictionary(arrItem)); } catch { fallback.Add(new System.Collections.Generic.Dictionary<string, string> { ["value"] = arrItem.ToString() }); }
                                                }
                                            }
                                            else if (root.ValueKind == System.Text.Json.JsonValueKind.Object)
                                            {
                                                try { fallback.Add(UnwrapJsonElementToDictionary(root)); } catch { fallback.Add(new System.Collections.Generic.Dictionary<string, string> { ["value"] = root.ToString() }); }
                                            }

                                            if (fallback.Count > 0 && !(fallback.Count == mapped.Count && fallback.All(d => d.Count == 1 && d.ContainsKey("value") && string.IsNullOrWhiteSpace(d["value"]))))
                                            {
                                                try { _logger?.LogInformation("RunExportRpcAsync {Rpc} raw-string fallback produced {Count} rows", rpcName, fallback.Count); } catch {}
                                                try { _logger?.LogDebug("RunExportRpcAsync {Rpc} fallbackSample={Sample}", rpcName, FormatDictSample(fallback[0])); } catch {}
                                                return fallback;
                                            }
                                        }
                                        catch (Exception exParse)
                                        {
                                            _logger?.LogDebug(exParse, "RunExportRpcAsync {Rpc} raw-string parse failed", rpcName);
                                        }
                                    }
                                }
                                catch (Exception exFallback)
                                {
                                    _logger?.LogDebug(exFallback, "RunExportRpcAsync {Rpc} raw-string fallback attempt failed", rpcName);
                                }
                            }

                            return mapped;
                        }
                    }
                    catch (Exception exArray)
                    {
                        // log and fall back to single element attempt
                        _logger?.LogDebug(exArray, "RPC {Rpc} array-deserialize attempt failed, falling back to single element", rpcName);
                    }

                    // Fallback: try single JsonElement
                    var respElement = await client.Rpc<System.Text.Json.JsonElement>(rpcName, parameters);
                    if (respElement.ValueKind == System.Text.Json.JsonValueKind.Array)
                    {
                        var raw = new List<System.Text.Json.JsonElement>();
                        foreach (var item in respElement.EnumerateArray())
                        {
                            try { raw.Add(item.Clone()); } catch { raw.Add(item); }
                        }
                        _logger?.LogInformation("RPC {Rpc} returned {Count} rows (array via element)", rpcName, raw.Count);
                        try { _logger?.LogDebug("RunExportRpcAsync {Rpc} respKinds={Kinds} respSample={Sample}", rpcName, string.Join(',', raw.Take(2).Select(x => x.ValueKind.ToString())), raw.Count>0?TruncateSafe(raw[0].ToString(),300):"(none)"); } catch {}

                        var mapped = new List<System.Collections.Generic.Dictionary<string, string>>();
                        foreach (var je in raw)
                        {
                            try
                            {
                                // Diagnostic: log type and raw sample
                                try
                                {
                                    _logger?.LogDebug("RunExportRpcAsync {Rpc} arrayItemType={Type} ValueKind={Kind} RawSample={Sample}", rpcName, je.GetType().FullName, je.ValueKind.ToString(), TruncateSafe(je.GetRawText(), 800));
                                }
                                catch { }

                                mapped.Add(UnwrapJsonElementToDictionary(je));
                            }
                            catch
                            {
                                mapped.Add(new System.Collections.Generic.Dictionary<string, string> { ["value"] = je.ToString() });
                            }
                        }
                        try { _logger?.LogDebug("RunExportRpcAsync {Rpc} mappedSample={Sample}", rpcName, mapped.Count>0?FormatDictSample(mapped[0]):"(none)"); } catch {}
                        return mapped;
                    }

                    // single element - clone for stable lifetime and map to dictionary
                    System.Text.Json.JsonElement elem;
                    try { elem = respElement.Clone(); } catch { elem = respElement; }
                    _logger?.LogInformation("RPC {Rpc} returned 1 row (single element)", rpcName);
                    try { _logger?.LogDebug("RunExportRpcAsync {Rpc} singleKind={Kind} sample={Sample}", rpcName, elem.ValueKind.ToString(), TruncateSafe(elem.ToString(),300)); } catch { }

                    if (elem.ValueKind == System.Text.Json.JsonValueKind.Object)
                    {
                        var dict = new System.Collections.Generic.Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                        foreach (var p in elem.EnumerateObject())
                        {
                            try
                            {
                                if (p.Value.ValueKind == System.Text.Json.JsonValueKind.String)
                                    dict[p.Name] = p.Value.GetString() ?? string.Empty;
                                else if (p.Value.ValueKind == System.Text.Json.JsonValueKind.Number)
                                    dict[p.Name] = p.Value.ToString();
                                else if (p.Value.ValueKind == System.Text.Json.JsonValueKind.True)
                                    dict[p.Name] = "Ja";
                                else if (p.Value.ValueKind == System.Text.Json.JsonValueKind.False)
                                    dict[p.Name] = "Nein";
                                else
                                    dict[p.Name] = p.Value.ToString();
                            }
                            catch
                            {
                                dict[p.Name] = p.Value.ToString();
                            }
                        }
                        try { _logger?.LogDebug("RunExportRpcAsync {Rpc} mappedSample={Sample}", rpcName, FormatDictSample(dict)); } catch {}
                        return new List<System.Collections.Generic.Dictionary<string, string>> { dict };
                    }

                    return new List<System.Collections.Generic.Dictionary<string, string>> { new System.Collections.Generic.Dictionary<string, string> { ["value"] = elem.ToString() } };
                }
                catch (Exception ex)
                {
                    _logger?.LogError(ex, "RunExportRpcAsync {Rpc} failed", rpcName);
                    throw;
                }
            },
            new List<System.Collections.Generic.Dictionary<string, string>>());

        public Task<List<System.Collections.Generic.Dictionary<string, string>>> RunProtectedExportRpcAsync(string exportKey, object? parameters = null)
        {
            if (string.IsNullOrWhiteSpace(exportKey))
                return Task.FromResult(new List<System.Collections.Generic.Dictionary<string, string>>());

            return RunExportRpcAsync("rpc_execute_export", new { p_export_key = exportKey, p_parameters = parameters ?? new { } });
        }

        public async Task<CentralExportPdfResult> GenerateExportPdfAsync(CentralExportRequest request)
        {
            if (request is null || string.IsNullOrWhiteSpace(request.ExportKey))
                throw new InvalidOperationException("Für den zentralen PDF-Export fehlt der Export-Schlüssel.");

            if (string.IsNullOrWhiteSpace(_supabaseUrl) || string.IsNullOrWhiteSpace(_publishableKey))
                throw new InvalidOperationException("Der zentrale PDF-Export ist nicht konfiguriert.");

            var accessToken = await _authService.GetAccessTokenAsync();
            if (string.IsNullOrWhiteSpace(accessToken))
                throw new InvalidOperationException("Die aktuelle Anmeldung ist abgelaufen. Bitte erneut anmelden.");

            try
            {
                var endpoint = new Uri(new Uri(_supabaseUrl.TrimEnd('/') + "/"), $"functions/v1/{GenerateExportPdfFunctionName}");
                using var httpRequest = new HttpRequestMessage(HttpMethod.Post, endpoint)
                {
                    Content = new StringContent(
                        JsonSerializer.Serialize(request),
                        Encoding.UTF8,
                        "application/json")
                };
                httpRequest.Headers.Authorization = new AuthenticationHeaderValue("Bearer", accessToken);
                httpRequest.Headers.Add("apikey", _publishableKey);
                httpRequest.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/pdf"));

                using var response = await _documentUploadHttpClient.SendAsync(httpRequest, HttpCompletionOption.ResponseHeadersRead);
                if (!response.IsSuccessStatusCode)
                {
                    var body = await response.Content.ReadAsStringAsync();
                    _logger?.LogWarning("GenerateExportPdfAsync failed with HTTP {StatusCode}: {ServerDiagnostic}", (int)response.StatusCode, ExtractExportPdfDiagnostic(body));
                    throw new InvalidOperationException(DescribeExportPdfFailure(response.StatusCode, body));
                }

                var mediaType = response.Content.Headers.ContentType?.MediaType;
                if (!string.Equals(mediaType, "application/pdf", StringComparison.OrdinalIgnoreCase))
                    throw new InvalidOperationException("Der zentrale PDF-Export lieferte keine PDF-Datei.");

                var pdf = await response.Content.ReadAsByteArrayAsync();
                if (pdf.Length < 5 || pdf[0] != (byte)'%' || pdf[1] != (byte)'P' || pdf[2] != (byte)'D' || pdf[3] != (byte)'F' || pdf[4] != (byte)'-')
                    throw new InvalidOperationException("Der zentrale PDF-Export lieferte eine ungültige PDF-Datei.");

                return new CentralExportPdfResult
                {
                    Content = pdf,
                    FileName = GetExportPdfFileName(response.Content.Headers.ContentDisposition?.FileNameStar
                        ?? response.Content.Headers.ContentDisposition?.FileName)
                };
            }
            catch (HttpRequestException ex)
            {
                _logger?.LogWarning(ex, "GenerateExportPdfAsync could not reach the Edge Function");
                throw new InvalidOperationException("Der zentrale PDF-Export ist derzeit nicht erreichbar.", ex);
            }
        }

        private static string? GetExportPdfFileName(string? value)
        {
            if (string.IsNullOrWhiteSpace(value)) return null;
            var fileName = value.Trim().Trim('"');
            try { fileName = Uri.UnescapeDataString(fileName); } catch { }
            fileName = string.Concat(fileName.Select(ch => Path.GetInvalidFileNameChars().Contains(ch) ? '_' : ch));
            return string.IsNullOrWhiteSpace(fileName) ? null : fileName;
        }

        private static string DescribeExportPdfFailure(System.Net.HttpStatusCode statusCode, string responseBody)
        {
            var serverMessage = string.Empty;
            try
            {
                using var document = JsonDocument.Parse(responseBody);
                if (document.RootElement.TryGetProperty("message", out var message))
                    serverMessage = message.GetString() ?? string.Empty;
            }
            catch { }

            return statusCode switch
            {
                System.Net.HttpStatusCode.Unauthorized => "Die Anmeldung ist abgelaufen. Bitte erneut anmelden.",
                System.Net.HttpStatusCode.Forbidden => "Sie sind nicht berechtigt, die Mitgliederliste zu exportieren.",
                System.Net.HttpStatusCode.BadRequest => string.IsNullOrWhiteSpace(serverMessage) ? "Die Exportparameter sind ungültig." : serverMessage,
                _ => "Der zentrale PDF-Export konnte nicht erzeugt werden. Bitte versuchen Sie es später erneut."
            };
        }

        private static string ExtractExportPdfDiagnostic(string responseBody)
        {
            try
            {
                using var document = JsonDocument.Parse(responseBody);
                var root = document.RootElement;
                var message = root.TryGetProperty("message", out var m) ? m.GetString() : null;
                var detail = root.TryGetProperty("detail", out var d) ? d.GetString() : null;
                return TruncateSafe(string.Join(" | ", new[] { message, detail }.Where(value => !string.IsNullOrWhiteSpace(value))), 500);
            }
            catch { return TruncateSafe(responseBody, 500); }
        }

        // Local small helpers to avoid depending on ViewModel helpers
        private static string TruncateSafe(string? s, int max = 120)
        {
            if (s == null) return "null";
            var single = s.Replace('\n', ' ').Replace('\r', ' ');
            if (single.Length <= max) return single;
            return single.Substring(0, max) + "...";
        }

        private static string FormatDictSample(System.Collections.Generic.IDictionary<string, string> dict)
        {
            if (dict == null) return "{}";
            try
            {
                var parts = dict.Take(12).Select(kv => kv.Key + "=" + TruncateSafe(kv.Value, 120));
                return "{" + string.Join(", ", parts) + (dict.Count > 12 ? ", ..." : string.Empty) + "}";
            }
            catch
            {
                return "{}";
            }
        }

        // Try to unwrap JsonElement into a stable Dictionary<string,string>
        private static System.Collections.Generic.Dictionary<string, string> UnwrapJsonElementToDictionary(System.Text.Json.JsonElement je)
        {
            var dict = new System.Collections.Generic.Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);

            if (je.ValueKind == System.Text.Json.JsonValueKind.Object)
            {
                foreach (var p in je.EnumerateObject())
                {
                    try
                    {
                        if (p.Value.ValueKind == System.Text.Json.JsonValueKind.String)
                            dict[p.Name] = p.Value.GetString() ?? string.Empty;
                        else if (p.Value.ValueKind == System.Text.Json.JsonValueKind.Number)
                            dict[p.Name] = p.Value.ToString();
                        else if (p.Value.ValueKind == System.Text.Json.JsonValueKind.True)
                            dict[p.Name] = "Ja";
                        else if (p.Value.ValueKind == System.Text.Json.JsonValueKind.False)
                            dict[p.Name] = "Nein";
                        else if (p.Value.ValueKind == System.Text.Json.JsonValueKind.Object)
                        {
                            // nested object: flatten by json-stringifying
                            dict[p.Name] = p.Value.ToString();
                        }
                        else if (p.Value.ValueKind == System.Text.Json.JsonValueKind.Array)
                        {
                            // arrays: stringify
                            dict[p.Name] = p.Value.ToString();
                        }
                        else
                            dict[p.Name] = p.Value.ToString();
                    }
                    catch
                    {
                        dict[p.Name] = p.Value.ToString();
                    }
                }

                // Special-case: single-wrapper keys like { "value": "{...}" }
                if (dict.Count == 1 && dict.ContainsKey("value"))
                {
                    var inner = dict["value"] ?? string.Empty;
                    var trimmed = inner.Trim();
                    if ((trimmed.StartsWith("{") && trimmed.EndsWith("}")) || (trimmed.StartsWith("[") && trimmed.EndsWith("]")))
                    {
                        // try parse inner JSON
                        try
                        {
                            using var doc = System.Text.Json.JsonDocument.Parse(trimmed);
                            var root = doc.RootElement;
                            if (root.ValueKind == System.Text.Json.JsonValueKind.Object)
                            {
                                var innerDict = new System.Collections.Generic.Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                                foreach (var ip in root.EnumerateObject())
                                {
                                    try
                                    {
                                        if (ip.Value.ValueKind == System.Text.Json.JsonValueKind.String)
                                            innerDict[ip.Name] = ip.Value.GetString() ?? string.Empty;
                                        else
                                            innerDict[ip.Name] = ip.Value.ToString();
                                    }
                                    catch
                                    {
                                        innerDict[ip.Name] = ip.Value.ToString();
                                    }
                                }

                                // replace wrapper with inner properties
                                return innerDict;
                            }
                        }
                        catch
                        {
                            // ignore parse errors and keep original
                        }
                    }
                }

                return dict;
            }

            if (je.ValueKind == System.Text.Json.JsonValueKind.String)
            {
                var raw = je.GetString() ?? string.Empty;
                var trimmed = raw.Trim();
                if ((trimmed.StartsWith("{") && trimmed.EndsWith("}")) || (trimmed.StartsWith("[") && trimmed.EndsWith("]")))
                {
                    try
                    {
                        using var doc = System.Text.Json.JsonDocument.Parse(trimmed);
                        var root = doc.RootElement;
                        if (root.ValueKind == System.Text.Json.JsonValueKind.Object)
                        {
                            var innerDict = new System.Collections.Generic.Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                            foreach (var ip in root.EnumerateObject())
                            {
                                try
                                {
                                    if (ip.Value.ValueKind == System.Text.Json.JsonValueKind.String)
                                        innerDict[ip.Name] = ip.Value.GetString() ?? string.Empty;
                                    else
                                        innerDict[ip.Name] = ip.Value.ToString();
                                }
                                catch
                                {
                                    innerDict[ip.Name] = ip.Value.ToString();
                                }
                            }

                            return innerDict;
                        }
                    }
                    catch
                    {
                        // fall through
                    }
                }

                // fallback: single value
                return new System.Collections.Generic.Dictionary<string, string>(StringComparer.OrdinalIgnoreCase) { ["value"] = raw };
            }

            // arrays or other kinds: return as single 'value'
            return new System.Collections.Generic.Dictionary<string, string>(StringComparer.OrdinalIgnoreCase) { ["value"] = je.ToString() };
        }

        public Task<List<MitgliedRecord>> GetMitgliederAsync() => ExecuteAsync(
            "GetMitgliederAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client.From<MitgliedRecord>().Get();
                var members = response?.Models?
                    .OrderBy(x => x.Name ?? string.Empty, StringComparer.CurrentCultureIgnoreCase)
                    .ThenBy(x => x.Vorname ?? string.Empty, StringComparer.CurrentCultureIgnoreCase)
                    .ThenBy(x => x.Email ?? string.Empty, StringComparer.CurrentCultureIgnoreCase)
                    .ToList()

                    ?? new List<MitgliedRecord>();

                await ApplyAppUserRolesAsync(client, members);
                return members
                    .Where(OperationalDataFilter.IsOperationalMember)
                    .ToList();
            },
            new List<MitgliedRecord>());

        public Task<List<MitgliedRecord>> GetMitgliederForSearchAsync() => ExecuteAsync(
            "GetMitgliederForSearchAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client.From<MitgliedRecord>().Get();
                var members = response?.Models?
                    .OrderBy(x => x.Name ?? string.Empty, StringComparer.CurrentCultureIgnoreCase)
                    .ThenBy(x => x.Vorname ?? string.Empty, StringComparer.CurrentCultureIgnoreCase)
                    .ThenBy(x => x.Email ?? string.Empty, StringComparer.CurrentCultureIgnoreCase)
                    .ToList()
                    ?? new List<MitgliedRecord>();

                await ApplyAppUserRolesAsync(client, members);
                return members;
            },
            new List<MitgliedRecord>());

        public Task<List<VereinsfunktionRecord>> GetVereinsfunktionenAsync() => ExecuteAsync("GetVereinsfunktionenAsync", async () =>
            (await (await EnsureClientAsync()).From<VereinsfunktionRecord>().Get()).Models?.OrderBy(x => x.Bezeichnung, StringComparer.CurrentCultureIgnoreCase).ToList() ?? new List<VereinsfunktionRecord>(), new List<VereinsfunktionRecord>());
        public Task<List<VereinsfunktionBesetzungRecord>> GetVereinsfunktionBesetzungenAsync() => ExecuteAsync("GetVereinsfunktionBesetzungenAsync", async () =>
            (await (await EnsureClientAsync()).From<VereinsfunktionBesetzungRecord>().Get()).Models?.OrderByDescending(x => x.GueltigAb).ThenBy(x => x.SortOrder).ToList() ?? new List<VereinsfunktionBesetzungRecord>(), new List<VereinsfunktionBesetzungRecord>());
        public Task<List<VereinsfunktionVertretungRecord>> GetVereinsfunktionVertretungenAsync() => ExecuteAsync("GetVereinsfunktionVertretungenAsync", async () =>
            (await (await EnsureClientAsync()).From<VereinsfunktionVertretungRecord>().Get()).Models?.OrderByDescending(x => x.GueltigAb).ToList() ?? new List<VereinsfunktionVertretungRecord>(), new List<VereinsfunktionVertretungRecord>());
        public Task<List<VereinsfunktionVerwendungRecord>> GetVereinsfunktionVerwendungenAsync() => ExecuteAsync("GetVereinsfunktionVerwendungenAsync", async () =>
            (await (await EnsureClientAsync()).From<VereinsfunktionVerwendungRecord>().Get()).Models?.OrderBy(x => x.Verwendungszweck).ThenBy(x => x.SortOrder).ToList() ?? new List<VereinsfunktionVerwendungRecord>(), new List<VereinsfunktionVerwendungRecord>());

        public Task<VereinsfunktionRecord?> SaveVereinsfunktionAsync(VereinsfunktionRecord record) => ExecuteAsync("SaveVereinsfunktionAsync", async () =>
        {
            var client = await EnsureClientAsync();
            var response = record.Id > 0 ? await client.From<VereinsfunktionRecord>().Where(x => x.Id == record.Id).Update(record) : await client.From<VereinsfunktionRecord>().Insert(record);
            return response.Models?.FirstOrDefault();
        }, null);
        public Task<VereinsfunktionBesetzungRecord?> SaveVereinsfunktionBesetzungAsync(VereinsfunktionBesetzungRecord record) => ExecuteAsync("SaveVereinsfunktionBesetzungAsync", async () =>
        {
            var client = await EnsureClientAsync();
            var response = record.Id > 0 ? await client.From<VereinsfunktionBesetzungRecord>().Where(x => x.Id == record.Id).Update(record) : await client.From<VereinsfunktionBesetzungRecord>().Insert(record);
            return response.Models?.FirstOrDefault();
        }, null);
        public Task<VereinsfunktionVertretungRecord?> SaveVereinsfunktionVertretungAsync(VereinsfunktionVertretungRecord record) => ExecuteAsync("SaveVereinsfunktionVertretungAsync", async () =>
        {
            var client = await EnsureClientAsync();
            var response = record.Id > 0 ? await client.From<VereinsfunktionVertretungRecord>().Where(x => x.Id == record.Id).Update(record) : await client.From<VereinsfunktionVertretungRecord>().Insert(record);
            return response.Models?.FirstOrDefault();
        }, null);
        public Task<VereinsfunktionVerwendungRecord?> SaveVereinsfunktionVerwendungAsync(VereinsfunktionVerwendungRecord record) => ExecuteAsync("SaveVereinsfunktionVerwendungAsync", async () =>
        {
            var client = await EnsureClientAsync();
            var response = record.Id > 0 ? await client.From<VereinsfunktionVerwendungRecord>().Where(x => x.Id == record.Id).Update(record) : await client.From<VereinsfunktionVerwendungRecord>().Insert(record);
            return response.Models?.FirstOrDefault();
        }, null);
        public Task<bool> DeleteVereinsfunktionVerwendungAsync(long id) => ExecuteAsync("DeleteVereinsfunktionVerwendungAsync", async () =>
        {
            if (id <= 0) return false;
            await (await EnsureClientAsync()).From<VereinsfunktionVerwendungRecord>().Where(x => x.Id == id).Delete();
            return true;
        }, false);

        public Task<ImpressumInfo> GetImpressumInfoAsync() => ExecuteAsync(
            "GetImpressumInfoAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var info = new ImpressumInfo { Vereinskonfiguration = await GetAktiveVereinskonfigurationAsync() };
                var contacts = await client.Rpc<List<ImpressumKontaktRecord>>("impressum_kontakte", new { })
                    ?? new List<ImpressumKontaktRecord>();
                foreach (var contact in contacts)
                {
                    var item = CreateImpressumKontaktItem(contact);
                    if (contact.IstHauptkontakt) { info.Verantwortliche.Add(item); continue; }
                    var group = info.Kontaktgruppen.FirstOrDefault(x => x.Schluessel == contact.GruppenSchluessel);
                    if (group == null) { group = new ImpressumKontaktGruppe { Schluessel = contact.GruppenSchluessel, Bezeichnung = contact.GruppenBezeichnung, SortOrder = contact.GruppenSortOrder }; info.Kontaktgruppen.Add(group); }
                    group.Kontakte.Add(item);
                }
                info.Kontaktgruppen = info.Kontaktgruppen.OrderBy(x => x.SortOrder).ThenBy(x => x.Bezeichnung, StringComparer.CurrentCultureIgnoreCase).ToList();

                return info;
            },
            new ImpressumInfo());

        public Task<MitgliedRecord?> GetMitgliedByIdAsync(int mitgliedId) => ExecuteAsync<MitgliedRecord?>(
            "GetMitgliedByIdAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client
                    .From<MitgliedRecord>()
                    .Where(x => x.Id == mitgliedId)
                    .Get();

                var member = response?.Models?.FirstOrDefault();
                return await ApplyAppUserRoleAsync(client, member);
            },
            null);

        public Task<List<RfidScanContextRecord>> GetRfidScanContextRecordsAsync() => ExecuteAsync(
            "GetRfidScanContextRecordsAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var resp = await client.From<RfidScanContextRecord>().Get();
                return resp?.Models?.ToList() ?? new List<RfidScanContextRecord>();
            },
            new List<RfidScanContextRecord>());

        public Task<MitgliedGesetzlicherVertreterRecord?> GetAktivenGesetzlichenVertreterAsync(int minderjaehrigesMitgliedId, DateTime? stichtag = null) => ExecuteAsync<MitgliedGesetzlicherVertreterRecord?>(
            "GetAktivenGesetzlichenVertreterAsync",
            async () =>
            {
                if (minderjaehrigesMitgliedId <= 0)
                    return null;

                var client = await EnsureClientAsync();
                var response = await client
                    .From<MitgliedGesetzlicherVertreterRecord>()
                    .Where(x => x.MinderjaehrigesMitgliedId == minderjaehrigesMitgliedId)
                    .Get();

                return ResolveAktivenGesetzlichenVertreter(response?.Models, stichtag);
            },
            null);

        public Task<MitgliedGesetzlicherVertreterRecord?> SaveGesetzlichenVertreterAsync(GesetzlicherVertreterSaveRequest request) => ExecuteAsync<MitgliedGesetzlicherVertreterRecord?>(
            "SaveGesetzlichenVertreterAsync",
            async () =>
            {
                if (request == null)
                    return null;

                var minderjaehrigesMitgliedId = request.MinderjaehrigesMitgliedId;
                var vertreterMitgliedId = request.VertreterMitgliedId;
                if (minderjaehrigesMitgliedId <= 0 || vertreterMitgliedId <= 0 || minderjaehrigesMitgliedId == vertreterMitgliedId)
                    return null;

                var minderjaehrigesMitglied = await GetMitgliedByIdAsync(minderjaehrigesMitgliedId);
                var vertreterMitglied = await GetMitgliedByIdAsync(vertreterMitgliedId);
                if (minderjaehrigesMitglied == null || vertreterMitglied == null)
                    return null;

                var client = await EnsureClientAsync();
                var normalizedGueltigAb = NormalizeDate(request.GueltigAb) ?? DateTime.Today;
                var normalizedBemerkung = CleanOptionalText(request.Bemerkung);
                var existingResponse = await client
                    .From<MitgliedGesetzlicherVertreterRecord>()
                    .Where(x => x.MinderjaehrigesMitgliedId == minderjaehrigesMitgliedId)
                    .Get();
                var current = ResolveAktivenGesetzlichenVertreter(existingResponse?.Models, normalizedGueltigAb);

                if (current != null && current.VertreterMitgliedId == vertreterMitgliedId)
                {
                    await client
                        .From<MitgliedGesetzlicherVertreterRecord>()
                        .Where(x => x.Id == current.Id)
                        .Set(x => x.GueltigAb, normalizedGueltigAb)
                        .Set(x => x.Bemerkung, normalizedBemerkung)
                        .Update();
                }
                else
                {
                    if (current != null)
                    {
                        var gueltigBis = normalizedGueltigAb > current.GueltigAb.Date
                            ? normalizedGueltigAb.AddDays(-1)
                            : current.GueltigAb.Date;

                        await client
                            .From<MitgliedGesetzlicherVertreterRecord>()
                            .Where(x => x.Id == current.Id)
                            .Set(x => x.GueltigBis, gueltigBis)
                            .Update();
                    }

                    await client
                        .From<MitgliedGesetzlicherVertreterInsertRecord>()
                        .Insert(new MitgliedGesetzlicherVertreterInsertRecord
                        {
                            MinderjaehrigesMitgliedId = minderjaehrigesMitgliedId,
                            VertreterMitgliedId = vertreterMitgliedId,
                            GueltigAb = normalizedGueltigAb,
                            GueltigBis = null,
                            Bemerkung = normalizedBemerkung,
                            // Die produktive Tabelle verlangt explizite Meta-Zeitstempel.
                            // Ein null-Wert würde den Datenbank-Default beim PostgREST-Insert
                            // überschreiben und den gesamten Dokument-Flow abbrechen.
                            CreatedAt = DateTime.UtcNow,
                            UpdatedAt = DateTime.UtcNow
                        });
                }

                var reloadResponse = await client
                    .From<MitgliedGesetzlicherVertreterRecord>()
                    .Where(x => x.MinderjaehrigesMitgliedId == minderjaehrigesMitgliedId)
                    .Get();
                return ResolveAktivenGesetzlichenVertreter(reloadResponse?.Models, normalizedGueltigAb);
            },
            null);

        public Task<GesetzlicherVertreterAufloesung> ResolveGesetzlicherVertreterAsync(int mitgliedId, DateTime? stichtag = null) => ExecuteAsync(
            "ResolveGesetzlicherVertreterAsync",
            async () =>
            {
                var member = await GetMitgliedByIdAsync(mitgliedId);
                if (member == null)
                    return GesetzlicherVertreterResolver.Resolve(null, null, null, stichtag);

                var relation = await GetAktivenGesetzlichenVertreterAsync(mitgliedId, stichtag);
                var vertreter = relation?.VertreterMitgliedId is > 0 and <= int.MaxValue
                    ? await GetMitgliedByIdAsync((int)relation.VertreterMitgliedId)
                    : null;

                return GesetzlicherVertreterResolver.Resolve(member, relation, vertreter, stichtag);
            },
            GesetzlicherVertreterResolver.Resolve(null, null, null, stichtag));

        public Task<VereinskonfigurationRecord?> GetAktiveVereinskonfigurationAsync() => ExecuteAsync<VereinskonfigurationRecord?>(
            "GetAktiveVereinskonfigurationAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client
                    .From<VereinskonfigurationRecord>()
                    .Where(x => x.Aktiv == true)
                    .Get();

                return response?.Models?
                    .OrderByDescending(x => x.UpdatedAt ?? x.CreatedAt ?? DateTime.MinValue)
                    .ThenByDescending(x => x.Id)
                    .FirstOrDefault();
            },
            null);

        public Task<VereinskonfigurationRecord?> SaveAktiveVereinskonfigurationAsync(VereinskonfigurationRecord vereinskonfiguration) => ExecuteAsync<VereinskonfigurationRecord?>(
            "SaveAktiveVereinskonfigurationAsync",
            async () =>
            {
                if (vereinskonfiguration == null)
                    throw new ArgumentNullException(nameof(vereinskonfiguration));

                var client = await EnsureClientAsync();
                var normalized = new VereinskonfigurationRecord
                {
                    Id = vereinskonfiguration.Id,
                    Vereinsname = CleanOptionalText(vereinskonfiguration.Vereinsname),
                    Kurzname = CleanOptionalText(vereinskonfiguration.Kurzname),
                    Registerangabe = CleanOptionalText(vereinskonfiguration.Registerangabe),
                    Strasse = CleanOptionalText(vereinskonfiguration.Strasse),
                    Plz = CleanOptionalText(vereinskonfiguration.Plz),
                    Ort = CleanOptionalText(vereinskonfiguration.Ort),
                    StandardEmail = CleanOptionalText(vereinskonfiguration.StandardEmail),
                    StandardTelefon = CleanOptionalText(vereinskonfiguration.StandardTelefon),
                    Website = CleanOptionalText(vereinskonfiguration.Website),
                    Aktiv = true,
                    Kontoinhaber = CleanOptionalText(vereinskonfiguration.Kontoinhaber),
                    Bankname = CleanOptionalText(vereinskonfiguration.Bankname),
                    Iban = CleanOptionalText(vereinskonfiguration.Iban),
                    Bic = CleanOptionalText(vereinskonfiguration.Bic),
                    VerwendungszweckMitgliedsantrag = CleanOptionalText(vereinskonfiguration.VerwendungszweckMitgliedsantrag),
                    VerwendungszweckPachtvertrag = CleanOptionalText(vereinskonfiguration.VerwendungszweckPachtvertrag),
                    DokumentOrt = CleanOptionalText(vereinskonfiguration.DokumentOrt),
                    StandardHinweistext = CleanOptionalText(vereinskonfiguration.StandardHinweistext),
                    DatenschutzText = CleanOptionalText(vereinskonfiguration.DatenschutzText),
                    DatenschutzVersion = CleanOptionalText(vereinskonfiguration.DatenschutzVersion),
                    DatenschutzStand = NormalizeDate(vereinskonfiguration.DatenschutzStand)
                };

                var response = await client
                    .From<VereinskonfigurationRecord>()
                    .Where(x => x.Aktiv == true)
                    .Get();

                var existing = response?.Models?
                    .OrderByDescending(x => x.UpdatedAt ?? x.CreatedAt ?? DateTime.MinValue)
                    .ThenByDescending(x => x.Id)
                    .FirstOrDefault();

                if (existing == null)
                {
                    var insertResponse = await client
                        .From<VereinskonfigurationRecord>()
                        .Insert(normalized);

                    return insertResponse?.Models?.FirstOrDefault() ?? normalized;
                }

                await client
                    .From<VereinskonfigurationRecord>()
                    .Where(x => x.Id == existing.Id)
                    .Set(x => x.Vereinsname, normalized.Vereinsname)
                    .Set(x => x.Kurzname, normalized.Kurzname)
                    .Set(x => x.Registerangabe, normalized.Registerangabe)
                    .Set(x => x.Strasse, normalized.Strasse)
                    .Set(x => x.Plz, normalized.Plz)
                    .Set(x => x.Ort, normalized.Ort)
                    .Set(x => x.StandardEmail, normalized.StandardEmail)
                    .Set(x => x.StandardTelefon, normalized.StandardTelefon)
                    .Set(x => x.Website, normalized.Website)
                    .Set(x => x.Aktiv, true)
                    .Set(x => x.Kontoinhaber, normalized.Kontoinhaber)
                    .Set(x => x.Bankname, normalized.Bankname)
                    .Set(x => x.Iban, normalized.Iban)
                    .Set(x => x.Bic, normalized.Bic)
                    .Set(x => x.VerwendungszweckMitgliedsantrag, normalized.VerwendungszweckMitgliedsantrag)
                    .Set(x => x.VerwendungszweckPachtvertrag, normalized.VerwendungszweckPachtvertrag)
                    .Set(x => x.DokumentOrt, normalized.DokumentOrt)
                    .Set(x => x.StandardHinweistext, normalized.StandardHinweistext)
                    .Set(x => x.DatenschutzText, normalized.DatenschutzText)
                    .Set(x => x.DatenschutzVersion, normalized.DatenschutzVersion)
                    .Set(x => x.DatenschutzStand, normalized.DatenschutzStand)
                    .Update();

                var reloadResponse = await client
                    .From<VereinskonfigurationRecord>()
                    .Where(x => x.Id == existing.Id)
                    .Get();

                return reloadResponse?.Models?.FirstOrDefault() ?? normalized;
            },
            null);

        public Task<MitgliedRecord?> CreateMitgliedAsync(MemberDTO dto) => ExecuteAsync<MitgliedRecord?>(
            "CreateMitgliedAsync",
            async () =>
            {
                if (dto == null || string.IsNullOrWhiteSpace(dto.Vorname) || string.IsNullOrWhiteSpace(dto.Nachname))
                    return null;

                if (dto.IstHauptmitglied && !MemberDTO.HauptmitgliedArbeitsstundenAltersregelTypOptions.Contains(dto.ArbeitsstundenAltersregelTyp, StringComparer.Ordinal))
                    return null;

                var client = await EnsureClientAsync();
                var insertRecord = new MitgliedInsertRecord
                {
                    Vorname = dto.Vorname.Trim(),
                    Name = dto.Nachname.Trim(),
                    Adresse = CleanOptionalText(dto.Strasse),
                    Plz = CleanOptionalText(dto.PLZ),
                    Ort = CleanOptionalText(dto.Ort),
                    Telefon = CleanOptionalText(dto.Telefon),
                    Handy = CleanOptionalText(dto.Mobilnummer),
                    Email = CleanOptionalText(dto.Email),
                    Geburtsdatum = dto.Geburtsdatum,
                    Bemerkung = CleanOptionalText(dto.Bemerkungen),
                    WhatsappEinwilligung = dto.WhatsappEinwilligung,
                    EmailRechnungEinwilligung = dto.EmailRechnungEinwilligung,
                    EmailInfoEinwilligung = dto.EmailInfoEinwilligung,
                    ArbeitsstundenAltersregelTyp = dto.IstHauptmitglied ? dto.ArbeitsstundenAltersregelTyp : "keine",
                    MitgliedSeit = dto.MitgliedSeit,
                    MitgliedEnde = dto.MitgliedEnde,
                    Aktiv = dto.Aktiv,
                    AufnahmeStatus = "aufgenommen"
                };

                await client.From<MitgliedInsertRecord>().Insert(insertRecord);

                var response = await client
                    .From<MitgliedRecord>()
                    .Where(x => x.Vorname == insertRecord.Vorname)
                    .Where(x => x.Name == insertRecord.Name)
                    .Get();

                var created = response?.Models?
                    .Where(x => string.Equals(CleanRequiredText(x.Vorname), insertRecord.Vorname, StringComparison.CurrentCulture))
                    .Where(x => string.Equals(CleanRequiredText(x.Name), insertRecord.Name, StringComparison.CurrentCulture))
                    .Where(x => string.Equals(CleanOptionalText(x.Email), insertRecord.Email, StringComparison.CurrentCulture))
                    .OrderByDescending(x => x.Id)
                    .FirstOrDefault();

                return await ApplyAppUserRoleAsync(client, created);
            },
            null);

        [Obsolete("Der nicht vorhandene Endpunkt kgv-send-membership-documents wurde stillgelegt. Bitte SendMitgliedVereinsunterlagenDigitalAsync verwenden.")]
        public Task<MitgliedRegelwerkeVersandResult> SendMitgliedRegelwerkeAsync(int mitgliedId) =>
            Task.FromResult(MitgliedRegelwerkeVersandResult.Fail(
                "Der frühere Regelwerkversand wurde stillgelegt. Bitte den Versand der Vereinsunterlagen verwenden.",
                "REGELWERKE_VERSAND_DECOMMISSIONED"));

        public Task<bool> UpdateMitgliedAsync(MemberDTO dto, string userId) => ExecuteAsync(
            "UpdateMitgliedAsync",
            async () =>
            {
                if (dto == null || dto.Id <= 0)
                    return false;

                if (!Guid.TryParse(userId, out var userGuid))
                    return false;

                var existing = await GetMitgliedByIdAsync(dto.Id);
                if (existing == null || existing.LockedByUserId != userGuid)
                    return false;

                if (NormalizeDate(dto.MitgliedEnde) != NormalizeDate(existing.MitgliedEnde))
                    return false;

                if (dto.IstHauptmitglied && !MemberDTO.HauptmitgliedArbeitsstundenAltersregelTypOptions.Contains(dto.ArbeitsstundenAltersregelTyp, StringComparer.Ordinal))
                    return false;

                var client = await EnsureClientAsync();
                var result = await client
                    .From<MitgliedRecord>()
                    .Where(x => x.Id == dto.Id)
                    .Set(x => x.Vorname, CleanRequiredText(dto.Vorname))
                    .Set(x => x.Name, CleanRequiredText(dto.Nachname))
                    .Set(x => x.Email, existing.AuthUserId.HasValue ? existing.Email : CleanOptionalText(dto.Email))
                    .Set(x => x.Geburtsdatum, NormalizeDate(dto.Geburtsdatum))
                    .Set(x => x.Adresse, CleanOptionalText(dto.Strasse))
                    .Set(x => x.Plz, CleanOptionalText(dto.PLZ))
                    .Set(x => x.Ort, CleanOptionalText(dto.Ort))
                    .Set(x => x.Telefon, CleanOptionalText(dto.Telefon))
                    .Set(x => x.Handy, CleanOptionalText(dto.Mobilnummer))
                    .Set(x => x.Bemerkung, CleanOptionalText(dto.Bemerkungen))
                    .Set(x => x.WhatsappEinwilligung, dto.WhatsappEinwilligung)
                    .Set(x => x.EmailRechnungEinwilligung, dto.EmailRechnungEinwilligung)
                    .Set(x => x.EmailInfoEinwilligung, dto.EmailInfoEinwilligung)
                    .Set(x => x.ArbeitsstundenAltersregelTyp, dto.IstHauptmitglied ? dto.ArbeitsstundenAltersregelTyp : existing.ArbeitsstundenAltersregelTyp)
                    .Set(x => x.MitgliedSeit, NormalizeDate(dto.MitgliedSeit))
                    .Update();

                return result?.Models?.Count > 0;
            },
            false);

        public async Task<MembershipEndResult> EndMembershipAsync(int mainMemberId, MembershipEndDecision? secondaryDecision, string reason)
        {
            if (mainMemberId <= 0)
                return MembershipEndResult.Failure("Hauptmitglied ist ungültig.");
            if (string.IsNullOrWhiteSpace(reason))
                return MembershipEndResult.Failure("Für die formelle Beendigung ist eine Begründung erforderlich.");

            try
            {
                var accessToken = await _authService.GetAccessTokenAsync();
                using var request = new HttpRequestMessage(HttpMethod.Post, BuildPostgrestUri("rpc/end_membership"));
                request.Headers.Add("apikey", _publishableKey);
                request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", string.IsNullOrWhiteSpace(accessToken) ? _publishableKey : accessToken);
                request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
                request.Content = new StringContent(
                    JsonSerializer.Serialize(new
                    {
                        p_main_member_id = mainMemberId,
                        p_secondary_decision = secondaryDecision switch
                        {
                            MembershipEndDecision.EndSecondaryMember => "end_secondary",
                            MembershipEndDecision.PromoteSecondaryMember => "promote_secondary",
                            _ => null
                        },
                        p_begruendung = reason.Trim()
                    }),
                    Encoding.UTF8,
                    "application/json");

                using var response = await _documentUploadHttpClient.SendAsync(request);
                var responseBody = await response.Content.ReadAsStringAsync();
                if (!response.IsSuccessStatusCode)
                {
                    _logger?.LogWarning(
                        "EndMembershipAsync HTTP RPC failed. Status={StatusCode} Content={Content}",
                        (int)response.StatusCode,
                        responseBody);
                    return MembershipEndResult.Failure(
                        ExtractMembershipEndHttpErrorMessage(responseBody)
                        ?? "Die Mitgliedschaft konnte nicht beendet werden.");
                }

                using var document = JsonDocument.Parse(responseBody);
                var result = document.RootElement.ValueKind == JsonValueKind.Array
                    ? document.RootElement.EnumerateArray().FirstOrDefault()
                    : default;
                if (result.ValueKind != JsonValueKind.Object)
                    return MembershipEndResult.Failure("Die Mitgliedschaft konnte nicht beendet werden.");

                var message = GetMembershipEndJsonString(result, "message") ?? "Mitgliedschaft konnte nicht beendet werden.";
                if (!GetMembershipEndJsonBoolean(result, "success"))
                    return MembershipEndResult.Failure(message);

                return MembershipEndResult.SuccessResult(
                    message,
                    MapMembershipEndMember(GetMembershipEndJsonValue(result, "updated_main_member")),
                    MapMembershipEndMember(GetMembershipEndJsonValue(result, "updated_secondary_member")),
                    MapMembershipEndDecision(GetMembershipEndJsonString(result, "secondary_decision")));
            }
            catch (Exception ex)
            {
                _logger?.LogError(ex, "EndMembershipAsync failed.");
                return MembershipEndResult.Failure(
                    string.IsNullOrWhiteSpace(ex.Message)
                        ? "Die Mitgliedschaft konnte nicht beendet werden."
                        : ex.Message);
            }
        }

        private static string? ExtractMembershipEndHttpErrorMessage(string responseBody)
        {
            if (string.IsNullOrWhiteSpace(responseBody))
                return null;

            try
            {
                using var document = JsonDocument.Parse(responseBody);
                return document.RootElement.ValueKind == JsonValueKind.Object
                    ? GetMembershipEndJsonString(document.RootElement, "message")
                    : null;
            }
            catch (JsonException)
            {
                return null;
            }
        }

        private static MembershipEndDecision? MapMembershipEndDecision(string? decision)
            => decision switch
            {
                "end_secondary" => MembershipEndDecision.EndSecondaryMember,
                "promote_secondary" => MembershipEndDecision.PromoteSecondaryMember,
                _ => null
            };

        private static MitgliedRecord? MapMembershipEndMember(JsonElement member)
        {
            if (member.ValueKind is JsonValueKind.Null or JsonValueKind.Undefined || member.ValueKind != JsonValueKind.Object)
                return null;

            return new MitgliedRecord
            {
                Id = GetMembershipEndJsonInt32(member, "id"),
                Email = GetMembershipEndJsonString(member, "email"),
                Vorname = GetMembershipEndJsonString(member, "vorname"),
                Name = GetMembershipEndJsonString(member, "name"),
                Role = GetMembershipEndJsonString(member, "role"),
                AuthUserId = GetMembershipEndJsonGuid(member, "auth_user_id"),
                Geburtsdatum = GetMembershipEndJsonDateTime(member, "geburtsdatum"),
                Adresse = GetMembershipEndJsonString(member, "adresse"),
                Plz = GetMembershipEndJsonString(member, "plz"),
                Ort = GetMembershipEndJsonString(member, "ort"),
                Telefon = GetMembershipEndJsonString(member, "telefon"),
                Handy = GetMembershipEndJsonString(member, "handy"),
                Bemerkung = GetMembershipEndJsonString(member, "bemerkung"),
                WhatsappEinwilligung = GetMembershipEndJsonBoolean(member, "whatsapp_einwilligung"),
                EmailRechnungEinwilligung = GetMembershipEndJsonBoolean(member, "email_rechnung_einwilligung"),
                EmailInfoEinwilligung = GetMembershipEndJsonBoolean(member, "email_info_einwilligung"),
                RegelwerkeVersandtAm = GetMembershipEndJsonDateTime(member, "regelwerke_versandt_am"),
                ArbeitsstundenAltersregelTyp = GetMembershipEndJsonString(member, "arbeitsstunden_altersregel_typ") ?? "keine",
                MitgliedSeit = GetMembershipEndJsonDateTime(member, "mitglied_seit"),
                MitgliedEnde = GetMembershipEndJsonDateTime(member, "mitglied_ende"),
                Aktiv = GetMembershipEndJsonBoolean(member, "aktiv"),
                HauptmitgliedId = GetMembershipEndJsonNullableInt32(member, "hauptmitglied_id"),
                LockedByUserId = GetMembershipEndJsonGuid(member, "lockedbyuserid"),
                LockedAt = GetMembershipEndJsonDateTime(member, "lockat")
            };
        }

        private static JsonElement GetMembershipEndJsonValue(JsonElement element, string propertyName)
            => TryGetMembershipEndJsonProperty(element, propertyName, out var value) ? value : default;

        private static string? GetMembershipEndJsonString(JsonElement element, string propertyName)
        {
            var value = GetMembershipEndJsonValue(element, propertyName);
            return value.ValueKind is JsonValueKind.Null or JsonValueKind.Undefined
                ? null
                : value.ValueKind == JsonValueKind.String ? value.GetString() : value.ToString();
        }

        private static bool GetMembershipEndJsonBoolean(JsonElement element, string propertyName)
        {
            var value = GetMembershipEndJsonValue(element, propertyName);
            return value.ValueKind == JsonValueKind.True
                || value.ValueKind == JsonValueKind.String && bool.TryParse(value.GetString(), out var parsed) && parsed;
        }

        private static int GetMembershipEndJsonInt32(JsonElement element, string propertyName)
            => GetMembershipEndJsonNullableInt32(element, propertyName) ?? 0;

        private static int? GetMembershipEndJsonNullableInt32(JsonElement element, string propertyName)
        {
            var value = GetMembershipEndJsonValue(element, propertyName);
            if (value.ValueKind == JsonValueKind.Number && value.TryGetInt32(out var number))
                return number;

            return value.ValueKind == JsonValueKind.String && int.TryParse(value.GetString(), out var parsed)
                ? parsed
                : null;
        }

        private static Guid? GetMembershipEndJsonGuid(JsonElement element, string propertyName)
            => Guid.TryParse(GetMembershipEndJsonString(element, propertyName), out var value) ? value : null;

        private static DateTime? GetMembershipEndJsonDateTime(JsonElement element, string propertyName)
            => DateTime.TryParse(GetMembershipEndJsonString(element, propertyName), out var value) ? value : null;

        private static bool TryGetMembershipEndJsonProperty(JsonElement element, string propertyName, out JsonElement value)
        {
            if (element.ValueKind == JsonValueKind.Object)
            {
                foreach (var property in element.EnumerateObject())
                {
                    if (string.Equals(property.Name, propertyName, StringComparison.OrdinalIgnoreCase))
                    {
                        value = property.Value;
                        return true;
                    }
                }
            }

            value = default;
            return false;
        }

        public Task<bool> GetAllowUserMeterReadingSubmissionsAsync() => ExecuteAsync(
            "GetAllowUserMeterReadingSubmissionsAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client
                    .From<AppSettingRecord>()
                    .Where(x => x.SettingKey == AllowUserMeterReadingSubmissionsSettingKey)
                    .Get();

                return response?.Models?.FirstOrDefault()?.BoolValue ?? false;
            },
            false);

        public Task<bool> SetAllowUserMeterReadingSubmissionsAsync(bool allowed) => ExecuteAsync(
            "SetAllowUserMeterReadingSubmissionsAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client
                    .From<AppSettingRecord>()
                    .Where(x => x.SettingKey == AllowUserMeterReadingSubmissionsSettingKey)
                    .Get();

                var existing = response?.Models?.FirstOrDefault();
                if (existing == null)
                {
                    await client.From<AppSettingRecord>().Insert(new AppSettingRecord
                    {
                        SettingKey = AllowUserMeterReadingSubmissionsSettingKey,
                        BoolValue = allowed,
                        UpdatedAt = DateTime.UtcNow
                    });

                    return true;
                }

                await client
                    .From<AppSettingRecord>()
                    .Where(x => x.SettingKey == AllowUserMeterReadingSubmissionsSettingKey)
                    .Set(x => x.BoolValue, allowed)
                    .Set(x => x.UpdatedAt, DateTime.UtcNow)
                    .Update();

                return true;
            },
            false);

        public Task<bool> GetMeterReadingPhotoRequiredAsync() => ExecuteAsync(
            "GetMeterReadingPhotoRequiredAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client
                    .From<AppSettingRecord>()
                    .Where(x => x.SettingKey == MeterReadingPhotoRequiredSettingKey)
                    .Get();

                // A missing or unavailable configuration must never weaken the production rule.
                return response?.Models?.FirstOrDefault()?.BoolValue ?? true;
            },
            true);

        public Task<UserPermissionSettings?> GetUserPermissionSettingsAsync(int mitgliedId) => ExecuteAsync<UserPermissionSettings?>(
            "GetUserPermissionSettingsAsync",
            async () =>
            {
                try
                {
                    AppLocalFileLog.Info("PermissionSettings.Load.Service", $"Started. MitgliedId={mitgliedId}");

                    if (mitgliedId <= 0)
                    {
                        AppLocalFileLog.Warning("PermissionSettings.Load.Service", $"Aborted because MitgliedId is invalid. MitgliedId={mitgliedId}");
                        return null;
                    }

                    var client = await EnsureClientAsync();
                    var mitglied = await GetMitgliedByIdAsync(mitgliedId);
                    if (mitglied == null)
                    {
                        AppLocalFileLog.Warning("PermissionSettings.Load.Service", $"No member record found. MitgliedId={mitgliedId}");
                        return null;
                    }

                    var appUser = await GetAppUserByMitgliedIdAsync(client, mitgliedId, mitglied.AuthUserId);
                    var role = NormalizeAppUserRole(appUser?.Role);
                    var grantedPermissions = PermissionService.NormalizeStoredPermissions(appUser?.PermissionGrants);
                    var revokedPermissions = PermissionService.NormalizeStoredPermissions(appUser?.PermissionRevocations);

                    AppLocalFileLog.Info(
                        "PermissionSettings.Load.Service",
                        $"Resolved. MitgliedId={mitgliedId}, MemberAuthUserId={mitglied.AuthUserId}, HasAppUserRecord={appUser != null}, AppUserUserId={appUser?.UserId}, Role={role}, PermissionGrants={(long)grantedPermissions}, PermissionRevocations={(long)revokedPermissions}, AppUserUpdatedAt={FormatNullableDateTime(appUser?.UpdatedAt)}");

                    return new UserPermissionSettings
                    {
                        AuthUserId = appUser?.UserId ?? mitglied.AuthUserId,
                        MitgliedId = mitgliedId,
                        Role = role,
                        HasAppUserRecord = appUser != null,
                        UpdatedAt = appUser?.UpdatedAt,
                        GrantedPermissions = grantedPermissions,
                        RevokedPermissions = revokedPermissions
                    };
                }
                catch (Exception ex)
                {
                    AppLocalFileLog.Error("PermissionSettings.Load.Service", $"Failed. MitgliedId={mitgliedId}", ex);
                    throw;
                }
            },
            null);

        public Task<bool> SetAppUserRoleAsync(int mitgliedId, string role) => ExecuteAsync(
            "SetAppUserRoleAsync",
            async () =>
            {
                if (mitgliedId <= 0)
                    return false;

                var client = await EnsureClientAsync();
                var mitglied = await GetMitgliedByIdAsync(mitgliedId);
                if (mitglied == null)
                    return false;

                var appUser = await GetAppUserByMitgliedIdAsync(client, mitgliedId, mitglied.AuthUserId);
                if (appUser == null)
                    return false;

                var normalizedRole = UserRoles.ToStorageValue(UserRoles.Parse(role));

                await client.Rpc("update_app_user_access", new
                {
                    p_user_id = appUser.UserId,
                    p_role = normalizedRole,
                    p_permission_grants = appUser.PermissionGrants ?? 0,
                    p_permission_revocations = appUser.PermissionRevocations ?? 0
                });

                return true;
            },
            false);

        public Task<bool> SetUserPermissionSettingsAsync(int mitgliedId, string role, long grantedPermissions, long revokedPermissions) => ExecuteAsync(
            "SetUserPermissionSettingsAsync",
            async () =>
            {
                try
                {
                    AppLocalFileLog.Info(
                        "PermissionSettings.Save.Service",
                        $"Started. MitgliedId={mitgliedId}, Role={role}, PermissionGrants={grantedPermissions}, PermissionRevocations={revokedPermissions}");

                    if (mitgliedId <= 0)
                    {
                        AppLocalFileLog.Warning("PermissionSettings.Save.Service", $"Aborted because MitgliedId is invalid. MitgliedId={mitgliedId}");
                        return false;
                    }

                    var client = await EnsureClientAsync();
                    var mitglied = await GetMitgliedByIdAsync(mitgliedId);
                    if (mitglied == null)
                    {
                        AppLocalFileLog.Warning("PermissionSettings.Save.Service", $"Aborted because member record could not be loaded. MitgliedId={mitgliedId}");
                        return false;
                    }

                    var appUser = await GetAppUserByMitgliedIdAsync(client, mitgliedId, mitglied.AuthUserId);
                    AppLocalFileLog.Info(
                        "PermissionSettings.Save.Service",
                        $"AppUser lookup completed. MitgliedId={mitgliedId}, MemberAuthUserId={mitglied.AuthUserId}, HasAppUserRecord={appUser != null}, AppUserUserId={appUser?.UserId}, AppUserUpdatedAtBeforeSave={FormatNullableDateTime(appUser?.UpdatedAt)}");

                    if (appUser == null)
                    {
                        _logger?.LogWarning(
                            "SetUserPermissionSettingsAsync aborted because no app_user record could be resolved. MitgliedId={MitgliedId}, AuthUserId={AuthUserId}, Role={Role}, PermissionGrants={PermissionGrants}, PermissionRevocations={PermissionRevocations}",
                            mitgliedId,
                            mitglied.AuthUserId,
                            role,
                            grantedPermissions,
                            revokedPermissions);
                        AppLocalFileLog.Warning(
                            "PermissionSettings.Save.Service",
                            $"Aborted because no app_user record could be resolved. MitgliedId={mitgliedId}, MemberAuthUserId={mitglied.AuthUserId}, Role={role}, PermissionGrants={grantedPermissions}, PermissionRevocations={revokedPermissions}");
                        return false;
                    }

                    var normalizedRole = UserRoles.ToStorageValue(UserRoles.Parse(role));
                    var normalizedGrantedPermissions = (long)PermissionService.NormalizeStoredPermissions(grantedPermissions);
                    var normalizedRevokedPermissions = (long)PermissionService.NormalizeStoredPermissions(revokedPermissions);
                    var previousUpdatedAt = appUser.UpdatedAt;

                    _logger?.LogInformation(
                        "SetUserPermissionSettingsAsync started. MitgliedId={MitgliedId}, AppUserUserId={AppUserUserId}, PreviousUpdatedAt={PreviousUpdatedAt}, Role={Role}, PermissionGrants={PermissionGrants}, PermissionRevocations={PermissionRevocations}",
                        mitgliedId,
                        appUser.UserId,
                        previousUpdatedAt,
                        normalizedRole,
                        normalizedGrantedPermissions,
                        normalizedRevokedPermissions);

                    AppLocalFileLog.Info(
                        "PermissionSettings.Save.Service",
                        $"Update payload prepared. MitgliedId={mitgliedId}, AppUserUserId={appUser.UserId}, Role={normalizedRole}, PermissionGrants={normalizedGrantedPermissions}, PermissionRevocations={normalizedRevokedPermissions}, UpdatedAtBeforeSave={FormatNullableDateTime(previousUpdatedAt)}");

                    await client.Rpc("update_app_user_access", new
                    {
                        p_user_id = appUser.UserId,
                        p_role = normalizedRole,
                        p_permission_grants = normalizedGrantedPermissions,
                        p_permission_revocations = normalizedRevokedPermissions
                    });

                    var persistedAppUser = await GetAppUserByUserIdAsync(client, appUser.UserId);
                    if (persistedAppUser == null)
                    {
                        _logger?.LogError(
                            "SetUserPermissionSettingsAsync failed verification because the updated app_user record could not be reloaded. MitgliedId={MitgliedId}, AppUserUserId={AppUserUserId}",
                            mitgliedId,
                            appUser.UserId);
                        AppLocalFileLog.Error(
                            "PermissionSettings.Save.Service",
                            $"Verification failed because persisted app_user could not be reloaded. MitgliedId={mitgliedId}, AppUserUserId={appUser.UserId}");
                        return false;
                    }

                    var persistedRole = NormalizeAppUserRole(persistedAppUser.Role);
                    var persistedGrantedPermissions = (long)PermissionService.NormalizeStoredPermissions(persistedAppUser.PermissionGrants);
                    var persistedRevokedPermissions = (long)PermissionService.NormalizeStoredPermissions(persistedAppUser.PermissionRevocations);
                    var updatedAtChanged = persistedAppUser.UpdatedAt != previousUpdatedAt;
                    var persistedAsExpected = persistedAppUser.MitgliedId == mitgliedId
                                              && string.Equals(persistedRole, normalizedRole, StringComparison.OrdinalIgnoreCase)
                                              && persistedGrantedPermissions == normalizedGrantedPermissions
                                              && persistedRevokedPermissions == normalizedRevokedPermissions;

                    AppLocalFileLog.Info(
                        "PermissionSettings.Save.Service",
                        $"Verification reloaded persisted app_user. MitgliedId={mitgliedId}, AppUserUserId={persistedAppUser.UserId}, PersistedRole={persistedRole}, PermissionGrants={persistedGrantedPermissions}, PermissionRevocations={persistedRevokedPermissions}, UpdatedAtBeforeSave={FormatNullableDateTime(previousUpdatedAt)}, UpdatedAtAfterSave={FormatNullableDateTime(persistedAppUser.UpdatedAt)}, UpdatedAtChanged={updatedAtChanged}, PersistedAsExpected={persistedAsExpected}");

                    if (!persistedAsExpected || !updatedAtChanged)
                    {
                        _logger?.LogError(
                            "SetUserPermissionSettingsAsync failed verification after update. MitgliedId={MitgliedId}, AppUserUserId={AppUserUserId}, ExpectedRole={ExpectedRole}, PersistedRole={PersistedRole}, ExpectedPermissionGrants={ExpectedPermissionGrants}, PersistedPermissionGrants={PersistedPermissionGrants}, ExpectedPermissionRevocations={ExpectedPermissionRevocations}, PersistedPermissionRevocations={PersistedPermissionRevocations}, PreviousUpdatedAt={PreviousUpdatedAt}, PersistedUpdatedAt={PersistedUpdatedAt}",
                            mitgliedId,
                            appUser.UserId,
                            normalizedRole,
                            persistedRole,
                            normalizedGrantedPermissions,
                            persistedGrantedPermissions,
                            normalizedRevokedPermissions,
                            persistedRevokedPermissions,
                            previousUpdatedAt,
                            persistedAppUser.UpdatedAt);
                        AppLocalFileLog.Error(
                            "PermissionSettings.Save.Service",
                            $"Verification failed after update. MitgliedId={mitgliedId}, AppUserUserId={appUser.UserId}, ExpectedRole={normalizedRole}, PersistedRole={persistedRole}, ExpectedPermissionGrants={normalizedGrantedPermissions}, PersistedPermissionGrants={persistedGrantedPermissions}, ExpectedPermissionRevocations={normalizedRevokedPermissions}, PersistedPermissionRevocations={persistedRevokedPermissions}, UpdatedAtBeforeSave={FormatNullableDateTime(previousUpdatedAt)}, UpdatedAtAfterSave={FormatNullableDateTime(persistedAppUser.UpdatedAt)}");
                        return false;
                    }

                    _logger?.LogInformation(
                        "SetUserPermissionSettingsAsync completed successfully. MitgliedId={MitgliedId}, AppUserUserId={AppUserUserId}, PermissionGrants={PermissionGrants}, PermissionRevocations={PermissionRevocations}, UpdatedAt={UpdatedAt}",
                        mitgliedId,
                        appUser.UserId,
                        persistedGrantedPermissions,
                        persistedRevokedPermissions,
                        persistedAppUser.UpdatedAt);

                    AppLocalFileLog.Info(
                        "PermissionSettings.Save.Service",
                        $"Completed successfully. MitgliedId={mitgliedId}, AppUserUserId={appUser.UserId}, PermissionGrants={persistedGrantedPermissions}, PermissionRevocations={persistedRevokedPermissions}, UpdatedAtBeforeSave={FormatNullableDateTime(previousUpdatedAt)}, UpdatedAtAfterSave={FormatNullableDateTime(persistedAppUser.UpdatedAt)}");

                    return true;
                }
                catch (Exception ex)
                {
                    AppLocalFileLog.Error(
                        "PermissionSettings.Save.Service",
                        $"Failed. MitgliedId={mitgliedId}, Role={role}, PermissionGrants={grantedPermissions}, PermissionRevocations={revokedPermissions}",
                        ex);
                    throw;
                }
            },
            false);
        public Task<ParzelleRecord?> GetParzelleByNumberAsync(string gartenNr) => ExecuteAsync<ParzelleRecord?>(
            "GetParzelleByNumberAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client
                    .From<ParzelleRecord>()
                    .Where(x => x.GartenNr == gartenNr)
                    .Get();

                return response?.Models?.FirstOrDefault();
            },
            null);

        public Task<List<ParzelleRecord>> GetAllParzellenAsync() => ExecuteAsync(
            "GetAllParzellenAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client.From<ParzelleRecord>().Get();

                return response?.Models?
                    .OrderBy(x => GetGartenNrSortKey(x.GartenNr))
                    .ThenBy(x => x.GartenNr, StringComparer.CurrentCultureIgnoreCase)
                    .ToList()
                    ?? new List<ParzelleRecord>();
            },
            new List<ParzelleRecord>());

        public Task<ParzelleDetailDTO?> GetParzelleDetailAsync(int parzelleId) => ExecuteAsync<ParzelleDetailDTO?>(
            "GetParzelleDetailAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client
                    .From<ParzelleRecord>()
                    .Where(x => x.Id == parzelleId)
                    .Get();

                var parzelle = response?.Models?.FirstOrDefault();
                if (parzelle == null)
                    return null;

                var belegung = await GetCurrentBelegungForParzelleAsync(parzelleId);
                MitgliedRecord? mitglied = null;
                if (belegung != null)
                    mitglied = await GetMitgliedByIdAsync(belegung.MitgliedId);

                var stromzaehler = await GetActiveStromzaehlerAsync(parzelleId, DateTime.Today);
                var wasserzaehler = await GetActiveWasserzaehlerAsync(parzelleId, DateTime.Today);
                var stromAblesungen = await GetStromAblesungenAsync(parzelleId);
                var wasserAblesungen = await GetWasserAblesungenAsync(parzelleId);
                var dokumente = await GetParzelleDokumenteAsync(parzelleId);

                return new ParzelleDetailDTO
                {
                    ParzelleId = parzelle.Id,
                    BelegungId = belegung?.Id,
                    GartenNr = parzelle.GartenNr,
                    Anlage = parzelle.Anlage,
                    FlaecheQm = parzelle.FlaecheQm,
                    HatStrom = parzelle.HatStrom,
                    HatWasser = parzelle.HatWasser,
                    RfidStrom = parzelle.RfidStrom,
                    RfidWasser = parzelle.RfidWasser,
                    IstVergeben = belegung != null,
                    MitgliedId = belegung?.MitgliedId,
                    MitgliedName = FormatMemberName(mitglied),
                    MitgliedEmail = mitglied?.Email ?? string.Empty,
                    VonDatum = belegung?.VonDatum,
                    BisDatum = belegung?.BisDatum,
                    AktiverStromzaehler = stromzaehler,
                    AktiverWasserzaehler = wasserzaehler,
                    StromAblesungenCount = stromAblesungen.Count,
                    WasserAblesungenCount = wasserAblesungen.Count,
                    Dokumente = dokumente
                };
            },
            null);

        public Task<bool> UpdateParzelleStammdatenAsync(ParzelleRecord record) => ExecuteAsync(
            "UpdateParzelleStammdatenAsync",
            async () =>
            {
                if (record == null || record.Id <= 0 || string.IsNullOrWhiteSpace(record.GartenNr))
                    return false;

                var client = await EnsureClientAsync();
                await client
                    .From<ParzelleRecord>()
                    .Where(x => x.Id == record.Id)
                    .Set(x => x.GartenNr, record.GartenNr.Trim())
                    .Set(x => x.Anlage, record.Anlage?.Trim() ?? string.Empty)
                    .Set(x => x.FlaecheQm, record.FlaecheQm)
                    .Set(x => x.HatStrom, record.HatStrom)
                    .Set(x => x.HatWasser, record.HatWasser)
                    .Set(x => x.RfidStrom, NormalizeRfidTagUid(record.RfidStrom))
                    .Set(x => x.RfidWasser, NormalizeRfidTagUid(record.RfidWasser))
                    .Update();

                return true;
            },
            false);

        public Task<List<RfidMediumOption>> GetAvailableRfidMediumOptionsForParzelleAsync(int parzelleId) => ExecuteAsync(
            "GetAvailableRfidMediumOptionsForParzelleAsync",
            async () =>
            {
                if (parzelleId <= 0)
                    return new List<RfidMediumOption>();

                var client = await EnsureClientAsync();
                var parzelle = await GetParzelleByIdInternalAsync(client, parzelleId);
                if (parzelle == null)
                    return new List<RfidMediumOption>();

                return await GetAvailableRfidMediumOptionsInternalAsync(parzelle);
            },
            new List<RfidMediumOption>());

        public Task<RfidAssignmentCheckResult> CheckParzelleRfidAssignmentAsync(int parzelleId, string medium, string uid) => ExecuteAsync(
            "CheckParzelleRfidAssignmentAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                return await CheckParzelleRfidAssignmentInternalAsync(client, parzelleId, medium, uid);
            },
            new RfidAssignmentCheckResult
            {
                IsValid = false,
                Message = "Die RFID-Zuordnung konnte aktuell nicht geprüft werden."
            });

        public Task<RfidAssignmentResult> AssignParzelleRfidAsync(int parzelleId, string medium, string uid, bool overwriteExisting = false) => ExecuteAsync(
            "AssignParzelleRfidAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var check = await CheckParzelleRfidAssignmentInternalAsync(client, parzelleId, medium, uid);

                if (!check.IsValid)
                {
                    return new RfidAssignmentResult
                    {
                        Success = false,
                        Message = check.Message,
                        NormalizedUid = check.NormalizedUid
                    };
                }

                if (check.AlreadyAssignedToTarget)
                {
                    return new RfidAssignmentResult
                    {
                        Success = true,
                        Message = check.Message,
                        NormalizedUid = check.NormalizedUid,
                        UpdatedParzelle = await GetParzelleByIdInternalAsync(client, parzelleId)
                    };
                }

                if (check.RequiresOverwriteConfirmation && !overwriteExisting)
                {
                    return new RfidAssignmentResult
                    {
                        Success = false,
                        RequiresOverwriteConfirmation = true,
                        Message = check.Message,
                        NormalizedUid = check.NormalizedUid
                    };
                }

                try
                {
                    await client.Rpc<ParzelleRecord>(
                        "assign_parzelle_rfid",
                        new
                        {
                            p_parzelle_id = parzelleId,
                            p_medium = NormalizeRfidMedium(medium),
                            p_rfid_tag_uid = check.NormalizedUid
                        });
                }
                catch (Exception ex)
                {
                    _logger?.LogWarning(ex, "AssignParzelleRfidAsync RPC failed for parzelle {ParzelleId} and medium {Medium}", parzelleId, medium);

                    var refreshedCheck = await CheckParzelleRfidAssignmentInternalAsync(client, parzelleId, medium, uid);
                    if (refreshedCheck.AlreadyAssignedToTarget)
                    {
                        return new RfidAssignmentResult
                        {
                            Success = true,
                            Message = $"Die RFID {refreshedCheck.NormalizedUid} ist jetzt für {MediumDisplayName(medium)} bei der gewählten Parzelle hinterlegt.",
                            NormalizedUid = refreshedCheck.NormalizedUid,
                            UpdatedParzelle = await GetParzelleByIdInternalAsync(client, parzelleId)
                        };
                    }

                    return new RfidAssignmentResult
                    {
                        Success = false,
                        Message = refreshedCheck.IsValid
                            ? "Die RFID konnte aktuell nicht gespeichert werden. Bitte versuche es erneut."
                            : refreshedCheck.Message,
                        NormalizedUid = refreshedCheck.NormalizedUid
                    };
                }

                var updatedParzelle = await GetParzelleByIdInternalAsync(client, parzelleId);
                return new RfidAssignmentResult
                {
                    Success = true,
                    Message = $"Die RFID {check.NormalizedUid} wurde für {MediumDisplayName(medium)} gespeichert.",
                    NormalizedUid = check.NormalizedUid,
                    UpdatedParzelle = updatedParzelle
                };
            },
            new RfidAssignmentResult
            {
                Success = false,
                Message = "Die RFID konnte aktuell nicht gespeichert werden."
            });

        public Task<List<ZaehlerEichstatusRecord>> GetZaehlerEichstatusAsync() => ExecuteAsync(
            "GetZaehlerEichstatusAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client.From<ZaehlerEichstatusRecord>().Get();

                return response?.Models?
                    .OrderBy(x => x.SortPriority)
                    .ThenBy(x => x.SortDays)
                    .ThenBy(x => x.GartenSortKey, StringComparer.CurrentCultureIgnoreCase)
                    .ThenBy(x => x.AnlageDisplay, StringComparer.CurrentCultureIgnoreCase)
                    .ToList()
                    ?? new List<ZaehlerEichstatusRecord>();
            },
            new List<ZaehlerEichstatusRecord>());

        public Task<RfidScanContextResult> ResolveRfidScanContextAsync(string uid) => ExecuteAsync(
            "ResolveRfidScanContextAsync",
            async () =>
            {
                var normalizedUid = NormalizeRfidTagUid(uid);
                if (normalizedUid == null)
                {
                    return new RfidScanContextResult
                    {
                        State = RfidScanContextState.Unknown,
                        Message = "Bitte eine RFID-UID eingeben.",
                        NormalizedUid = string.Empty
                    };
                }

                var client = await EnsureClientAsync();
                var contexts = await client.Rpc<List<RfidScanContextRecord>>(
                    "resolve_rfid_scan_context", new { p_rfid_tag_uid = normalizedUid });

                var context = contexts?
                    .OrderByDescending(x => x.HasActiveMeter)
                    .FirstOrDefault();

                if (context == null)
                {
                    return new RfidScanContextResult
                    {
                        State = RfidScanContextState.Unknown,
                        Message = $"Für die UID {normalizedUid} wurde kein RFID-Kontext gefunden.",
                        NormalizedUid = normalizedUid
                    };
                }

                var state = context.HasActiveMeter
                    ? RfidScanContextState.KnownWithActiveMeter
                    : RfidScanContextState.KnownWithoutActiveMeter;

                var message = state == RfidScanContextState.KnownWithActiveMeter
                    ? $"RFID-Kontext für {context.ParzelleDisplayName} mit aktivem {context.MediumDisplay.ToLowerInvariant()}zähler geladen."
                    : $"RFID-Kontext für {context.ParzelleDisplayName} geladen, aktuell jedoch ohne aktiven Zähler.";

                return new RfidScanContextResult
                {
                    State = state,
                    Message = message,
                    NormalizedUid = normalizedUid,
                    Context = context
                };
            },
            new RfidScanContextResult
            {
                State = RfidScanContextState.Unknown,
                Message = "Der RFID-Kontext konnte aktuell nicht geladen werden."
            });

        public Task<ParzellenBelegungRecord?> GetCurrentBelegungForParzelleAsync(int parzelleId) => ExecuteAsync<ParzellenBelegungRecord?>(
            "GetCurrentBelegungForParzelleAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client
                    .From<ParzellenBelegungRecord>()
                    .Where(x => x.ParzelleId == parzelleId)
                    .Get();

                return response?.Models?
                    .Where(x => IsBelegungActiveOn(x, DateTime.Today))
                    .OrderByDescending(x => x.VonDatum ?? DateTime.MinValue)
                    .FirstOrDefault();
            },
            null);

        public Task<ParzellenProtokollSaveResult> CreateParzellenProtokollAsync(ParzellenProtokollCreateRequest request) => ExecuteAsync(
            "CreateParzellenProtokollAsync",
            async () =>
            {
                if (request?.Protokoll == null || request.Protokoll.ParzelleId <= 0 || request.Protokoll.MitgliedId <= 0 ||
                    request.Protokoll.VorstandMitgliedId <= 0 || request.Protokoll.Vorstand2MitgliedId <= 0 ||
                    !new[] { "uebernahme", "rueckgabe", "begehung" }.Contains(request.Protokoll.ProtokollTyp))
                    return ParzellenProtokollSaveResult.Fail("Pflichtangaben für das Protokoll fehlen.");

                var client = await EnsureClientAsync();
                var payload = request.Protokoll;
                payload.ProtokollDatum = payload.ProtokollDatum.Date;
                payload.Status = "entwurf";
                payload.UpdatedAt = DateTime.UtcNow;
                await client.From<ParzellenProtokollInsertRecord>().Insert(payload);

                var response = await client.From<ParzellenProtokollRecord>()
                    .Where(x => x.ParzelleId == payload.ParzelleId)
                    .Where(x => x.MitgliedId == payload.MitgliedId)
                    .Where(x => x.ProtokollTyp == payload.ProtokollTyp)
                    .Get();
                var created = response?.Models?
                    .OrderByDescending(x => x.Id)
                    .FirstOrDefault();
                if (created == null || created.Id <= 0)
                    return ParzellenProtokollSaveResult.Fail("Der gespeicherte Protokoll-Entwurf konnte nicht wieder geladen werden.");

                var readings = request.Ablesungen?
                    .Where(x => x != null && (x.Medium == "wasser" || x.Medium == "strom") && x.Stand >= 0)
                    .GroupBy(x => x.Medium, StringComparer.OrdinalIgnoreCase)
                    .Select(x => x.Last())
                    .Select(x => new ParzellenProtokollAblesungInsertRecord
                    {
                        ProtokollId = created.Id,
                        Medium = x.Medium.ToLowerInvariant(),
                        ZaehlerId = x.ZaehlerId,
                        AblesungId = x.AblesungId,
                        Quelle = x.Quelle == "neu_abgelesen" ? "neu_abgelesen" : "letzte_uebernommen",
                        Ablesedatum = x.Ablesedatum,
                        Zaehlernummer = CleanOptionalText(x.Zaehlernummer),
                        Stand = x.Stand,
                        FotoPfad = CleanOptionalText(x.FotoPfad),
                        FotoDateiname = CleanOptionalText(x.FotoDateiname),
                        FotoDriveFileId = CleanOptionalText(x.FotoDriveFileId)
                    })
                    .ToList() ?? new List<ParzellenProtokollAblesungInsertRecord>();
                if (readings.Count > 0)
                    await client.From<ParzellenProtokollAblesungInsertRecord>().Insert(readings);

                _logger?.LogInformation("CreateParzellenProtokollAsync created protocol {ProtokollId} with {ReadingCount} meter snapshots.", created.Id, readings.Count);
                return ParzellenProtokollSaveResult.Ok(created.Id);
            },
            ParzellenProtokollSaveResult.Fail("Der Protokoll-Entwurf konnte nicht gespeichert werden."));

        public Task<bool> CompleteParzellenProtokollAsync(long protokollId, long dokumentId) => ExecuteAsync(
            "CompleteParzellenProtokollAsync",
            async () =>
            {
                if (protokollId <= 0 || dokumentId <= 0)
                    return false;

                // FR2-04.4b: direct table PATCH cannot establish a verified completion.
                // The SECURITY DEFINER RPC checks the effective named right,
                // document-owner/signer context, open draft status and idempotency.
                var client = await EnsureClientAsync();
                var response = await client.Rpc("complete_parzellen_protokoll", new
                {
                    p_protokoll_id = protokollId,
                    p_dokument_id = dokumentId
                });
                return bool.TryParse(response.Content?.Trim().Trim('"'), out var completed) && completed;
            },
            false);

        public Task<List<ParzellenBelegungRecord>> GetBelegungenForMitgliedAsync(int mitgliedId) => ExecuteAsync(
            "GetBelegungenForMitgliedAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client
                    .From<ParzellenBelegungRecord>()
                    .Where(x => x.MitgliedId == mitgliedId)
                    .Get();

                return response?.Models?
                    .OrderByDescending(x => x.BisDatum == null)
                    .ThenByDescending(x => x.VonDatum ?? DateTime.MinValue)
                    .ToList()
                    ?? new List<ParzellenBelegungRecord>();
            },
            new List<ParzellenBelegungRecord>());

        public Task<List<ParzellenBelegungRecord>> GetAllParzellenBelegungenAsync() => ExecuteAsync(
            "GetAllParzellenBelegungenAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client.From<ParzellenBelegungRecord>().Get();

                return response?.Models?
                    .OrderBy(x => x.ParzelleId)
                    .ThenByDescending(x => x.VonDatum ?? DateTime.MinValue)
                    .ToList()
                    ?? new List<ParzellenBelegungRecord>();
            },
            new List<ParzellenBelegungRecord>());
        public Task<bool> AssignParzelleToMitgliedAsync(int mitgliedId, int parzelleId, DateTime startDatum) => ExecuteAsync(
            "AssignParzelleToMitgliedAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var normalizedStart = NormalizeDate(startDatum) ?? startDatum.Date;

                var response = await client
                    .From<ParzellenBelegungRecord>()
                    .Where(x => x.ParzelleId == parzelleId)
                    .Get();

                var existing = response?.Models ?? new List<ParzellenBelegungRecord>();
                if (existing.Any(x => IsBelegungActiveOn(x, normalizedStart)))
                    return false;

                await client.From<ParzellenBelegungInsertRecord>().Insert(new ParzellenBelegungInsertRecord
                {
                    ParzelleId = parzelleId,
                    MitgliedId = mitgliedId,
                    VonDatum = normalizedStart,
                    BisDatum = null
                });

                return true;
            },
            false);

        public Task<bool> EndParzellenBelegungAsync(int belegungId, DateTime bisDatum, string? beendigungsgrund = null) => ExecuteAsync(
            "EndParzellenBelegungAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client
                    .From<ParzellenBelegungRecord>()
                    .Where(x => x.Id == belegungId)
                    .Get();

                var existing = response?.Models?.FirstOrDefault();
                if (existing == null)
                    return false;

                var normalizedEnd = NormalizeDate(bisDatum) ?? bisDatum.Date;
                var normalizedStart = existing.VonDatum?.Date ?? DateTime.MinValue;
                if (normalizedEnd.Date < normalizedStart)
                    return false;

                var normalizedReason = CleanOptionalText(beendigungsgrund);
                if (normalizedReason is not null && normalizedReason is not ("kuendigung" or "tod" or "wechsel" or "sonstiges"))
                    return false;

                await client
                    .From<ParzellenBelegungRecord>()
                    .Where(x => x.Id == belegungId)
                    .Set(x => x.BisDatum, normalizedEnd)
                    .Set(x => x.Beendigungsgrund, normalizedReason)
                    .Update();

                return true;
            },
            false);
        public Task<List<ZaehlerAblesungDTO>> GetStromAblesungenAsync(int parzelleId) => ExecuteAsync(
            "GetStromAblesungenAsync",
            async () =>
            {
                var meters = await GetStromzaehlerForParzelleAsync(parzelleId);
                return await GetAblesungenAsync(meters);
            },
            new List<ZaehlerAblesungDTO>());

        public Task<List<ZaehlerAblesungDTO>> GetWasserAblesungenAsync(int parzelleId) => ExecuteAsync(
            "GetWasserAblesungenAsync",
            async () =>
            {
                var meters = await GetWasserzaehlerForParzelleAsync(parzelleId);
                return await GetAblesungenAsync(meters);
            },
            new List<ZaehlerAblesungDTO>());

        public Task<StromzaehlerRecord?> GetActiveStromzaehlerAsync(int parzelleId, DateTime onDate) => ExecuteAsync<StromzaehlerRecord?>(
            "GetActiveStromzaehlerAsync",
            async () =>
            {
                var meters = await GetStromzaehlerForParzelleAsync(parzelleId);
                return meters
                    .Where(x => IsMeterActiveOn(x.EingebautAm, x.AusgebautAm, onDate))
                    .OrderByDescending(x => x.EingebautAm)
                    .FirstOrDefault();
            },
            null);

        public Task<WasserzaehlerRecord?> GetActiveWasserzaehlerAsync(int parzelleId, DateTime onDate) => ExecuteAsync<WasserzaehlerRecord?>(
            "GetActiveWasserzaehlerAsync",
            async () =>
            {
                var meters = await GetWasserzaehlerForParzelleAsync(parzelleId);
                return meters
                    .Where(x => IsMeterActiveOn(x.EingebautAm, x.AusgebautAm, onDate))
                    .OrderByDescending(x => x.EingebautAm)
                    .FirstOrDefault();
            },
            null);

        public Task<List<ActiveMeterCandidate>> GetActiveMeterCandidatesAsync(int parzelleId, string medium, DateTime onDate) => ExecuteAsync(
            "GetActiveMeterCandidatesAsync",
            async () =>
            {
                var normalizedMedium = NormalizeZaehlerMedium(medium);
                if (string.IsNullOrWhiteSpace(normalizedMedium) || parzelleId <= 0)
                    return new List<ActiveMeterCandidate>();

                if (normalizedMedium == "strom")
                    return (await GetStromzaehlerForParzelleAsync(parzelleId))
                        .Where(x => IsMeterActiveOn(x.EingebautAm, x.AusgebautAm, onDate))
                        .OrderByDescending(x => x.EingebautAm)
                        .Select(x => new ActiveMeterCandidate(x.Id, x.Zaehlernummer, x.EingebautAm, x.ParzelleId, "strom", x.IstHauptzaehler, x.Anlagenbereich))
                        .ToList();

                return (await GetWasserzaehlerForParzelleAsync(parzelleId))
                    .Where(x => IsMeterActiveOn(x.EingebautAm, x.AusgebautAm, onDate))
                    .OrderByDescending(x => x.EingebautAm)
                    .Select(x => new ActiveMeterCandidate(x.Id, x.Zaehlernummer, x.EingebautAm, x.ParzelleId, "wasser", x.IstHauptzaehler, x.Anlagenbereich))
                    .ToList();
            },
            new List<ActiveMeterCandidate>());

        public Task<List<SelectableActiveMeter>> GetSelectableActiveMetersAsync(SelectableActiveMeterQuery query) => ExecuteAsync(
            "GetSelectableActiveMetersAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var meters = (await client.From<ZaehlerRecord>().Get())?.Models ?? new List<ZaehlerRecord>();
                return meters
                    .Where(meter => IsMeterActiveOn(meter.EingebautAm, meter.AusgebautAm, query.Stichtag)
                        // Bei historischen Stichtagen ist ein beim Wechsel
                        // ausgebauter Zähler bis einschließlich Ausbaudatum gültig.
                        && (string.Equals(meter.Status, "aktiv", StringComparison.OrdinalIgnoreCase)
                            || string.Equals(meter.Status, "ausgebaut", StringComparison.OrdinalIgnoreCase))
                        && (query.HauptzaehlerModus
                            ? meter.IstHauptzaehler && meter.ParzelleId is null
                            : !meter.IstHauptzaehler && query.ParzelleId is > 0 && meter.ParzelleId == query.ParzelleId))
                    .OrderBy(meter => meter.Medium, StringComparer.OrdinalIgnoreCase)
                    .ThenBy(meter => meter.Anlagenbereich, StringComparer.OrdinalIgnoreCase)
                    .ThenByDescending(meter => meter.EingebautAm)
                    .Select(MapSelectableActiveMeter)
                    .ToList();
            },
            new List<SelectableActiveMeter>());

        public Task<List<HauptzaehlerMessstelleRecord>> GetHauptzaehlerMessstellenAsync() => ExecuteAsync(
            "GetHauptzaehlerMessstellenAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client.From<HauptzaehlerMessstelleRecord>().Get();
                return response?.Models?
                    .OrderBy(item => item.Medium, StringComparer.OrdinalIgnoreCase)
                    .ThenBy(item => item.Anlagenbereich, StringComparer.OrdinalIgnoreCase)
                    .ToList() ?? new List<HauptzaehlerMessstelleRecord>();
            },
            new List<HauptzaehlerMessstelleRecord>());

        public async Task<HauptzaehlerMessstelleRecord?> GetHauptzaehlerMessstelleByRfidAsync(string rfidTagUid)
        {
            var normalizedUid = NormalizeRfidTagUid(rfidTagUid);
            if (normalizedUid == null)
                return null;

            return (await GetHauptzaehlerMessstellenAsync())
                .FirstOrDefault(item => string.Equals(NormalizeRfidTagUid(item.RfidTagUid), normalizedUid, StringComparison.OrdinalIgnoreCase));
        }

        public async Task<SelectableActiveMeter?> GetActiveHauptzaehlerForMessstelleAsync(string medium, string anlagenbereich, DateTime onDate)
        {
            var normalizedMedium = NormalizeZaehlerMedium(medium);
            var normalizedBereich = anlagenbereich?.Trim();
            if (normalizedMedium == null || string.IsNullOrWhiteSpace(normalizedBereich))
                return null;

            return (await GetSelectableActiveMetersAsync(new SelectableActiveMeterQuery(null, true, onDate)))
                .Where(item => string.Equals(item.Medium, normalizedMedium, StringComparison.Ordinal)
                    && string.Equals(item.Anlagenbereich, normalizedBereich, StringComparison.Ordinal))
                .OrderByDescending(item => item.EingebautAm)
                .FirstOrDefault();
        }

        public Task<bool> AddStromzaehlerAsync(StromzaehlerInsertRecord request)
            => AddZaehlerCoreAsync("strom", request?.ParzelleId ?? 0, request?.Zaehlernummer, request?.Eichdatum ?? default, request?.EingebautAm ?? default);

        public Task<bool> AddWasserzaehlerAsync(WasserzaehlerInsertRecord request)
            => AddZaehlerCoreAsync("wasser", request?.ParzelleId ?? 0, request?.Zaehlernummer, request?.Eichdatum ?? default, request?.EingebautAm ?? default);

        public Task<ZaehlerInsertResult> TryAddStromzaehlerAsync(StromzaehlerInsertRecord request)
            => TryAddZaehlerCoreAsync("strom", request?.ParzelleId ?? 0, request?.Zaehlernummer, request?.Eichdatum ?? default, request?.EingebautAm ?? default);

        public Task<ZaehlerInsertResult> TryAddWasserzaehlerAsync(WasserzaehlerInsertRecord request)
            => TryAddZaehlerCoreAsync("wasser", request?.ParzelleId ?? 0, request?.Zaehlernummer, request?.Eichdatum ?? default, request?.EingebautAm ?? default);

        public Task<bool> SetStromzaehlerAusgebautAmAsync(long stromzaehlerId, DateTime ausgebautAm) => ExecuteAsync(
            "SetStromzaehlerAusgebautAmAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                await client
                    .From<ZaehlerRecord>()
                    .Where(x => x.Id == stromzaehlerId)
                    .Set(x => x.AusgebautAm, NormalizeDateTime(ausgebautAm.Date))
                    .Update();

                return true;
            },
            false);

        public Task<bool> SetWasserzaehlerAusgebautAmAsync(long wasserzaehlerId, DateTime ausgebautAm) => ExecuteAsync(
            "SetWasserzaehlerAusgebautAmAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                await client
                    .From<ZaehlerRecord>()
                    .Where(x => x.Id == wasserzaehlerId)
                    .Set(x => x.AusgebautAm, NormalizeDateTime(ausgebautAm.Date))
                    .Update();

                return true;
            },
            false);

        public Task<bool> SetZaehlerDefektAsync(long zaehlerId, bool defekt) => ExecuteAsync(
            "SetZaehlerDefektAsync",
            async () =>
            {
                if (zaehlerId <= 0 || !defekt)
                    return false;

                var client = await EnsureClientAsync();
                await client.Rpc<bool>(
                    "mark_meter_defective",
                    new { p_zaehler_id = zaehlerId });

                return true;
            },
            false);

        public Task<bool> ExecuteMeterChangeAsync(MeterChangeExecutionRequest request) => ExecuteAsync(
            "ExecuteMeterChangeAsync",
            async () =>
            {
                if (request is null || request.OldMeterId <= 0 || string.IsNullOrWhiteSpace(request.Medium)
                    || (request.IstHauptzaehler ? string.IsNullOrWhiteSpace(request.Anlagenbereich) : request.ParcelId is not > 0))
                    return false;

                var anlagenbereich = request.Anlagenbereich?.Trim();
                if (request.IstHauptzaehler && anlagenbereich is not ("Nord" or "Süd"))
                    return false;

                var client = await EnsureClientAsync();
                var rows = request.IstHauptzaehler
                    ? await client.Rpc<System.Text.Json.JsonElement[]>("execute_hauptzaehler_meter_change", new
                    {
                        p_alter_zaehler_id = request.OldMeterId,
                        p_medium = request.Medium.Trim().ToLowerInvariant(),
                        p_anlagenbereich = anlagenbereich,
                        p_ausbaudatum = request.RemovalDate.ToString("yyyy-MM-dd"), p_endstand = request.FinalValue,
                        p_ausbau_foto_pfad = request.RemovalPhotoPath, p_neue_zaehlernummer = request.NewMeterNumber.Trim(),
                        p_eichdatum = request.CalibrationDate.ToString("yyyy-MM-dd"), p_einbaudatum = request.InstallationDate.ToString("yyyy-MM-dd"),
                        p_anfangsstand = request.InitialValue, p_einbau_foto_pfad = request.InstallationPhotoPath
                    })
                    : await client.Rpc<System.Text.Json.JsonElement[]>("execute_meter_change", new
                {
                    p_alter_zaehler_id = request.OldMeterId,
                    p_parzelle_id = request.ParcelId,
                    p_medium = request.Medium.Trim().ToLowerInvariant(),
                    p_ausbaudatum = request.RemovalDate.ToString("yyyy-MM-dd"),
                    p_endstand = request.FinalValue,
                    p_ausbau_foto_pfad = request.RemovalPhotoPath,
                    p_neue_zaehlernummer = request.NewMeterNumber.Trim(),
                    p_eichdatum = request.CalibrationDate.ToString("yyyy-MM-dd"),
                    p_einbaudatum = request.InstallationDate.ToString("yyyy-MM-dd"),
                    p_anfangsstand = request.InitialValue,
                    p_einbau_foto_pfad = request.InstallationPhotoPath
                });
                return rows is { Length: > 0 };
            }, false);

        public Task<bool> SubmitOwnMeterChangeRequestAsync(MeterChangeExecutionRequest request) => ExecuteAsync("SubmitOwnMeterChangeRequestAsync", async () =>
        { var client=await EnsureClientAsync(); await client.Rpc<System.Text.Json.JsonElement>("submit_own_meter_change_request", new { p_alter_zaehler_id=request.OldMeterId,p_ausbaudatum=request.RemovalDate.ToString("yyyy-MM-dd"),p_endstand=request.FinalValue,p_ausbau_foto_pfad=request.RemovalPhotoPath,p_neue_zaehlernummer=request.NewMeterNumber,p_eichdatum=request.CalibrationDate.ToString("yyyy-MM-dd"),p_einbaudatum=request.InstallationDate.ToString("yyyy-MM-dd"),p_anfangsstand=request.InitialValue,p_einbau_foto_pfad=request.InstallationPhotoPath}); return true; },false);
        public Task<List<MeterChangeRequestRecord>> GetOpenMeterChangeRequestsAsync() => ExecuteAsync("GetOpenMeterChangeRequestsAsync", async () => ((await (await EnsureClientAsync()).From<MeterChangeRequestRecord>().Where(x=>x.Status=="eingereicht").Get())?.Models??[]).ToList(), []);
        public Task<bool> CorrectMeterChangeRequestAsync(MeterChangeRequestRecord r,string? comment) => ExecuteAsync("CorrectMeterChangeRequestAsync", async ()=> { await (await EnsureClientAsync()).Rpc<System.Text.Json.JsonElement>("correct_meter_change_request",new {p_antrag_id=r.Id,p_ausbaudatum=r.Ausbaudatum.ToString("yyyy-MM-dd"),p_endstand=r.Endstand,p_neue_zaehlernummer=r.NeueZaehlernummer,p_eichdatum=r.Eichdatum.ToString("yyyy-MM-dd"),p_einbaudatum=r.Einbaudatum.ToString("yyyy-MM-dd"),p_anfangsstand=r.Anfangsstand,p_kommentar=comment});return true;},false);
        public Task<bool> ReviewMeterChangeRequestAsync(long id,string action,string? comment) => ExecuteAsync("ReviewMeterChangeRequestAsync", async ()=> { await (await EnsureClientAsync()).Rpc<System.Text.Json.JsonElement>("review_meter_change_request",new {p_antrag_id=id,p_action=action,p_kommentar=comment});return true;},false);

        public Task<bool> AddAblesungAsync(AblesungInsertRecord request) => ExecuteAsync(
            "AddAblesungAsync",
            async () =>
            {
                if (request == null || request.ZaehlerId <= 0)
                    return false;

                var client = await EnsureClientAsync();
                var normalizedPruefstatus = AblesungPruefstatus.Normalize(request.Pruefstatus, request.Freigegeben);
                var insertRecord = new AblesungInsertRecord
                {
                    ZaehlerId = request.ZaehlerId,
                    Ablesedatum = NormalizeDateTime(request.Ablesedatum),
                    Stand = request.Stand,
                    // The PostgreSQL enum has legacy uppercase values for these reading types.
                    Art = AblesungArt.ToDatabaseValue(request.Art),
                    Freigegeben = AblesungPruefstatus.IsFreigegeben(normalizedPruefstatus),
                    Pruefstatus = normalizedPruefstatus,
                    Pruefkommentar = CleanOptionalText(request.Pruefkommentar),
                    GeprueftVon = request.GeprueftVon,
                    GeprueftAm = request.GeprueftAm,
                    FotoPfad = CleanOptionalText(request.FotoPfad),
                    FotoDateiname = CleanOptionalText(request.FotoDateiname),
                    FotoDriveFileId = CleanOptionalText(request.FotoDriveFileId)
                };

                await client.From<AblesungInsertRecord>().Insert(insertRecord);
                _logger?.LogInformation(
                    "AddAblesungAsync saved reading to zaehler_ablesung. ZaehlerId={ZaehlerId}, Art={Art}, Ablesedatum={Ablesedatum}, FotoPfadPresent={FotoPfadPresent}, FotoDriveFileIdPresent={FotoDriveFileIdPresent}",
                    insertRecord.ZaehlerId,
                    insertRecord.Art,
                    insertRecord.Ablesedatum,
                    !string.IsNullOrWhiteSpace(insertRecord.FotoPfad),
                    !string.IsNullOrWhiteSpace(insertRecord.FotoDriveFileId));

                return true;
            },
            false);

        public Task<bool> CaptureMeterReadingAsync(AblesungInsertRecord request, bool ownSubmission) => ExecuteAsync(
            "CaptureMeterReadingAsync",
            async () =>
            {
                if (request is null || request.ZaehlerId <= 0)
                    return false;
                var client = await EnsureClientAsync();
                await client.Rpc<System.Text.Json.JsonElement>(ownSubmission ? "submit_own_meter_reading" : "capture_meter_reading", new
                {
                    p_zaehler_id = request.ZaehlerId,
                    p_ablesedatum = NormalizeDateTime(request.Ablesedatum).ToString("yyyy-MM-dd"),
                    p_stand = request.Stand,
                    p_art = AblesungArt.ToDatabaseValue(request.Art),
                    p_foto_pfad = CleanOptionalText(request.FotoPfad),
                    p_foto_dateiname = CleanOptionalText(request.FotoDateiname),
                    p_foto_drive_file_id = CleanOptionalText(request.FotoDriveFileId)
                });
                return true;
            }, false);

        public Task<long?> CaptureMeterReadingWithIdAsync(AblesungInsertRecord request, bool ownSubmission) => ExecuteAsync<long?>(
            "CaptureMeterReadingWithIdAsync",
            async () =>
            {
                if (request is null || request.ZaehlerId <= 0)
                    return null;
                var client = await EnsureClientAsync();
                var record = await client.Rpc<System.Text.Json.JsonElement>(
                    ownSubmission ? "submit_own_meter_reading" : "capture_meter_reading", new
                    {
                        p_zaehler_id = request.ZaehlerId,
                        p_ablesedatum = NormalizeDateTime(request.Ablesedatum).ToString("yyyy-MM-dd"),
                        p_stand = request.Stand,
                        p_art = AblesungArt.ToDatabaseValue(request.Art),
                        p_foto_pfad = (string?)null,
                        p_foto_dateiname = (string?)null,
                        p_foto_drive_file_id = (string?)null
                    });
                if (record.ValueKind == System.Text.Json.JsonValueKind.Object
                    && record.TryGetProperty("id", out var idValue)
                    && idValue.TryGetInt64(out var id) && id > 0)
                    return id;
                return null;
            }, null);

        public Task<bool> UpdateAblesungAsync(long ablesungId, DateTime ablesedatum, decimal stand, string? fotoPfad) => ExecuteAsync(
            "UpdateAblesungAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                await client
                    .From<AblesungRecord>()
                    .Where(x => x.Id == ablesungId)
                    .Set(x => x.Ablesedatum, NormalizeDateTime(ablesedatum))
                    .Set(x => x.Stand, stand)
                    .Set(x => x.FotoPfad, CleanOptionalText(fotoPfad))
                    .Set(x => x.Freigegeben, true)
                    .Set(x => x.Pruefstatus, AblesungPruefstatus.Freigegeben)
                    .Update();

                _logger?.LogInformation(
                    "UpdateAblesungAsync updated reading in zaehler_ablesung. AblesungId={AblesungId}, Ablesedatum={Ablesedatum}, FotoPfadPresent={FotoPfadPresent}",
                    ablesungId,
                    NormalizeDateTime(ablesedatum),
                    !string.IsNullOrWhiteSpace(fotoPfad));

                return true;
            },
            false);

        public Task<List<AblesungReviewItem>> GetOffeneAblesungenZurFreigabeAsync() => ExecuteAsync(
            "GetOffeneAblesungenZurFreigabeAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var ablesungenResponse = await client.From<AblesungRecord>().Get();
                var offeneAblesungen = ablesungenResponse?.Models?
                    .Where(x => !x.Freigegeben)
                    .Where(x => string.Equals(AblesungPruefstatus.Normalize(x.Pruefstatus, x.Freigegeben), AblesungPruefstatus.Eingereicht, StringComparison.Ordinal))
                    .ToList()
                    ?? new List<AblesungRecord>();

                if (offeneAblesungen.Count == 0)
                    return new List<AblesungReviewItem>();

                var meterIds = offeneAblesungen
                    .Select(x => x.ZaehlerId)
                    .Distinct()
                    .ToHashSet();

                var zaehlerResponse = await client.From<ZaehlerRecord>().Get();
                var meterById = (zaehlerResponse?.Models ?? new List<ZaehlerRecord>())
                    .Where(x => meterIds.Contains(x.Id))
                    .ToDictionary(x => x.Id, x => x);

                if (meterById.Count == 0)
                    return new List<AblesungReviewItem>();

                var parzelleIds = meterById.Values
                    // Die Freigabeliste ist bewusst parzellenbezogen; Hauptzähler
                    // werden erst mit ihrem eigenen Workflow in G3 aufgenommen.
                    .Where(x => x.ParzelleId is > 0)
                    .Select(x => (int)x.ParzelleId!.Value)
                    .Distinct()
                    .ToHashSet();

                var parzellenById = (await GetAllParzellenAsync())
                    .Where(x => parzelleIds.Contains(x.Id))
                    .ToDictionary(x => x.Id, x => x);

                var belegungen = await GetAllParzellenBelegungenAsync();
                var operativeMembersById = (await GetMitgliederAsync())
                    .Where(OperationalDataFilter.IsOperationalMember)
                    .ToDictionary(x => x.Id, x => x);

                var result = new List<AblesungReviewItem>();
                foreach (var record in offeneAblesungen)
                {
                    if (!meterById.TryGetValue(record.ZaehlerId, out var meter))
                        continue;

                    if (meter.ParzelleId is not > 0)
                        continue;

                    var parzelleId = (int)meter.ParzelleId.Value;
                    parzellenById.TryGetValue(parzelleId, out var parzelle);

                    if (!OperationalDataFilter.IsOperationalText(parzelle?.GartenNr)
                        || !OperationalDataFilter.IsOperationalText(parzelle?.Anlage)
                        || !OperationalDataFilter.IsOperationalText(meter.Zaehlernummer))
                    {
                        continue;
                    }

                    var activeBelegung = belegungen
                        .Where(x => x.ParzelleId == parzelleId)
                        .Where(x => IsBelegungActiveOn(x, record.Ablesedatum))
                        .OrderByDescending(x => x.VonDatum ?? DateTime.MinValue)
                        .FirstOrDefault();

                    MitgliedRecord? member = null;
                    if (activeBelegung != null)
                    {
                        if (!operativeMembersById.TryGetValue(activeBelegung.MitgliedId, out member))
                            continue;
                    }

                    result.Add(new AblesungReviewItem
                    {
                        AblesungId = record.Id,
                        ZaehlerId = record.ZaehlerId,
                        ParzelleId = parzelleId,
                        GartenNr = parzelle?.GartenNr ?? parzelleId.ToString(),
                        Anlage = parzelle?.Anlage ?? string.Empty,
                        Medium = NormalizeZaehlerMedium(meter.Medium) ?? meter.Medium,
                        Zaehlernummer = meter.Zaehlernummer,
                        Ablesedatum = record.Ablesedatum,
                        Stand = record.Stand,
                        Pruefstatus = AblesungPruefstatus.Normalize(record.Pruefstatus, record.Freigegeben),
                        Pruefkommentar = record.Pruefkommentar,
                        GeprueftVon = record.GeprueftVon,
                        GeprueftAm = record.GeprueftAm,
                        MitgliedId = activeBelegung?.MitgliedId,
                        MitgliedName = FormatMemberName(member),
                        Mitgliedsnummer = member?.Mitgliedsnummer ?? 0,
                        QuelleHinweis = activeBelegung == null ? "Quelle im Modell nicht verfügbar" : "Aktive Belegung zur Ablesung",
                        FotoPfad = record.FotoPfad,
                        FotoDateiname = record.FotoDateiname,
                        FotoDriveFileId = record.FotoDriveFileId
                    });
                }

                return result
                    .OrderBy(x => x.Ablesedatum)
                    .ThenBy(x => GetGartenNrSortKey(x.GartenNr))
                    .ThenBy(x => x.GartenNr, StringComparer.CurrentCultureIgnoreCase)
                    .ThenBy(x => x.MediumDisplay, StringComparer.CurrentCultureIgnoreCase)
                    .ToList();
            },
            new List<AblesungReviewItem>());

        public Task<bool> CorrectAblesungImPruefprozessAsync(long ablesungId, DateTime ablesedatum, decimal stand, string korrekturkommentar, int geprueftVon, DateTime? geprueftAm = null) => ExecuteAsync(
            "CorrectAblesungImPruefprozessAsync",
            async () =>
            {
                if (ablesungId <= 0 || geprueftVon <= 0 || stand < 0)
                    return false;

                var normalizedKommentar = CleanOptionalText(korrekturkommentar);
                if (string.IsNullOrWhiteSpace(normalizedKommentar))
                    return false;

                var existing = await GetOffeneReviewAblesungAsync(ablesungId);
                if (existing == null)
                    return false;

                var normalizedGeprueftAm = geprueftAm ?? DateTime.UtcNow;
                var client = await EnsureClientAsync();
                await client
                    .From<AblesungRecord>()
                    .Where(x => x.Id == ablesungId)
                    .Set(x => x.Ablesedatum, NormalizeDateTime(ablesedatum))
                    .Set(x => x.Stand, stand)
                    .Set(x => x.Pruefstatus, AblesungPruefstatus.Freigegeben)
                    .Set(x => x.Pruefkommentar, BuildReviewCorrectionComment(normalizedKommentar))
                    .Set(x => x.GeprueftVon, geprueftVon)
                    .Set(x => x.GeprueftAm, normalizedGeprueftAm)
                    .Set(x => x.Freigegeben, true)
                    .Update();

                _logger?.LogInformation(
                    "CorrectAblesungImPruefprozessAsync corrected and approved submitted reading. AblesungId={AblesungId}, Ablesedatum={Ablesedatum}, Stand={Stand}, GeprueftVon={GeprueftVon}",
                    ablesungId,
                    NormalizeDateTime(ablesedatum),
                    stand,
                    geprueftVon);

                return true;
            },
            false);

        public Task<bool> RemoveAblesungImPruefprozessAsync(long ablesungId, string begruendung, int geprueftVon, DateTime? geprueftAm = null) => ExecuteAsync(
            "RemoveAblesungImPruefprozessAsync",
            async () =>
            {
                if (ablesungId <= 0 || geprueftVon <= 0)
                    return false;

                var normalizedBegruendung = CleanOptionalText(begruendung);
                if (string.IsNullOrWhiteSpace(normalizedBegruendung))
                    return false;

                var existing = await GetOffeneReviewAblesungAsync(ablesungId);
                if (existing == null)
                    return false;

                var normalizedGeprueftAm = geprueftAm ?? DateTime.UtcNow;
                var client = await EnsureClientAsync();
                await client
                    .From<AblesungRecord>()
                    .Where(x => x.Id == ablesungId)
                    .Set(x => x.Pruefstatus, AblesungPruefstatus.Abgelehnt)
                    .Set(x => x.Pruefkommentar, BuildReviewRemovalComment(normalizedBegruendung))
                    .Set(x => x.GeprueftVon, geprueftVon)
                    .Set(x => x.GeprueftAm, normalizedGeprueftAm)
                    .Set(x => x.Freigegeben, false)
                    .Update();

                _logger?.LogInformation(
                    "RemoveAblesungImPruefprozessAsync removed submitted reading from active process via rejected review state. AblesungId={AblesungId}, GeprueftVon={GeprueftVon}",
                    ablesungId,
                    geprueftVon);

                return true;
            },
            false);

        public Task<bool> UpdateAblesungPruefstatusAsync(long ablesungId, string pruefstatus, string? pruefkommentar, int? geprueftVon, DateTime? geprueftAm = null) => ExecuteAsync(
            "UpdateAblesungPruefstatusAsync",
            async () =>
            {
                if (ablesungId <= 0)
                    return false;

                var normalizedPruefstatus = AblesungPruefstatus.Normalize(pruefstatus);
                var normalizedPruefkommentar = CleanOptionalText(pruefkommentar);
                if (normalizedPruefstatus != AblesungPruefstatus.Eingereicht)
                {
                    if (string.IsNullOrWhiteSpace(normalizedPruefkommentar) || !geprueftVon.HasValue || geprueftVon.Value <= 0)
                        return false;
                }

                DateTime? normalizedGeprueftAm = normalizedPruefstatus == AblesungPruefstatus.Eingereicht
                    ? null
                    : geprueftAm ?? DateTime.UtcNow;

                var client = await EnsureClientAsync();
                await client
                    .From<AblesungRecord>()
                    .Where(x => x.Id == ablesungId)
                    .Set(x => x.Pruefstatus, normalizedPruefstatus)
                    .Set(x => x.Pruefkommentar, normalizedPruefkommentar)
                    .Set(x => x.GeprueftVon, normalizedPruefstatus == AblesungPruefstatus.Eingereicht ? null : geprueftVon)
                    .Set(x => x.GeprueftAm, normalizedGeprueftAm)
                    .Set(x => x.Freigegeben, AblesungPruefstatus.IsFreigegeben(normalizedPruefstatus))
                    .Update();

                _logger?.LogInformation(
                    "UpdateAblesungPruefstatusAsync updated reading review state. AblesungId={AblesungId}, Pruefstatus={Pruefstatus}, GeprueftVon={GeprueftVon}, GeprueftAm={GeprueftAm}",
                    ablesungId,
                    normalizedPruefstatus,
                    geprueftVon,
                    normalizedGeprueftAm);

                return true;
            },
            false);
        public Task<MitgliedRecord?> GetNebenmitgliedByHauptmitgliedIdAsync(int hauptmitgliedId) => ExecuteAsync<MitgliedRecord?>(
            "GetNebenmitgliedByHauptmitgliedIdAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client
                    .From<MitgliedRecord>()
                    .Where(x => x.HauptmitgliedId == hauptmitgliedId)
                    .Get();

                var member = response?.Models?
                    .OrderBy(x => x.Id)
                    .FirstOrDefault();

                return await ApplyAppUserRoleAsync(client, member);
            },
            null);

        public Task<MitgliedRecord?> PromoteNebenmitgliedToHauptmitgliedAsync(int mitgliedId) => ExecuteAsync<MitgliedRecord?>(
            "PromoteNebenmitgliedToHauptmitgliedAsync",
            async () =>
            {
                if (mitgliedId <= 0)
                    return null;

                var member = await GetMitgliedByIdAsync(mitgliedId);
                if (member?.HauptmitgliedId is not > 0)
                    return null;

                var client = await EnsureClientAsync();
                await client
                    .From<MitgliedRecord>()
                    .Where(x => x.Id == mitgliedId)
                    .Set(x => x.HauptmitgliedId, null)
                    .Update();

                return await GetMitgliedByIdAsync(mitgliedId);
            },
            null);

        public Task<string?> ResolveDokumentOpenUrlAsync(DocumentInfo? document, int expiresInSeconds = 3600) => ExecuteAsync<string?>(
            "ResolveDokumentOpenUrlAsync",
            async () =>
            {
                if (document == null)
                    return null;

                var normalizedDriveFileId = CleanOptionalText(document.DriveFileId);
                if (!string.IsNullOrWhiteSpace(normalizedDriveFileId))
                    return null;

                var storagePath = CleanOptionalText(document.StoragePath);
                if (Uri.TryCreate(storagePath, UriKind.Absolute, out var absoluteUri)
                    && (string.Equals(absoluteUri.Scheme, Uri.UriSchemeHttp, StringComparison.OrdinalIgnoreCase)
                        || string.Equals(absoluteUri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)))
                {
                    return absoluteUri.ToString();
                }

                var normalizedBucket = CleanOptionalText(document.Bucket);
                if (!string.IsNullOrWhiteSpace(normalizedBucket) && !string.IsNullOrWhiteSpace(storagePath))
                {
                    var client = await EnsureClientAsync();
                    return await client.Storage.From(normalizedBucket).CreateSignedUrl(storagePath.TrimStart('/').Replace('\\', '/'), expiresInSeconds);
                }

                if (TryParseStorageReference(storagePath, out var bucket, out var path))
                {
                    var client = await EnsureClientAsync();
                    return await client.Storage.From(bucket).CreateSignedUrl(path, expiresInSeconds);
                }

                return null;
            },
            null);

        public Task<string?> ResolveAblesungFotoOpenUrlAsync(string? fotoPfad, string? fotoDriveFileId, int expiresInSeconds = 3600) => ExecuteAsync<string?>(
            "ResolveAblesungFotoOpenUrlAsync",
            async () =>
            {
                var normalizedFotoPfad = CleanOptionalText(fotoPfad);
                if (Uri.TryCreate(normalizedFotoPfad, UriKind.Absolute, out var absoluteUri)
                    && (string.Equals(absoluteUri.Scheme, Uri.UriSchemeHttp, StringComparison.OrdinalIgnoreCase)
                        || string.Equals(absoluteUri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)))
                {
                    return absoluteUri.ToString();
                }

                if (TryParseStorageReference(normalizedFotoPfad, out var bucket, out var path))
                {
                    var client = await EnsureClientAsync();
                    return await client.Storage.From(bucket).CreateSignedUrl(path, expiresInSeconds);
                }

                var normalizedDriveFileId = CleanOptionalText(fotoDriveFileId);
                if (!string.IsNullOrWhiteSpace(normalizedDriveFileId))
                    return BuildGoogleDriveFileViewUrl(normalizedDriveFileId);

                return null;
            },
            null);
        public Task<MitgliedRecord?> CreateNebenmitgliedAsync(NebenmitgliedCreateDTO request) => ExecuteAsync<MitgliedRecord?>(
            "CreateNebenmitgliedAsync",
            async () =>
            {
                if (request == null || request.HauptmitgliedId <= 0 || string.IsNullOrWhiteSpace(request.Vorname) || string.IsNullOrWhiteSpace(request.Nachname) || (!request.AlsAntragsteller && !request.MitgliedSeit.HasValue))
                    return null;

                var client = await EnsureClientAsync();
                var hauptmitglied = await GetMitgliedByIdAsync(request.HauptmitgliedId);
                if (hauptmitglied == null)
                    return null;
                if (request.AlsAntragsteller && (hauptmitglied.HauptmitgliedId.HasValue || hauptmitglied.AufnahmeStatus != "aufgenommen" || hauptmitglied.MitgliedEnde.HasValue))
                    return null;

                var insertRecord = CreateNebenmitgliedInsertPayload(request, hauptmitglied);
                await client.From<MitgliedInsertRecord>().Insert(insertRecord);

                var response = await client
                    .From<MitgliedRecord>()
                    .Where(x => x.HauptmitgliedId == request.HauptmitgliedId)
                    .Get();

                var created = response?.Models?
                    .Where(x => x.HauptmitgliedId == request.HauptmitgliedId)
                    .Where(x => string.Equals(CleanRequiredText(x.Vorname), insertRecord.Vorname, StringComparison.CurrentCulture))
                    .Where(x => string.Equals(CleanRequiredText(x.Name), insertRecord.Name, StringComparison.CurrentCulture))
                    .OrderByDescending(x => x.Id)
                    .FirstOrDefault();

                _logger?.LogInformation("CreateNebenmitgliedAsync created nebenmitglied {MitgliedId} for hauptmitglied {HauptmitgliedId}", created?.Id, request.HauptmitgliedId);
                return await ApplyAppUserRoleAsync(client, created);
            },
            null);
        public Task<List<SaisonRecord>> GetSaisonRecordsAsync() => ExecuteAsync(
            "GetSaisonRecordsAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client.From<SaisonRecord>().Get();

                return response?.Models?
                    .OrderByDescending(SaisonverwaltungHelper.GetSaisonJahr)
                    .ToList()
                    ?? new List<SaisonRecord>();
            },
            new List<SaisonRecord>());

        public Task<JahresabschlussRecord?> GetJahresabschlussBySaisonAsync(int saisonId) => ExecuteAsync<JahresabschlussRecord?>(
            "GetJahresabschlussBySaisonAsync",
            async () =>
            {
                if (saisonId <= 0)
                    return null;

                var client = await EnsureClientAsync();
                var response = await client
                    .From<JahresabschlussRecord>()
                    .Where(x => x.SaisonId == saisonId)
                    .Get();

                return response?.Models?.SingleOrDefault();
            },
            null);

        public Task<List<JahresabschlussRechnungRecord>> GetJahresabschlussRechnungenAsync(int saisonId) => ExecuteAsync(
            "GetJahresabschlussRechnungenAsync",
            async () =>
            {
                if (saisonId <= 0)
                    return new List<JahresabschlussRechnungRecord>();

                var client = await EnsureClientAsync();
                var response = await client
                    .From<JahresabschlussRechnungRecord>()
                    .Where(x => x.SaisonId == saisonId)
                    .Get();

                return response?.Models?
                    .OrderByDescending(x => x.Rechnungsdatum)
                    .ThenByDescending(x => x.Id)
                    .ToList()
                    ?? new List<JahresabschlussRechnungRecord>();
            },
            new List<JahresabschlussRechnungRecord>());

        public Task<JahresabschlussRecord?> SaveJahresabschlussAsync(JahresabschlussRecord jahresabschluss) => ExecuteAsync<JahresabschlussRecord?>(
            "SaveJahresabschlussAsync", async () =>
            {
                if (jahresabschluss.SaisonId <= 0) throw new InvalidOperationException("Eine Saison ist für den Jahresabschluss erforderlich.");
                var client = await EnsureClientAsync();
                var existing = await GetJahresabschlussBySaisonAsync(jahresabschluss.SaisonId);
                if (existing == null)
                    return (await client.From<JahresabschlussRecord>().Insert(jahresabschluss))?.Models?.FirstOrDefault();
                if (existing.Status == JahresabschlussStatus.Abgeschlossen) throw new InvalidOperationException("Ein abgeschlossener Jahresabschluss darf nicht neu berechnet werden.");
                return (await client.From<JahresabschlussRecord>().Where(x => x.Id == existing.Id)
                    .Set(x => x.Status, jahresabschluss.Status).Set(x => x.BerechnungVersion, jahresabschluss.BerechnungVersion)
                    .Set(x => x.Bemerkung, jahresabschluss.Bemerkung).Update())?.Models?.FirstOrDefault() ?? existing;
            }, null);

        public Task<List<JahresabschlussPositionRecord>> GetJahresabschlussPositionenAsync(long jahresabschlussId) => ExecuteAsync(
            "GetJahresabschlussPositionenAsync", async () =>
            {
                if (jahresabschlussId <= 0) return new List<JahresabschlussPositionRecord>();
                var client = await EnsureClientAsync();
                var response = await client.From<JahresabschlussPositionRecord>().Where(x => x.JahresabschlussId == jahresabschlussId).Get();
                return response?.Models?.OrderBy(x => x.MitgliedId).ThenBy(x => x.ParzelleId).ThenBy(x => x.Id).ToList() ?? new List<JahresabschlussPositionRecord>();
            }, new List<JahresabschlussPositionRecord>());

        public Task<bool> ReplaceJahresabschlussPositionenAsync(long jahresabschlussId, IReadOnlyList<JahresabschlussPositionRecord> positionen) => ExecuteAsync(
            "ReplaceJahresabschlussPositionenAsync", async () =>
            {
                if (jahresabschlussId <= 0) throw new InvalidOperationException("Ungültiger Jahresabschluss.");
                var client = await EnsureClientAsync();
                // FR2-06: Ein einziger serverseitiger ACID-Aufruf; kein loeschender Teilschritt.
                // Wiederholung mit derselben Nutzlast erhaelt bestehende Positions-IDs.
                var payload = positionen.Select(p => new
                {
                    parzelle_id = p.ParzelleId,
                    mitglied_id = p.MitgliedId,
                    position_typ = p.PositionTyp,
                    menge = p.Menge,
                    einheit = p.Einheit,
                    preis = p.Preis,
                    betrag = p.Betrag,
                    bemerkung = p.Bemerkung
                }).ToArray();
                var affected = await client.Rpc<int>("fr206_replace_jahresabschluss_positionen", new
                {
                    p_jahresabschluss_id = jahresabschlussId,
                    p_positionen = payload
                });
                return affected == positionen.Count;
            }, false);

        public Task<JahresabschlussRecord?> FinalizeJahresabschlussAsync(long jahresabschlussId, long abgeschlossenVon) => ExecuteAsync<JahresabschlussRecord?>(
            "FinalizeJahresabschlussAsync", async () =>
            {
                if (jahresabschlussId <= 0 || abgeschlossenVon <= 0) throw new InvalidOperationException("Abschluss und abschließendes Mitglied sind erforderlich.");
                var client = await EnsureClientAsync();
                return (await client.From<JahresabschlussRecord>().Where(x => x.Id == jahresabschlussId)
                    .Set(x => x.Status, JahresabschlussStatus.Abgeschlossen)
                    .Set(x => x.AbgeschlossenAm, DateTime.UtcNow)
                    .Set(x => x.AbgeschlossenVon, abgeschlossenVon).Update())?.Models?.FirstOrDefault();
            }, null);

        public Task<List<JahresabschlussRechnungZuordnungRecord>> GetJahresabschlussRechnungZuordnungenAsync(long rechnungId) => ExecuteAsync(
            "GetJahresabschlussRechnungZuordnungenAsync",
            async () =>
            {
                if (rechnungId <= 0) return new List<JahresabschlussRechnungZuordnungRecord>();
                var client = await EnsureClientAsync();
                var response = await client.From<JahresabschlussRechnungZuordnungRecord>()
                    .Where(x => x.RechnungId == rechnungId).Get();
                return response?.Models?.OrderBy(x => x.Id).ToList() ?? new List<JahresabschlussRechnungZuordnungRecord>();
            }, new List<JahresabschlussRechnungZuordnungRecord>());

        public Task<List<KostenartRecord>> GetKostenartenAsync(bool includeInactive = false) => ExecuteAsync(
            "GetKostenartenAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client.From<KostenartRecord>().Get();
                return response?.Models?
                    .Where(x => includeInactive || x.Aktiv)
                    .OrderBy(x => x.Bezeichnung)
                    .ToList() ?? new List<KostenartRecord>();
            },
            new List<KostenartRecord>());

        public Task<List<UmlageartRecord>> GetUmlageartenAsync(bool includeInactive = false) => ExecuteAsync(
            "GetUmlageartenAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client.From<UmlageartRecord>().Get();
                return response?.Models?
                    .Where(x => includeInactive || x.Aktiv)
                    .OrderBy(x => x.Kuerzel)
                    .ToList() ?? new List<UmlageartRecord>();
            },
            new List<UmlageartRecord>());

        public Task<KostenartRecord?> SaveKostenartAsync(KostenartRecord kostenart) => ExecuteAsync<KostenartRecord?>(
            "SaveKostenartAsync", async () =>
            {
                if (string.IsNullOrWhiteSpace(kostenart.Bezeichnung)) throw new InvalidOperationException("Die Bezeichnung der Kostenart ist erforderlich.");
                var client = await EnsureClientAsync();
                if (kostenart.Id <= 0)
                    return (await client.From<KostenartRecord>().Insert(kostenart))?.Models?.FirstOrDefault();
                return (await client.From<KostenartRecord>().Where(x => x.Id == kostenart.Id)
                    .Set(x => x.Bezeichnung, kostenart.Bezeichnung.Trim()).Set(x => x.Beschreibung, kostenart.Beschreibung)
                    .Set(x => x.Aktiv, kostenart.Aktiv).Update())?.Models?.FirstOrDefault() ?? kostenart;
            }, null);

        public Task<UmlageartRecord?> SaveUmlageartAsync(UmlageartRecord umlageart) => ExecuteAsync<UmlageartRecord?>(
            "SaveUmlageartAsync", async () =>
            {
                if (string.IsNullOrWhiteSpace(umlageart.Kuerzel) || string.IsNullOrWhiteSpace(umlageart.Bezeichnung) || string.IsNullOrWhiteSpace(umlageart.Verteilung))
                    throw new InvalidOperationException("Kürzel, Bezeichnung und Verteilung sind erforderlich.");
                var client = await EnsureClientAsync();
                if (umlageart.Id <= 0)
                    return (await client.From<UmlageartRecord>().Insert(umlageart))?.Models?.FirstOrDefault();
                return (await client.From<UmlageartRecord>().Where(x => x.Id == umlageart.Id)
                    .Set(x => x.Kuerzel, umlageart.Kuerzel.Trim().ToUpperInvariant()).Set(x => x.Bezeichnung, umlageart.Bezeichnung.Trim())
                    .Set(x => x.Verteilung, umlageart.Verteilung).Set(x => x.Aktiv, umlageart.Aktiv).Update())?.Models?.FirstOrDefault() ?? umlageart;
            }, null);

        public Task<JahresabschlussRechnungRecord?> SaveJahresabschlussRechnungAsync(JahresabschlussRechnungRecord rechnung) => ExecuteAsync<JahresabschlussRechnungRecord?>(
            "SaveJahresabschlussRechnungAsync", async () =>
            {
                if (rechnung.SaisonId <= 0 || string.IsNullOrWhiteSpace(rechnung.Lieferant) || rechnung.Gesamtbetrag < 0)
                    throw new InvalidOperationException("Saison, Lieferant und ein gültiger Gesamtbetrag sind erforderlich.");
                var client = await EnsureClientAsync();
                if (rechnung.Id <= 0)
                    return (await client.From<JahresabschlussRechnungRecord>().Insert(rechnung))?.Models?.FirstOrDefault();
                return (await client.From<JahresabschlussRechnungRecord>().Where(x => x.Id == rechnung.Id)
                    .Set(x => x.Lieferant, rechnung.Lieferant.Trim()).Set(x => x.Rechnungsnummer, rechnung.Rechnungsnummer)
                    .Set(x => x.Rechnungsdatum, rechnung.Rechnungsdatum).Set(x => x.LeistungsVon, rechnung.LeistungsVon)
                    .Set(x => x.LeistungsBis, rechnung.LeistungsBis).Set(x => x.Gesamtbetrag, rechnung.Gesamtbetrag)
                    .Set(x => x.Bemerkung, rechnung.Bemerkung).Update())?.Models?.FirstOrDefault() ?? rechnung;
            }, null);

        public Task<JahresabschlussRechnungZuordnungRecord?> SaveJahresabschlussRechnungZuordnungAsync(JahresabschlussRechnungZuordnungRecord zuordnung) => ExecuteAsync<JahresabschlussRechnungZuordnungRecord?>(
            "SaveJahresabschlussRechnungZuordnungAsync", async () =>
            {
                if (zuordnung.RechnungId <= 0 || zuordnung.KostenartId <= 0 || zuordnung.UmlageartId <= 0 || zuordnung.Betrag <= 0)
                    throw new InvalidOperationException("Kostenart, Umlageart und ein Betrag größer null sind erforderlich.");
                var client = await EnsureClientAsync();
                if (zuordnung.Id <= 0)
                    return (await client.From<JahresabschlussRechnungZuordnungRecord>().Insert(zuordnung))?.Models?.FirstOrDefault();
                return (await client.From<JahresabschlussRechnungZuordnungRecord>().Where(x => x.Id == zuordnung.Id)
                    .Set(x => x.KostenartId, zuordnung.KostenartId).Set(x => x.UmlageartId, zuordnung.UmlageartId)
                    .Set(x => x.Betrag, zuordnung.Betrag).Set(x => x.ParzelleId, zuordnung.ParzelleId)
                    .Set(x => x.MitgliedId, zuordnung.MitgliedId).Set(x => x.Bemerkung, zuordnung.Bemerkung).Update())?.Models?.FirstOrDefault() ?? zuordnung;
            }, null);

        public Task<bool> DeleteJahresabschlussRechnungZuordnungAsync(long zuordnungId) => ExecuteAsync(
            "DeleteJahresabschlussRechnungZuordnungAsync", async () =>
            {
                if (zuordnungId <= 0) return false;
                var client = await EnsureClientAsync();
                await client.From<JahresabschlussRechnungZuordnungRecord>().Where(x => x.Id == zuordnungId).Delete();
                return true;
            }, false);

        public Task<List<VereinsdokumentTypRecord>> GetVereinsdokumentTypenAsync() => ExecuteAsync("GetVereinsdokumentTypenAsync", async () =>
            (await (await EnsureClientAsync()).From<VereinsdokumentTypRecord>().Get())?.Models?.OrderBy(x => x.Code).ToList() ?? new List<VereinsdokumentTypRecord>(), new List<VereinsdokumentTypRecord>());

        public Task<List<VereinsdokumentFassungRecord>> GetVereinsdokumentFassungenAsync(string dokumenttypCode) => ExecuteAsync("GetVereinsdokumentFassungenAsync", async () =>
        {
            if (string.IsNullOrWhiteSpace(dokumenttypCode)) throw new InvalidOperationException("Dokumenttyp fehlt.");
            return (await (await EnsureClientAsync()).From<VereinsdokumentFassungRecord>().Where(x => x.DokumenttypCode == dokumenttypCode.Trim()).Get())?.Models?.OrderByDescending(x => x.GueltigAb).ToList() ?? new List<VereinsdokumentFassungRecord>();
        }, new List<VereinsdokumentFassungRecord>());

        public async Task<VereinsdokumentFassungRecord?> GetGueltigeVereinsdokumentFassungAsync(string dokumenttypCode, DateOnly stichtag)
            => VereinsdokumentFassungHelper.GetValidClubDocumentVersion(await GetVereinsdokumentFassungenAsync(dokumenttypCode), dokumenttypCode, stichtag.ToDateTime(TimeOnly.MinValue));

        public async Task<MitgliedVereinsdokumentStatus> GetMitgliedVereinsdokumentStatusAsync(long mitgliedId, DateOnly stichtag)
        {
            if (mitgliedId <= 0) throw new ArgumentOutOfRangeException(nameof(mitgliedId));
            var documents = await (await EnsureClientAsync()).Rpc<List<MitgliedVereinsdokumentStatusRecord>>("get_mitglied_vereinsdokument_status", new { p_mitglied_id = mitgliedId, p_stichtag = stichtag.ToString("yyyy-MM-dd") });
            if (documents is null) throw new KGV.Core.Services.VereinsunterlagenStatusException();
            var status = new MitgliedVereinsdokumentStatus { Dokumente = documents };
            KGV.Core.Services.VereinsunterlagenNachweisHelper.ValidateStatus(status);
            return status;
        }

        public async Task<List<MitgliedVereinsdokumentBereitstellungHistorieRecord>> GetMitgliedVereinsdokumentBereitstellungHistorieAsync(long mitgliedId)
        {
            if (mitgliedId <= 0) throw new ArgumentOutOfRangeException(nameof(mitgliedId));
            var history = await (await EnsureClientAsync()).Rpc<List<MitgliedVereinsdokumentBereitstellungHistorieRecord>>("get_mitglied_vereinsdokument_bereitstellung_historie", new { p_mitglied_id = mitgliedId });
            return history?.OrderByDescending(item => item.BereitgestelltAm).ThenByDescending(item => item.BereitstellungId).ToList() ?? new List<MitgliedVereinsdokumentBereitstellungHistorieRecord>();
        }

        public async Task<List<MitgliedVereinsdokumentBereitstellungHistorieRecord>> RecordMitgliedVereinsunterlagenPapierAsync(MitgliedVereinsunterlagenBereitstellungRequest request)
        {
            if (request == null || request.MitgliedId <= 0 || request.VereinsdokumentFassungIds.Count == 0) throw new ArgumentException("Mitglied und mindestens eine Dokumentfassung sind erforderlich.", nameof(request));
            await (await EnsureClientAsync()).Rpc<List<MitgliedVereinsdokumentBereitstellungHistorieRecord>>("create_mitglied_vereinsdokument_bereitstellungen_papier", new { p_mitglied_id = request.MitgliedId, p_vereinsdokument_fassung_ids = request.VereinsdokumentFassungIds, p_bereitgestellt_am = request.BereitgestelltAm.ToUniversalTime().ToString("O") });
            return await GetMitgliedVereinsdokumentBereitstellungHistorieAsync(request.MitgliedId);
        }

        public async Task<MitgliedVereinsunterlagenBereitstellungResult> SendMitgliedVereinsunterlagenDigitalAsync(long mitgliedId, IReadOnlyList<long> vereinsdokumentFassungIds)
        {
            if (mitgliedId <= 0 || vereinsdokumentFassungIds == null || vereinsdokumentFassungIds.Count == 0) return MitgliedVereinsunterlagenBereitstellungResult.Fail("Mitglied und mindestens eine Dokumentfassung sind erforderlich.", "VALIDATION");
            var token = await _authService.GetAccessTokenAsync();
            if (string.IsNullOrWhiteSpace(token)) return MitgliedVereinsunterlagenBereitstellungResult.Fail("Die aktuelle Anmeldung ist abgelaufen.", "AUTH_REQUIRED");
            var endpoint = new Uri(new Uri(_supabaseUrl.TrimEnd('/') + "/"), $"functions/v1/{MitgliedVereinsunterlagenVersandFunctionName}");
            using var request = new HttpRequestMessage(HttpMethod.Post, endpoint) { Content = new StringContent(JsonSerializer.Serialize(new { mitglied_id = mitgliedId, vereinsdokument_fassung_ids = vereinsdokumentFassungIds }), Encoding.UTF8, "application/json") };
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token); request.Headers.Add("apikey", _publishableKey);
            using var response = await _documentUploadHttpClient.SendAsync(request);
            var result = JsonSerializer.Deserialize<MitgliedVereinsunterlagenBereitstellungResult>(await response.Content.ReadAsStringAsync());
            return response.IsSuccessStatusCode && result?.Success == true ? result : MitgliedVereinsunterlagenBereitstellungResult.Fail(result?.Message ?? "Der Versand konnte nicht bestätigt werden.", result?.DiagnosticCode ?? "DIGITAL_SEND_FAILED");
        }

        public async Task<VereinsdokumentFassungRecord> CreateVereinsdokumentFassungAsync(VereinsdokumentFassungCreateRequest request)
        {
            if (request == null || request.PdfInhalt.Length < 5 || request.PdfInhalt[0] != (byte)'%' || request.PdfInhalt[1] != (byte)'P' || request.PdfInhalt[2] != (byte)'D' || request.PdfInhalt[3] != (byte)'F') throw new InvalidOperationException("FILE_NOT_PDF");
            var path = VereinsdokumentFassungHelper.CreateStoragePath(request.DokumenttypCode, request.Fassung, request.Dateiname);
            var hash = VereinsdokumentFassungHelper.ComputeSha256(request.PdfInhalt);
            var token = await _authService.GetAccessTokenAsync(); if (string.IsNullOrWhiteSpace(token)) throw new InvalidOperationException("AUTH_REQUIRED");
            var encodedPath = string.Join("/", path.Split('/').Select(Uri.EscapeDataString));
            var uploadUri = new Uri(_supabaseUrl.TrimEnd('/') + "/storage/v1/object/vereinsregelwerke/" + encodedPath);
            using var upload = new HttpRequestMessage(HttpMethod.Post, uploadUri) { Content = new ByteArrayContent(request.PdfInhalt) };
            upload.Content.Headers.ContentType = new MediaTypeHeaderValue("application/pdf"); upload.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token); upload.Headers.Add("apikey", _publishableKey); upload.Headers.Add("x-upsert", "false");
            bool uploaded = false;
            try
            {
                using var uploadResponse = await _documentUploadHttpClient.SendAsync(upload);
                uploaded = uploadResponse.IsSuccessStatusCode;
            }
            catch (HttpRequestException) { /* The upload may already have reached Storage. */ }
            catch (TaskCanceledException) { /* Verify ambiguous upload before retrying registration. */ }
            if (!uploaded)
            {
                var downloadUri = new Uri(_supabaseUrl.TrimEnd('/') + "/storage/v1/object/authenticated/vereinsregelwerke/" + encodedPath);
                using var download = new HttpRequestMessage(HttpMethod.Get, downloadUri);
                download.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
                download.Headers.Add("apikey", _publishableKey);
                using var existing = await _documentUploadHttpClient.SendAsync(download);
                if (!existing.IsSuccessStatusCode || !string.Equals(VereinsdokumentFassungHelper.ComputeSha256(await existing.Content.ReadAsByteArrayAsync()), hash, StringComparison.OrdinalIgnoreCase))
                    throw new InvalidOperationException("UPLOAD_FAILED");
            }
            // Never delete an immutable object after an ambiguous RPC response.
            await (await EnsureClientAsync()).Rpc("create_vereinsdokument_fassung", new { p_dokumenttyp_code = request.DokumenttypCode, p_fassung = request.Fassung, p_gueltig_ab = request.GueltigAb.ToString("yyyy-MM-dd"), p_storage_path = path, p_dateiname = request.Dateiname, p_sha256 = hash });
            return (await GetVereinsdokumentFassungenAsync(request.DokumenttypCode)).First(x => x.StoragePath == path);
        }

        public Task<SaisonRecord?> SaveSaisonAsync(SaisonRecord saison) => ExecuteAsync<SaisonRecord?>(
            "SaveSaisonAsync",
            async () =>
            {
                var normalized = SaisonverwaltungHelper.NormalizeForSave(saison);
                if (!SaisonverwaltungHelper.IsEditable(normalized))
                    throw new InvalidOperationException("Vergangene Jahre dürfen nicht bearbeitet werden.");

                var client = await EnsureClientAsync();
                var response = await client.From<SaisonRecord>().Get();
                var existing = response?.Models?
                    .FirstOrDefault(x => x.Id == normalized.Id || x.Jahr == normalized.Jahr);

                if (existing == null)
                {
                    var insertResponse = await client
                        .From<SaisonRecord>()
                        .Insert(normalized);

                    return insertResponse?.Models?.FirstOrDefault() ?? normalized;
                }

                await client
                    .From<SaisonRecord>()
                    .Where(x => x.Id == existing.Id)
                    .Set(x => x.Id, normalized.Id)
                    .Set(x => x.Jahr, normalized.Jahr)
                    .Set(x => x.PflichtstundenSoll, normalized.PflichtstundenSoll)
                    .Set(x => x.EuroProFehlstunde, normalized.EuroProFehlstunde)
                    .Set(x => x.Bemerkung, normalized.Bemerkung)
                    .Set(x => x.PachtProQm, normalized.PachtProQm)
                    .Set(x => x.PachtFaelligAm, normalized.PachtFaelligAm)
                    .Set(x => x.Mitgliedsbeitrag, normalized.Mitgliedsbeitrag)
                    .Set(x => x.MitgliedsbeitragNebenmitglied, normalized.MitgliedsbeitragNebenmitglied)
                    .Set(x => x.Aufnahmegebuehr, normalized.Aufnahmegebuehr)
                    .Set(x => x.GebuehrBauantrag, normalized.GebuehrBauantrag)
                    .Update();

                var reloadResponse = await client
                    .From<SaisonRecord>()
                    .Where(x => x.Id == normalized.Id)
                    .Get();

                return reloadResponse?.Models?.FirstOrDefault() ?? normalized;
            },
            null);

        public Task<MitgliedRecord?> GetMitgliedByAuthUserIdAsync(Guid authUserId) => ExecuteAsync<MitgliedRecord?>(
            "GetMitgliedByAuthUserIdAsync(Guid)",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client
                    .From<MitgliedRecord>()
                    .Where(x => x.AuthUserId == authUserId)
                    .Get();

                var member = response?.Models?.FirstOrDefault();
                return await ApplyAppUserRoleAsync(client, member);
            },
            null);

        public async Task<MitgliedRecord?> GetMitgliedByAuthUserIdAsync(string authUserId)
        {
            if (!Guid.TryParse(authUserId, out var parsed))
                return null;

            return await GetMitgliedByAuthUserIdAsync(parsed);
        }

        public Task<bool> UpdateOwnContactAsync(int mitgliedId, string? telefon, string? handy, string? adresse, string? plz, string? ort) => ExecuteAsync(
            "UpdateOwnContactAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var updated = await client.Rpc<MitgliedRecord>("update_own_member_contact", new
                {
                    p_adresse = CleanOptionalText(adresse),
                    p_plz = CleanOptionalText(plz),
                    p_ort = CleanOptionalText(ort),
                    p_telefon = CleanOptionalText(telefon),
                    p_handy = CleanOptionalText(handy)
                });
                return updated != null;
            },
            false);

        public Task<bool> UpdateOwnContactAsync(int mitgliedId, string? telefon, string? handy, string? adresse, string? plz, string? ort, string? email, DateTime? geburtsdatum, DateTime? mitgliedSeit, bool whatsappEinwilligung) => ExecuteAsync(
            "UpdateOwnContactAsync(extended)",
            async () =>
            {
                if (mitgliedId <= 0)
                    return false;

                var existing = await GetMitgliedByIdAsync(mitgliedId);
                if (existing == null)
                    return false;

                var client = await EnsureClientAsync();
                await client
                    .From<MitgliedRecord>()
                    .Where(x => x.Id == mitgliedId)
                    .Set(x => x.Telefon, CleanOptionalText(telefon))
                    .Set(x => x.Handy, CleanOptionalText(handy))
                    .Set(x => x.Adresse, CleanOptionalText(adresse))
                    .Set(x => x.Plz, CleanOptionalText(plz))
                    .Set(x => x.Ort, CleanOptionalText(ort))
                    .Set(x => x.Email, existing.AuthUserId.HasValue ? existing.Email : CleanOptionalText(email))
                    .Set(x => x.Geburtsdatum, NormalizeDate(geburtsdatum))
                    .Set(x => x.MitgliedSeit, NormalizeDate(mitgliedSeit))
                    .Set(x => x.WhatsappEinwilligung, whatsappEinwilligung)
                    .Update();

                return true;
            },
            false);

        public Task<List<ArbeitsstundeDTO>> GetArbeitsstundenAsync(params int[] mitgliedIds) => ExecuteAsync(
            "GetArbeitsstundenAsync",
            async () =>
            {
                var idSet = new HashSet<int>((mitgliedIds ?? Array.Empty<int>()).Where(x => x > 0));
                if (idSet.Count == 0)
                    return new List<ArbeitsstundeDTO>();

                var client = await EnsureClientAsync();
                var response = await client.From<ArbeitsstundeRecord>().Get();
                var records = response?.Models?
                    .Where(x => idSet.Contains(x.MitgliedId))
                    .OrderByDescending(x => x.Datum)
                    .ThenByDescending(x => x.Id)
                    .ToList()
                    ?? new List<ArbeitsstundeRecord>();

                if (records.Count == 0)
                    return new List<ArbeitsstundeDTO>();

                var mitglieder = await GetMitgliederAsync();
                var mitgliedById = mitglieder.ToDictionary(x => x.Id, x => x);
                var saisonById = (await GetSaisonRecordsAsync()).ToDictionary(x => x.Id, x => x);

                return records.Select(record =>
                {
                    mitgliedById.TryGetValue(record.MitgliedId, out var mitglied);
                    MitgliedRecord? approver = null;
                    if (record.GenehmigtVon.HasValue)
                        mitgliedById.TryGetValue(record.GenehmigtVon.Value, out approver);

                    return new ArbeitsstundeDTO
                    {
                        Id = record.Id,
                        MitgliedId = record.MitgliedId,
                        Mitgliedsnummer = mitglied?.Mitgliedsnummer ?? 0,
                        Vorname = mitglied?.Vorname ?? string.Empty,
                        Nachname = mitglied?.Name ?? string.Empty,
                        Datum = record.Datum,
                        ArbeitseinsatzAnmeldungId = record.ArbeitseinsatzAnmeldungId,
                        SaisonId = record.SaisonId,
                        SaisonJahr = saisonById.TryGetValue(record.SaisonId, out var saison) ? saison.Jahr : 0,
                        Stunden = record.Stunden,
                        Beschreibung = record.ArtDerArbeit ?? string.Empty,
                        Status = record.Status,
                        Freigegeben = record.Freigegeben,
                        FreigegebenAm = record.GenehmigtAm,
                        FreigegebenVonId = record.GenehmigtVon,
                        FreigegebenVonName = FormatMemberName(approver)
                    };
                }).ToList();
            },
            new List<ArbeitsstundeDTO>());

        public Task<List<ArbeitsstundeDTO>> GetOffeneArbeitsstundenZurFreigabeAsync() => ExecuteAsync(
            "GetOffeneArbeitsstundenZurFreigabeAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client.From<ArbeitsstundeRecord>().Get();
                var records = response?.Models?.ToList() ?? new List<ArbeitsstundeRecord>();
                System.Diagnostics.Debug.WriteLine($"KGV: SupabaseService: raw arbeitsstunden count = {records.Count}");
                Console.WriteLine($"KGV: SupabaseService: raw arbeitsstunden count = {records.Count}");

                var afterOffen = records.Where(x => IsArbeitsstundeOffen(x)).ToList();
                System.Diagnostics.Debug.WriteLine($"KGV: SupabaseService: count after IsOffenerPrueffall = {afterOffen.Count}");
                Console.WriteLine($"KGV: SupabaseService: count after IsOffenerPrueffall = {afterOffen.Count}");

                if (records.Count == 0)
                    return new List<ArbeitsstundeDTO>();

                // Load members for name resolution. Missing member rows remain
                // visible with a neutral fallback name.
                var membersResponse = await client.From<MitgliedRecord>().Get();
                var allMembers = membersResponse?.Models?
                    .ToDictionary(x => x.Id, x => x)
                    ?? new Dictionary<int, MitgliedRecord>();

                System.Diagnostics.Debug.WriteLine($"KGV: SupabaseService: allMembers count = {allMembers.Count}");
                Console.WriteLine($"KGV: SupabaseService: allMembers count = {allMembers.Count}");

                var operativeMitglieder = allMembers.Values
                    .Where(OperationalDataFilter.IsOperationalMember)
                    .ToDictionary(x => x.Id, x => x);

                System.Diagnostics.Debug.WriteLine($"KGV: SupabaseService: operativeMitglieder count = {operativeMitglieder.Count}");
                Console.WriteLine($"KGV: SupabaseService: operativeMitglieder count = {operativeMitglieder.Count}");

                // Keep fachlich offene Arbeitsstunden for admitted members.
                var filtered = afterOffen
                    .Where(x =>
                    {
                        if (allMembers.TryGetValue(x.MitgliedId, out var member))
                        {
                            // Member is known: include only when operational
                            return OperationalDataFilter.IsOperationalMember(member);
                        }

                        // Member not found in member table: do not exclude the Arbeitsstunde — show it and fall back to a neutral name
                        return true;
                    })
                    .ToList();

                System.Diagnostics.Debug.WriteLine($"KGV: SupabaseService: count after member status filter = {filtered.Count}");
                Console.WriteLine($"KGV: SupabaseService: count after member status filter = {filtered.Count}");

                // Show a few example ids/status for debugging
                var example = filtered.Take(5).Select(r => (Id: r.Id, Status: r.Status ?? "<null>", Freigegeben: r.Freigegeben)).ToList();
                foreach (var ex in example)
                {
                    System.Diagnostics.Debug.WriteLine($"KGV: SupabaseService: example open record Id={ex.Id}, Status={ex.Status}, Freigegeben={ex.Freigegeben}");
                    Console.WriteLine($"KGV: SupabaseService: example open record Id={ex.Id}, Status={ex.Status}, Freigegeben={ex.Freigegeben}");
                }

                records = filtered;

                // If a specific processed id is supplied by the caller, log whether it is still present after reload
                // (This is useful to correlate post-action state in the review-detail flow.)
                // Note: this is cheap and temporary.
                // We only log presence for the first 20 ids to avoid excessive logs.
                var processedIdCandidates = filtered.Take(20).Select(r => r.Id).ToList();
                foreach (var pid in processedIdCandidates)
                {
                    var present = filtered.Any(r => r.Id == pid);
                    System.Diagnostics.Debug.WriteLine($"KGV: SupabaseService: post-filter presence check Id={pid}, Present={present}");
                    Console.WriteLine($"KGV: SupabaseService: post-filter presence check Id={pid}, Present={present}");
                }

                if (records.Count == 0)
                    return new List<ArbeitsstundeDTO>();

                var saisonById = (await GetSaisonRecordsAsync()).ToDictionary(x => x.Id, x => x);

                return records.Select(record =>
                {
                    operativeMitglieder.TryGetValue(record.MitgliedId, out var mitglied);
                    MitgliedRecord? approver = null;
                    if (record.GenehmigtVon.HasValue)
                        operativeMitglieder.TryGetValue(record.GenehmigtVon.Value, out approver);

                    return new ArbeitsstundeDTO
                    {
                        Id = record.Id,
                        MitgliedId = record.MitgliedId,
                        Mitgliedsnummer = mitglied?.Mitgliedsnummer ?? 0,
                        Vorname = mitglied?.Vorname ?? string.Empty,
                        Nachname = mitglied?.Name ?? string.Empty,
                        Datum = record.Datum,
                        ArbeitseinsatzAnmeldungId = record.ArbeitseinsatzAnmeldungId,
                        SaisonId = record.SaisonId,
                        SaisonJahr = saisonById.TryGetValue(record.SaisonId, out var saison) ? saison.Jahr : 0,
                        Stunden = record.Stunden,
                        Beschreibung = record.ArtDerArbeit ?? string.Empty,
                        Status = record.Status,
                        Freigegeben = record.Freigegeben,
                        FreigegebenAm = record.GenehmigtAm,
                        FreigegebenVonId = record.GenehmigtVon,
                        FreigegebenVonName = FormatMemberName(approver)
                    };
                }).ToList();
            },
            new List<ArbeitsstundeDTO>());
        public Task<bool> AddArbeitsstundeAsync(ArbeitsstundeInsertRecord request) => ExecuteAsync(
            "AddArbeitsstundeAsync",
            async () =>
            {
                if (request == null || request.MitgliedId <= 0 || request.SaisonId <= 0 || request.Stunden <= 0 || string.IsNullOrWhiteSpace(request.ArtDerArbeit))
                    return false;

                var client = await EnsureClientAsync();
                await client.From<ArbeitsstundeInsertRecord>().Insert(CreateArbeitsstundeInsertPayload(request));

                return true;
            },
            false);

        private ArbeitsstundeInsertRecord CreateArbeitsstundeInsertPayload(ArbeitsstundeInsertRecord request)
        {
            return new ArbeitsstundeInsertRecord
            {
                MitgliedId = request.MitgliedId,
                SaisonId = request.SaisonId,
                Datum = NormalizeDateOnly(request.Datum),
                Stunden = request.Stunden,
                ArtDerArbeit = request.ArtDerArbeit.Trim(),
                Status = ArbeitsstundenPruefprozess.NormalizeStatus(request.Status, request.Freigegeben),
                Freigegeben = request.Freigegeben,
                GenehmigtAm = request.GenehmigtAm,
                GenehmigtVon = request.GenehmigtVon,
                LockedByUserId = null,
                LockedAt = null
            };
        }

        private MitgliedInsertRecord CreateNebenmitgliedInsertPayload(NebenmitgliedCreateDTO request, MitgliedRecord hauptmitglied)
        {
            var adresse = request.AdresseUebernehmen
                ? CleanOptionalText(hauptmitglied.Adresse)
                : CleanOptionalText(request.Adresse);
            var plz = request.AdresseUebernehmen
                ? CleanOptionalText(hauptmitglied.Plz)
                : CleanOptionalText(request.Plz);
            var ort = request.AdresseUebernehmen
                ? CleanOptionalText(hauptmitglied.Ort)
                : CleanOptionalText(request.Ort);

            return new MitgliedInsertRecord
            {
                HauptmitgliedId = request.HauptmitgliedId,
                Name = CleanRequiredText(request.Nachname),
                Vorname = CleanRequiredText(request.Vorname),
                Adresse = adresse,
                Plz = plz,
                Ort = ort,
                Telefon = CleanOptionalText(request.Telefon),
                Handy = CleanOptionalText(request.Handy),
                Email = CleanOptionalText(request.Email),
                Geburtsdatum = request.Geburtsdatum.HasValue ? NormalizeDateOnly(request.Geburtsdatum.Value) : null,
                MitgliedSeit = request.AlsAntragsteller ? null : NormalizeDateOnly(request.MitgliedSeit!.Value),
                WhatsappEinwilligung = request.WhatsappEinwilligung,
                AufnahmeStatus = request.AlsAntragsteller ? "antrag_offen" : "aufgenommen",
                Aktiv = !request.AlsAntragsteller
            };
        }

        public Task<bool> UpdateArbeitsstundeAsync(ArbeitsstundeRecord record) => ExecuteAsync(
            "UpdateArbeitsstundeAsync",
            async () =>
            {
                if (record == null || record.Id <= 0)
                    return false;

                var client = await EnsureClientAsync();
                await client
                    .From<ArbeitsstundeRecord>()
                    .Where(x => x.Id == record.Id)
                    .Set(x => x.MitgliedId, record.MitgliedId)
                    .Set(x => x.SaisonId, record.SaisonId)
                    .Set(x => x.Datum, record.Datum.Date)
                    .Set(x => x.Stunden, record.Stunden)
                    .Set(x => x.ArtDerArbeit, record.ArtDerArbeit ?? string.Empty)
                    .Set(x => x.Status, ArbeitsstundenPruefprozess.NormalizeStatus(record.Status, record.Freigegeben))
                    .Set(x => x.Freigegeben, record.Freigegeben)
                    .Set(x => x.GenehmigtAm, record.GenehmigtAm)
                    .Set(x => x.GenehmigtVon, record.GenehmigtVon)
                    .Update();

                return true;
            },
            false);
        public Task<bool> SaveDutyDecisionAsync(int id, int year, string action, string date, string reason, decimal? sollstunden = null) => ExecuteAsync(
            "SaveDutyDecisionAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                await client.Rpc("pflichtstunden_soll_beschliessen", new
                {
                    p_id = id, p_jahr = year, p_aktion = action, p_datum = date, p_grund = reason, p_sollstunden = sollstunden
                });
                return true;
            }, false);

        public Task<bool> ReviewArbeitsstundeAsync(int arbeitsstundeId, string aktion, string begruendung, DateTime? datum = null, decimal? stunden = null, string? artDerArbeit = null) => ExecuteAsync(
            "ReviewArbeitsstundeAsync",
            async () =>
            {
                if (arbeitsstundeId <= 0 || string.IsNullOrWhiteSpace(aktion) || string.IsNullOrWhiteSpace(begruendung))
                    return false;

                var client = await EnsureClientAsync();
                await client.Rpc<JsonElement>("review_arbeitsstunde", new
                {
                    p_arbeitsstunde_id = arbeitsstundeId,
                    p_aktion = aktion,
                    p_begruendung = begruendung,
                    p_datum = datum?.Date,
                    p_stunden = stunden,
                    p_art_der_arbeit = artDerArbeit
                });
                return true;
            },
            false);

        public Task<List<ArbeitsstundenPruefverlaufItem>> GetArbeitsstundenPruefverlaufAsync(int arbeitsstundeId) => ExecuteAsync(
            "GetArbeitsstundenPruefverlaufAsync",
            async () =>
            {
                if (arbeitsstundeId <= 0)
                    return new List<ArbeitsstundenPruefverlaufItem>();

                var client = await EnsureClientAsync();
                var response = await client.From<ArbeitsstundenPruefverlaufRecord>()
                    .Where(x => x.ArbeitsstundeId == arbeitsstundeId)
                    .Get();
                var records = response?.Models?.OrderByDescending(x => x.GeprueftAm).ThenByDescending(x => x.Id).ToList()
                    ?? new List<ArbeitsstundenPruefverlaufRecord>();
                if (records.Count == 0)
                    return new List<ArbeitsstundenPruefverlaufItem>();

                var mitgliederById = (await GetMitgliederAsync()).ToDictionary(x => x.Id, x => x);
                return records.Select(record =>
                {
                    var vorherSnapshot = DeserializeArbeitsstundenPruefSnapshot(record.VorherSnapshot);
                    var nachherSnapshot = DeserializeArbeitsstundenPruefSnapshot(record.NachherSnapshot);
                    mitgliederById.TryGetValue(record.GeprueftVon, out var pruefer);
                    return new ArbeitsstundenPruefverlaufItem
                    {
                        Id = record.Id,
                        ArbeitsstundeId = record.ArbeitsstundeId,
                        Aktion = record.Aktion,
                        Begruendung = record.Begruendung,
                        GeprueftVon = record.GeprueftVon,
                        GeprueftVonName = FormatMemberName(pruefer) ?? record.GeprueftVon.ToString(),
                        GeprueftAm = record.GeprueftAm,
                        VorherSnapshot = vorherSnapshot,
                        NachherSnapshot = nachherSnapshot,
                        VorherSummary = vorherSnapshot?.ToSummary(ResolveArbeitsstundenSnapshotMitgliedName(vorherSnapshot, mitgliederById)) ?? string.Empty,
                        NachherSummary = nachherSnapshot?.ToSummary(ResolveArbeitsstundenSnapshotMitgliedName(nachherSnapshot, mitgliederById))
                    };
                }).ToList();
            },
            new List<ArbeitsstundenPruefverlaufItem>());

        private ArbeitsstundenPruefSnapshot? DeserializeArbeitsstundenPruefSnapshot(string? json)
        {
            if (string.IsNullOrWhiteSpace(json))
                return null;

            try
            {
                return JsonSerializer.Deserialize<ArbeitsstundenPruefSnapshot>(json);
            }
            catch (JsonException ex)
            {
                _logger?.LogWarning(ex, "Arbeitsstunden-Prüfsnapshot konnte nicht deserialisiert werden.");
                return null;
            }
        }

        private string? ResolveArbeitsstundenSnapshotMitgliedName(ArbeitsstundenPruefSnapshot? snapshot, IReadOnlyDictionary<int, MitgliedRecord> mitgliederById)
        {
            if (snapshot == null || snapshot.MitgliedId <= 0)
                return null;

            return mitgliederById.TryGetValue(snapshot.MitgliedId, out var mitglied)
                ? FormatMemberName(mitglied)
                : $"Mitglied {snapshot.MitgliedId}";
        }

        public Task<List<(int MitgliedId, string Vorname, string Nachname, int Count)>> GetUnapprovedArbeitsstundenByMitgliedAsync() => ExecuteAsync(
            "GetUnapprovedArbeitsstundenByMitgliedAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client.From<ArbeitsstundeRecord>().Get();
                var offeneArbeitsstunden = response?.Models?
                    .Where(IsArbeitsstundeOffen)
                    .ToList()
                    ?? new List<ArbeitsstundeRecord>();

                if (offeneArbeitsstunden.Count == 0)
                    return new List<(int MitgliedId, string Vorname, string Nachname, int Count)>();

                var mitglieder = await GetMitgliederAsync();
                var operativeMitglieder = mitglieder
                    .Where(OperationalDataFilter.IsOperationalMember)
                    .ToDictionary(x => x.Id, x => x);

                return offeneArbeitsstunden
                    .Where(x => operativeMitglieder.ContainsKey(x.MitgliedId))
                    .GroupBy(x => x.MitgliedId)
                    .Select(g =>
                    {
                        var mitglied = operativeMitglieder[g.Key];
                        return (
                            MitgliedId: g.Key,
                            Vorname: mitglied.Vorname ?? string.Empty,
                            Nachname: mitglied.Name ?? string.Empty,
                            Count: g.Count());
                    })
                    .OrderBy(x => x.Nachname, StringComparer.CurrentCultureIgnoreCase)
                    .ThenBy(x => x.Vorname, StringComparer.CurrentCultureIgnoreCase)
                    .ToList();
            },
            new List<(int MitgliedId, string Vorname, string Nachname, int Count)>());

        public Task<ArbeitsstundenReviewLockResult> TryAcquireArbeitsstundenReviewLockAsync(string userId, int timeoutMinutes = 10) => ExecuteAsync(
            "TryAcquireArbeitsstundenReviewLockAsync",
            async () =>
            {
                if (string.IsNullOrWhiteSpace(userId))
                    return new ArbeitsstundenReviewLockResult();

                var client = await EnsureClientAsync();
                var response = await client.From<ArbeitsstundeRecord>().Get();
                var offeneArbeitsstunden = response?.Models?
                    .Where(IsArbeitsstundeOffen)
                    .ToList()
                    ?? new List<ArbeitsstundeRecord>();

                if (offeneArbeitsstunden.Count == 0)
                    return new ArbeitsstundenReviewLockResult { Acquired = true, LockedByUserId = userId };

                var now = DateTime.SpecifyKind(DateTime.UtcNow, DateTimeKind.Unspecified);
                var aktiveFremdsperre = offeneArbeitsstunden
                    .FirstOrDefault(x => HasActiveArbeitsstundenLock(x, userId, now, timeoutMinutes));

                if (aktiveFremdsperre != null)
                {
                    var blocked = await BuildArbeitsstundenReviewLockResultAsync(false, aktiveFremdsperre.LockedByUserId, aktiveFremdsperre.LockedAt);
                    _logger?.LogInformation("Arbeitsstunden review lock blocked by {LockedByUserId} since {LockedAt}", blocked.LockedByUserId, blocked.LockedAt);
                    return blocked;
                }

                foreach (var record in offeneArbeitsstunden)
                {
                    await client
                        .From<ArbeitsstundeRecord>()
                        .Where(x => x.Id == record.Id)
                        .Set(x => x.LockedByUserId, userId)
                        .Set(x => x.LockedAt, now)
                        .Update();
                }

                _logger?.LogInformation("Arbeitsstunden review lock acquired by {UserId} for {Count} rows", userId, offeneArbeitsstunden.Count);
                return await BuildArbeitsstundenReviewLockResultAsync(true, userId, now);
            },
            new ArbeitsstundenReviewLockResult());

        public Task<bool> RefreshArbeitsstundenReviewLockAsync(string userId, int timeoutMinutes = 10) => ExecuteAsync(
            "RefreshArbeitsstundenReviewLockAsync",
            async () =>
            {
                var result = await TryAcquireArbeitsstundenReviewLockAsync(userId, timeoutMinutes);
                return result.Acquired;
            },
            false);

        public Task<bool> ReleaseArbeitsstundenReviewLockAsync(string userId, bool force = false) => ExecuteAsync(
            "ReleaseArbeitsstundenReviewLockAsync",
            async () =>
            {
                if (string.IsNullOrWhiteSpace(userId) && !force)
                    return false;

                var client = await EnsureClientAsync();
                var response = await client.From<ArbeitsstundeRecord>().Get();
                var lockedRows = response?.Models?
                    .Where(x => force
                        ? !string.IsNullOrWhiteSpace(x.LockedByUserId)
                        : string.Equals(x.LockedByUserId, userId, StringComparison.OrdinalIgnoreCase))
                    .ToList()
                    ?? new List<ArbeitsstundeRecord>();

                foreach (var record in lockedRows)
                {
                    await client
                        .From<ArbeitsstundeRecord>()
                        .Where(x => x.Id == record.Id)
                        .Set(x => x.LockedByUserId, (string?)null)
                        .Set(x => x.LockedAt, (DateTime?)null)
                        .Update();
                }

                if (lockedRows.Count > 0)
                    _logger?.LogInformation("Arbeitsstunden review lock released by {UserId} for {Count} rows", userId, lockedRows.Count);

                return true;
            },
            false);
        public Task<bool> TryLockMitgliedAsync(int mitgliedId, string userId, int timeoutMinutes = 10) => ExecuteAsync(
            "TryLockMitgliedAsync",
            async () =>
            {
                if (!Guid.TryParse(userId, out var userGuid))
                    return false;

                var existing = await GetMitgliedByIdAsync(mitgliedId);
                if (existing == null)
                    return false;

                var now = DateTime.SpecifyKind(DateTime.UtcNow, DateTimeKind.Unspecified);
                var hasActiveForeignLock = existing.LockedByUserId.HasValue
                    && existing.LockedByUserId.Value != userGuid
                    && (!existing.LockedAt.HasValue || existing.LockedAt.Value.AddMinutes(timeoutMinutes) > now);

                if (hasActiveForeignLock)
                    return false;

                var client = await EnsureClientAsync();
                await client
                    .From<MitgliedRecord>()
                    .Where(x => x.Id == mitgliedId)
                    .Set(x => x.LockedByUserId, userGuid)
                    .Set(x => x.LockedAt, now)
                    .Update();

                return true;
            },
            false);

        public Task<bool> ReleaseLockMitgliedAsync(int mitgliedId, string userId, bool force = false) => ExecuteAsync(
            "ReleaseLockMitgliedAsync",
            async () =>
            {
                var existing = await GetMitgliedByIdAsync(mitgliedId);
                if (existing == null)
                    return false;

                if (!existing.LockedByUserId.HasValue)
                    return true;

                if (!force)
                {
                    if (!Guid.TryParse(userId, out var userGuid))
                        return false;

                    if (existing.LockedByUserId.Value != userGuid)
                        return false;
                }

                var client = await EnsureClientAsync();
                await client
                    .From<MitgliedRecord>()
                    .Where(x => x.Id == mitgliedId)
                    .Set(x => x.LockedByUserId, (Guid?)null)
                    .Set(x => x.LockedAt, (DateTime?)null)
                    .Update();

                return true;
            },
            false);
        public Task<bool> TryLockArbeitsstundeAsync(int arbeitsstundeId, string userId, int timeoutMinutes = 10) => Unavailable<bool>();
        public Task<bool> ReleaseLockArbeitsstundeAsync(int arbeitsstundeId, string userId, bool force = false) => Unavailable<bool>();
        public Task<List<DocumentInfo>> GetMitgliedDokumenteAsync(int mitgliedId) => ExecuteAsync(
            "GetMitgliedDokumenteAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client
                    .From<DokumentRecord>()
                    .Where(x => x.MitgliedId == mitgliedId)
                    .Where(x => x.ArchiviertAt == null)
                    .Get();

                return response?.Models?
                    .OrderByDescending(x => x.UpdatedAt)
                    .ThenBy(x => x.Dateiname ?? x.Titel ?? string.Empty, StringComparer.CurrentCultureIgnoreCase)
                    .Select(MapDocumentInfo)
                    .ToList()
                    ?? new List<DocumentInfo>();
            },
            new List<DocumentInfo>());

        public Task<DocumentInfo?> GetDokumentByIdAsync(long dokumentId) => ExecuteAsync<DocumentInfo?>(
            "GetDokumentByIdAsync",
            async () => dokumentId > 0 ? await LoadDokumentInfoByIdAsync(dokumentId) : null,
            null);

        public Task<List<DokumenttypItem>> GetAktiveDokumenttypenAsync() => ExecuteAsync(
            "GetAktiveDokumenttypenAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var types = (await client.From<DokumenttypRecord>().Where(x => x.Aktiv).Get())?.Models ?? [];
                var effects = (await client.From<DokumenttypWirkungRecord>().Get())?.Models ?? [];
                var byType = effects.GroupBy(x => x.DokumenttypId).ToDictionary(x => x.Key, x => (IReadOnlyList<string>)x.Select(item => item.Wirkung).Distinct(StringComparer.Ordinal).ToList());
                return types.OrderBy(x => x.Sortierung).ThenBy(x => x.Bezeichnung, StringComparer.CurrentCultureIgnoreCase)
                    .Select(x => new DokumenttypItem(x.Id, x.Bezeichnung, x.Aktiv, x.Sortierung, byType.GetValueOrDefault(x.Id, Array.Empty<string>())))
                    .ToList();
            }, new List<DokumenttypItem>());

        public Task<List<HistorischePachtbeziehung>> GetPachtbeziehungenForMitgliedAsync(int mitgliedId) => ExecuteAsync(
            "GetPachtbeziehungenForMitgliedAsync",
            async () =>
            {
                if (mitgliedId <= 0) return new List<HistorischePachtbeziehung>();
                var client = await EnsureClientAsync();
                var participations = (await client.From<PachtverhaeltnisBeteiligungRecord>().Where(x => x.MitgliedId == mitgliedId).Get())?.Models ?? [];
                var relationIds = participations.Select(x => x.PachtverhaeltnisId).Distinct().ToHashSet();
                if (relationIds.Count == 0) return new List<HistorischePachtbeziehung>();
                var relations = ((await client.From<PachtverhaeltnisRecord>().Get())?.Models ?? []).Where(x => relationIds.Contains(x.Id)).ToDictionary(x => x.Id);
                var parcels = (await GetAllParzellenAsync()).ToDictionary(x => (long)x.Id);
                return participations.Where(x => relations.ContainsKey(x.PachtverhaeltnisId)).Select(x =>
                {
                    var relation = relations[x.PachtverhaeltnisId];
                    parcels.TryGetValue(relation.ParzelleId, out var parcel);
                    return new HistorischePachtbeziehung(relation.Id, relation.ParzelleId, parcel?.GartenNr ?? relation.ParzelleId.ToString(), parcel?.Anlage ?? string.Empty, x.Rolle, x.GueltigAb, x.GueltigBis, relation.UrspruenglicherPachtbeginn, relation.BeendetAm);
                }).OrderByDescending(x => x.GueltigAb).ToList();
            }, new List<HistorischePachtbeziehung>());

        private async Task<string> SendHistoricalContractRpcAsync(string rpc, object parameters)
        {
            var token = await _authService.GetAccessTokenAsync();
            if (string.IsNullOrWhiteSpace(token)) throw new InvalidOperationException("Die aktuelle Anmeldung ist abgelaufen.");
            var endpoint = new Uri(new Uri(_supabaseUrl.TrimEnd('/') + "/"), $"rest/v1/rpc/{rpc}");
            using var request = new HttpRequestMessage(HttpMethod.Post, endpoint)
            { Content = new StringContent(JsonSerializer.Serialize(parameters), Encoding.UTF8, "application/json") };
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
            request.Headers.Add("apikey", _publishableKey);
            using var response = await _documentUploadHttpClient.SendAsync(request);
            if (!response.IsSuccessStatusCode) throw new HttpRequestException($"Historischer Vertragsbereich konnte nicht geladen werden (HTTP {(int)response.StatusCode}).");
            var body = await response.Content.ReadAsStringAsync();
            return body;
        }

        private async Task<List<T>> LoadHistoricalContractLookupAsync<T>(string rpc, object parameters)
            => JsonSerializer.Deserialize<List<T>>(await SendHistoricalContractRpcAsync(rpc, parameters), new JsonSerializerOptions { PropertyNameCaseInsensitive = true })
                ?? throw new InvalidOperationException("Der Server lieferte keinen historischen Vertragsbereich.");

        public Task<List<HistoricalContractLookupMember>> GetHistoricalContractMembersAsync()
            => LoadHistoricalContractLookupAsync<HistoricalContractLookupMember>("get_historical_contract_members", new { });

        public async Task<List<HistorischePachtbeziehung>> GetHistoricalContractLeaseRelationshipsAsync(int mitgliedId)
        {
            if (mitgliedId <= 0) throw new ArgumentOutOfRangeException(nameof(mitgliedId));
            var rows = await LoadHistoricalContractLookupAsync<HistoricalContractLookupLease>("get_historical_contract_lease_relationships", new { p_mitglied_id = mitgliedId });
            return rows.Select(row => new HistorischePachtbeziehung(row.PachtverhaeltnisId, row.ParzelleId, row.GartenNr ?? "–", row.Anlage ?? string.Empty,
                row.Rolle, row.GueltigAb, row.GueltigBis, row.UrspruenglicherPachtbeginn, row.BeendetAm)).ToList();
        }

        public Task<List<HistoricalContractLegacyOccupancy>> GetHistoricalContractLegacyOccupanciesAsync(int mitgliedId)
        {
            if (mitgliedId <= 0) throw new ArgumentOutOfRangeException(nameof(mitgliedId));
            return LoadHistoricalContractLookupAsync<HistoricalContractLegacyOccupancy>("get_historical_contract_legacy_occupancies", new { p_mitglied_id = mitgliedId });
        }

        public Task<List<HistoricalContractDocumentLink>> GetHistoricalContractDocumentsAsync(int mitgliedId)
        {
            if (mitgliedId <= 0) throw new ArgumentOutOfRangeException(nameof(mitgliedId));
            return LoadHistoricalContractLookupAsync<HistoricalContractDocumentLink>("get_historical_contract_documents", new { p_mitglied_id = mitgliedId });
        }

        public async Task<LoadedDocument> LoadHistoricalContractDocumentAsync(long documentId)
        {
            if (documentId <= 0) throw new ArgumentOutOfRangeException(nameof(documentId));
            var document = await LoadDokumentInfoByIdAsync(documentId);
            var bytes = await DownloadDokumentFromProxyAsync(documentId, "download_historical_contract");
            if (bytes is not { Length: > 0 }) throw new InvalidOperationException("Das historische Vertragsdokument konnte nicht geöffnet werden.");
            return new LoadedDocument(document, bytes);
        }

        public async Task<List<HistoricalContractHistoryEntry>> GetHistoricalContractHistoryAsync(IReadOnlyList<long> pachtverhaeltnisIds, DateOnly vertragsdatum)
        {
            if (pachtverhaeltnisIds.Count == 0) return [];
            var client = await EnsureClientAsync();
            var rows = await client.Rpc<List<HistoricalContractHistoryEntry>>("get_historische_pachtvertragsvorschau", new { p_pachtverhaeltnis_ids = pachtverhaeltnisIds.Distinct().ToArray(), p_vertragsdatum = vertragsdatum.ToString("yyyy-MM-dd") });
            return rows?.ToList() ?? [];
        }

        public async Task<List<HistorischeWartungsvertragZuordnung>> GetHistorischeWartungsvertragZuordnungenForMitgliedAsync(int mitgliedId)
        {
            if (mitgliedId <= 0) return [];
            var mainMemberId = await ResolveHomeMitgliedIdAsync(mitgliedId);
            // Historische Wartungsnachweise gehören zum Hauptmitglied. Für ein
            // Nebenmitglied darf der Altimport weder eine Zuordnung anbieten noch
            // das Dokument implizit auf das Hauptmitglied umhängen; die RPC würde
            // diese Kombination ebenfalls ablehnen.
            if (mainMemberId != mitgliedId) return [];
            var assignments = await GetWartungsvertraegeForMitgliedAsync(mitgliedId);
            return assignments.Select(x => new HistorischeWartungsvertragZuordnung(x.ZuordnungId, x.Id, x.Titel, mainMemberId, x.GueltigAb, x.GueltigBis)).ToList();
        }

        public async Task<HistorischesDokumentRegistrierungResult> RegisterHistorischesDokumentAsync(HistorischesDokumentRegistrierungRequest request)
        {
            var client = await EnsureClientAsync();
            var rows = await client.Rpc<List<HistorischesDokumentRegistrierungResult>>("register_historisches_dokument", new
            {
                p_dokument_id = request.DokumentId, p_dokumenttyp_id = request.DokumenttypId, p_dokumentdatum = request.Dokumentdatum.ToString("yyyy-MM-dd"),
                p_unterzeichnet = request.Unterzeichnet, p_pachtverhaeltnis_id = request.PachtverhaeltnisId, p_wartungsvertrag_zuordnung_id = request.WartungsvertragZuordnungId
            });
            return rows?.SingleOrDefault() ?? throw new InvalidOperationException("Die fachliche Dokumentzuordnung wurde nicht bestätigt.");
        }

        public async Task<HistoricalContractOperationState?> GetHistoricalContractOperationAsync(Guid operationId)
        {
            if (operationId == Guid.Empty) throw new ArgumentException("Vorgangs-ID fehlt.", nameof(operationId));
            return JsonSerializer.Deserialize<HistoricalContractOperationState>(await SendHistoricalContractRpcAsync("get_historical_contract_operation", new { p_operation_id = operationId }), new JsonSerializerOptions { PropertyNameCaseInsensitive = true });
        }

        public async Task<List<HistoricalContractRegistrationResult>> RegisterHistoricalContractAsync(HistoricalContractRegistrationRequest request)
        {
            if (request.OperationId is null || request.OperationId == Guid.Empty || request.DokumentId <= 0 || (request.PachtverhaeltnisIds.Count == 0 && request.LegacyBelegungIds is not { Count: > 0 }) || request.VertragsparteiMitgliedIds.Count == 0)
                throw new ArgumentException("Historischer Vertrag benötigt Dokument, Pachtbeziehung und Vertragspartei.");
            var payload = new
            {
                p_dokument_id = request.DokumentId,
                p_operation_id = request.OperationId,
                p_dokumenttyp_code = request.DokumenttypCode,
                p_vertragsdatum = request.Vertragsdatum.ToString("yyyy-MM-dd"),
                p_unterzeichnet = request.Unterzeichnet,
                p_pachtverhaeltnis_ids = request.PachtverhaeltnisIds.ToArray(),
                p_vorherige_enddaten = request.VorherigeEnddaten.ToDictionary(x => x.Key.ToString(), x => x.Value.ToString("yyyy-MM-dd")),
                p_mitglied_seit_korrektur_mitglied_id = request.MitgliedSeitKorrekturMitgliedId,
                p_mitglied_seit_korrektur_datum = request.MitgliedSeitKorrekturDatum?.ToString("yyyy-MM-dd"),
                p_vertragspartei_mitglied_ids = request.VertragsparteiMitgliedIds.ToArray(),
                p_mitgliedschaftsenden = request.Mitgliedschaftsenden.Select(x => new { mitglied_id = x.MitgliedId, mitglied_ende = x.MitgliedEnde.ToString("yyyy-MM-dd") }).ToArray(),
                p_aktiv_status_aenderungen = request.AktivStatusAenderungen.Select(x => new { mitglied_id = x.MitgliedId, aktiv = x.Aktiv }).ToArray()
            };
            string body;
            if (request.LegacyBelegungIds is { Count: > 0 })
            {
                var parameters = JsonSerializer.SerializeToElement(payload).EnumerateObject().ToDictionary(x => x.Name, x => x.Value);
                parameters["p_belegung_ids"] = JsonSerializer.SerializeToElement(request.LegacyBelegungIds);
                body = await SendHistoricalContractRpcAsync("register_historischen_pachtvertrag_mit_belegung", parameters);
            }
            else body = await SendHistoricalContractRpcAsync("register_historischen_pachtvertrag", payload);
            return JsonSerializer.Deserialize<List<HistoricalContractRegistrationResult>>(body, new JsonSerializerOptions { PropertyNameCaseInsensitive = true, PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower }) ?? throw new InvalidOperationException("Die historische Vertragsregistrierung wurde nicht bestätigt.");
        }

        public async Task<HistorischeVertragsnummerResult> ReserveHistorischeVertragsnummerAsync(long dokumentId)
        {
            if (dokumentId <= 0) throw new ArgumentOutOfRangeException(nameof(dokumentId));
            var token = await _authService.GetAccessTokenAsync();
            if (string.IsNullOrWhiteSpace(token)) throw new InvalidOperationException("Die aktuelle Anmeldung ist abgelaufen. Bitte erneut anmelden.");
            if (string.IsNullOrWhiteSpace(_supabaseUrl) || string.IsNullOrWhiteSpace(_publishableKey)) throw new InvalidOperationException("Supabase-URL oder Publishable Key ist nicht konfiguriert.");

            var endpoint = new Uri(new Uri(_supabaseUrl.TrimEnd('/') + "/"), $"functions/v1/{DokumentUploadFunctionName}");
            using var message = new HttpRequestMessage(HttpMethod.Post, endpoint)
            {
                Content = new StringContent(JsonSerializer.Serialize(new { action = "reserve_historical_contract_number", document_id = dokumentId }), Encoding.UTF8, "application/json")
            };
            message.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
            message.Headers.Add("apikey", _publishableKey);
            using var response = await _documentUploadHttpClient.SendAsync(message, HttpCompletionOption.ResponseHeadersRead);
            var body = await response.Content.ReadAsStringAsync();
            var result = DeserializeHistorischeVertragsnummerResponse(body);
            if (!response.IsSuccessStatusCode)
                throw new InvalidOperationException(result?.Message ?? "Die historische Vertragsnummer konnte nicht zugewiesen werden.");
            if (result?.Nummer is < 80000 or > 89999)
                throw new InvalidOperationException("Die historische Vertragsnummer-Antwort ist ungültig.");
            return new HistorischeVertragsnummerResult(result.Nummer.Value, result.Titel ?? $"Vertrags-Nr. {result.Nummer}", result.PdfGestempelt);
        }

        public async Task<DokumentNachweisstatus?> GetMitgliedsantragNachweisstatusAsync(int mitgliedId)
        {
            if (mitgliedId <= 0) return null;
            var client = await EnsureClientAsync();
            var row = (await client.From<MitgliedsantragNachweisstatusRecord>().Where(x => x.MitgliedId == mitgliedId).Get())?.Models?.SingleOrDefault();
            return row == null ? null : new DokumentNachweisstatus(row.Nachweisstatus, row.Dokumentdatum, row.DokumentId);
        }

        public async Task<DokumentNachweisstatus?> GetPachtvertragNachweisstatusAsync(long pachtverhaeltnisId)
        {
            if (pachtverhaeltnisId <= 0) return null;
            var client = await EnsureClientAsync();
            var row = (await client.From<PachtvertragNachweisstatusRecord>().Where(x => x.PachtverhaeltnisId == pachtverhaeltnisId).Get())?.Models?.SingleOrDefault();
            return row == null ? null : new DokumentNachweisstatus(row.Nachweisstatus, row.Vertragsdatum, row.DokumentId, row.PachtvertragsfassungId);
        }

        public async Task PreparePachtvertragErsatzAsync(long vorgaengerFassungId, Guid assignedTo)
        {
            if (vorgaengerFassungId <= 0 || assignedTo == Guid.Empty)
                throw new ArgumentException("Vorgängerfassung und Benutzer sind erforderlich.");
            await (await EnsureClientAsync()).Rpc("prepare_pachtvertrag_ersatz", new
            {
                p_vorgaenger_fassung_id = vorgaengerFassungId,
                p_assigned_to = assignedTo
            });
        }

        public async Task<DokumentNachweisstatus?> GetWartungsvertragNachweisstatusAsync(long wartungsvertragZuordnungId)
        {
            if (wartungsvertragZuordnungId <= 0) return null;
            var client = await EnsureClientAsync();
            var row = (await client.From<WartungsvertragNachweisstatusRecord>().Where(x => x.WartungsvertragZuordnungId == wartungsvertragZuordnungId).Get())?.Models?.SingleOrDefault();
            return row == null ? null : new DokumentNachweisstatus(row.Nachweisstatus, row.Dokumentdatum, row.DokumentId);
        }

        public Task<List<MembershipBoardReviewRecord>> GetMembershipBoardReviewsAsync() => ExecuteAsync(
            "GetMembershipBoardReviewsAsync",
            async () => (await (await EnsureClientAsync()).Rpc<MembershipBoardReviewRecord[]>("fr209_list_board_reviews", new { p_bearbeitung_id = (long?)null }))?.OrderByDescending(x => x.GestartetAm).ToList() ?? [], []);

        public Task<MembershipBoardReviewDetail?> GetMembershipBoardReviewDetailAsync(long reviewId) => ExecuteAsync<MembershipBoardReviewDetail?>(
            "GetMembershipBoardReviewDetailAsync",
            async () =>
            {
                if (reviewId <= 0) return null;
                var client = await EnsureClientAsync();
                var review = (await client.Rpc<MembershipBoardReviewRecord[]>("fr209_list_board_reviews", new { p_bearbeitung_id = reviewId }))?.SingleOrDefault();
                if (review is null) return null;
                var people = (await client.From<MembershipBoardSnapshotPersonRecord>().Where(x => x.VorstandsbearbeitungId == reviewId).Get())?.Models ?? [];
                var personIds = people.Select(x => x.Id).ToHashSet();
                var sources = (await client.From<MembershipBoardAuthorizationSourceRecord>().Get())?.Models?
                    .Where(x => personIds.Contains(x.SnapshotPersonId)).GroupBy(x => x.SnapshotPersonId)
                    .ToDictionary(x => x.Key, x => (IReadOnlyList<string>)x.Select(FormatBoardAuthorizationSource).Distinct().ToList())
                    ?? new Dictionary<long, IReadOnlyList<string>>();
                var votes = (await client.From<MembershipBoardVoteRecord>().Get())?.Models?
                    .Where(x => personIds.Contains(x.SnapshotPersonId)).GroupBy(x => x.SnapshotPersonId)
                    .ToDictionary(x => x.Key, x => x.OrderByDescending(v => v.Version).First())
                    ?? new Dictionary<long, MembershipBoardVoteRecord>();
                return new MembershipBoardReviewDetail(review, people.OrderBy(x => x.NameSnapshot).Select(person =>
                {
                    votes.TryGetValue(person.Id, out var vote);
                    return new MembershipBoardVote(person.Id, person.MitgliedId, person.NameSnapshot, vote?.Stimme, vote?.NeinBegruendung, vote?.AbgegebenAm, sources.GetValueOrDefault(person.Id, []));
                }).ToList());
            }, null);

        public async Task VoteMembershipBoardReviewAsync(long reviewId, string vote, string? noReason)
        {
            if (reviewId <= 0 || vote is not ("ja" or "nein")) throw new ArgumentException("Ungültige Stimmabgabe.");
            await (await EnsureClientAsync()).Rpc<long>("stimme_mitgliedsaufnahme_ab", new { p_bearbeitung_id = reviewId, p_stimme = vote, p_nein_begruendung = vote == "nein" ? string.IsNullOrWhiteSpace(noReason) ? null : noReason.Trim() : null });
        }

        public async Task<bool> CanDecideMembershipBoardReviewAsync()
            => await (await EnsureClientAsync()).Rpc<bool>("kann_mitgliedsaufnahme_entscheiden", new { });

        public async Task DecideMembershipBoardReviewAsync(long reviewId, string result, string path, DateOnly? meetingDate, string? reason, DateOnly? admissionDate)
        {
            if (reviewId <= 0) throw new ArgumentOutOfRangeException(nameof(reviewId));
            await (await EnsureClientAsync()).Rpc("entscheide_mitgliedsaufnahme", new
            {
                p_bearbeitung_id = reviewId, p_ergebnis = result, p_weg = path,
                p_sitzungsdatum = meetingDate?.ToString("yyyy-MM-dd"), p_begruendung = string.IsNullOrWhiteSpace(reason) ? null : reason.Trim(),
                p_aufnahmedatum = admissionDate?.ToString("yyyy-MM-dd")
            });
        }

        public Task GenerateMembershipDecisionDocumentAsync(long memberId, long processId)
        {
            if (memberId <= 0 || processId <= 0) throw new ArgumentOutOfRangeException(nameof(processId));
            return PostMembershipDecisionDocumentAsync("kgv-generate-contract", new
            {
                action = "finalize", type = "aufnahmebestaetigung", member_id = memberId, kommunikationsvorgang_id = processId
            });
        }

        public async Task SendMembershipDecisionDocumentAsync(long processId)
        {
            if (processId <= 0) throw new ArgumentOutOfRangeException(nameof(processId));
            var client = await EnsureClientAsync();
            var dispatchId = await client.Rpc<long>("prepare_contract_dispatch", new
            {
                p_kommunikationsvorgang_id = processId, p_erneuter_versand_von_id = (long?)null
            });
            if (dispatchId <= 0) throw new InvalidOperationException("Die Versandinstanz konnte nicht vorbereitet werden.");
            await PostMembershipDecisionDocumentAsync("kgv-send-contract-documents", new { versandinstanz_id = dispatchId });
        }

        private async Task PostMembershipDecisionDocumentAsync(string function, object payload)
        {
            var token = await _authService.GetAccessTokenAsync();
            if (string.IsNullOrWhiteSpace(token)) throw new InvalidOperationException("Eine gültige Anmeldung ist erforderlich.");
            using var request = new HttpRequestMessage(HttpMethod.Post, $"{_supabaseUrl.TrimEnd('/')}/functions/v1/{function}");
            request.Headers.Add("apikey", _publishableKey);
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
            request.Content = new StringContent(JsonSerializer.Serialize(payload), Encoding.UTF8, "application/json");
            using var response = await _documentUploadHttpClient.SendAsync(request);
            if (!response.IsSuccessStatusCode)
                throw new InvalidOperationException($"Der Server konnte die Aktion nicht abschließen ({(int)response.StatusCode}).");
        }

        private static string FormatBoardAuthorizationSource(MembershipBoardAuthorizationSourceRecord source)
            => source.Berechtigungsart == "vertretung" && !string.IsNullOrWhiteSpace(source.VertreteneFunktionsbezeichnungSnapshot)
                ? $"Vertretung für {source.VertreteneFunktionsbezeichnungSnapshot}" : source.FunktionsbezeichnungSnapshot;

        public async Task<LoadedDocument> LoadDokumentByIdAsync(long documentId)
        {
            if (documentId <= 0)
                throw new ArgumentOutOfRangeException(nameof(documentId), "Die Dokument-ID muss größer als 0 sein.");

            var document = await LoadDokumentInfoByIdAsync(documentId);
            var content = await DownloadDokumentContentAsync(document);
            if (content == null || content.Length == 0)
                throw new InvalidOperationException($"Der Inhalt des Dokuments mit ID {documentId} konnte nicht geladen werden.");

            return new LoadedDocument(document, content);
        }

        private async Task<DocumentInfo> LoadDokumentInfoByIdAsync(long documentId)
        {
            if (string.IsNullOrWhiteSpace(_supabaseUrl) || string.IsNullOrWhiteSpace(_publishableKey))
                throw new InvalidOperationException("Supabase-URL oder Publishable Key ist nicht konfiguriert.");

            var token = await _authService.GetAccessTokenAsync();
            if (string.IsNullOrWhiteSpace(token))
                throw new InvalidOperationException("Die aktuelle Anmeldung ist abgelaufen. Bitte erneut anmelden.");

            var endpoint = new Uri(new Uri(_supabaseUrl.TrimEnd('/') + "/"), $"rest/v1/dokument?id=eq.{documentId}&select=*");
            using var request = new HttpRequestMessage(HttpMethod.Get, endpoint);
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
            request.Headers.Add("apikey", _publishableKey);

            using var response = await _documentUploadHttpClient.SendAsync(request, HttpCompletionOption.ResponseHeadersRead);
            if (!response.IsSuccessStatusCode)
                throw new HttpRequestException($"Dokument-Metadaten konnten nicht geladen werden (HTTP {(int)response.StatusCode}).");

            var rawBody = await response.Content.ReadAsStringAsync();
            List<DokumentRecord>? records;
            try
            {
                records = JsonSerializer.Deserialize<List<DokumentRecord>>(rawBody, new JsonSerializerOptions
                {
                    PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower
                });
            }
            catch (JsonException ex)
            {
                throw new InvalidOperationException("Ungültige Serverantwort beim Laden der Dokument-Metadaten.", ex);
            }

            if (records == null)
                throw new InvalidOperationException("Ungültige Serverantwort beim Laden der Dokument-Metadaten.");

            if (records.Count == 0)
                throw new KeyNotFoundException($"Dokument mit ID {documentId} wurde nicht gefunden.");

            if (records.Count != 1 || records[0].Id != documentId)
                throw new InvalidOperationException("Ungültige Serverantwort beim Laden der Dokument-Metadaten.");

            return MapDocumentInfo(records[0]);
        }

        public Task<bool> HasSignedPachtvertragAsync(int parzelleId) => ExecuteAsync(
            "HasSignedPachtvertragAsync",
            async () =>
            {
                if (parzelleId <= 0)
                    return false;

                var client = await EnsureClientAsync();
                var response = await client
                    .From<DokumentRecord>()
                    .Where(x => x.ParzelleId == parzelleId)
                    .Where(x => x.ArchiviertAt == null)
                    .Get();

                return HasSignedFormularDokument(response?.Models, FormularDokumentTyp.Pachtvertrag);
            },
            false);

        public async Task<AktivesPachtverhaeltnisStatus> GetAktivesPachtverhaeltnisStatusAsync(int parzelleId)
        {
            if (parzelleId <= 0) throw new ArgumentOutOfRangeException(nameof(parzelleId));
            var client = await EnsureClientAsync();
            var response = await client.From<PachtverhaeltnisRecord>()
                .Where(x => x.ParzelleId == parzelleId)
                .Where(x => x.BeendetAm == null)
                .Get();
            var active = response?.Models?.ToList() ?? [];
            if (active.Count > 1) throw new InvalidOperationException("Für die Parzelle bestehen mehrere aktive Pachtverhältnisse.");
            if (active.Count == 0) return new AktivesPachtverhaeltnisStatus(null, 0);
            var versions = await client.From<PachtvertragsfassungRecord>()
                .Where(x => x.PachtverhaeltnisId == active[0].Id)
                .Get();
            return new AktivesPachtverhaeltnisStatus(active[0].Id, versions?.Models?.Count ?? 0);
        }

        public async Task<bool> HasSignedMitgliedsantragAsync(int mitgliedId)
        {
            if (mitgliedId <= 0)
                return false;

            var client = await EnsureClientAsync();
            var response = await client
                .From<DokumentRecord>()
                .Where(x => x.MitgliedId == mitgliedId)
                .Get();

            return HasSignedFormularDokument(response?.Models, FormularDokumentTyp.Mitgliedsantrag);
        }

        public async Task<DokumentUploadResult> CreateMitgliedsantragDokumentAsync(int mitgliedId, string status = FormularDokumentStatus.Unsigniert)
        {
            if (mitgliedId <= 0)
                return DokumentUploadResult.Fail("Bitte zuerst ein gültiges Mitglied auswählen.", "VALIDATION");

            try
            {
                var member = await GetMitgliedByIdAsync(mitgliedId);
                if (member == null)
                    return DokumentUploadResult.Fail("Mitglied konnte nicht geladen werden.", "NOT_FOUND");

                if (!OperationalDataFilter.IsOperationalMember(member))
                    return DokumentUploadResult.Fail("Für dieses Mitglied kann aktuell kein Antrag erzeugt werden.", "NOT_OPERATIONAL");

                var saisons = await GetSaisonRecordsAsync();
                var vorschlag = MitgliedsantragBeitragHelper.CreateSuggestion(member, saisons);
                return await CreateMitgliedsantragDokumentInternalAsync(
                    member,
                    MitgliedsantragBeitragHelper.NormalizeBeitrag(vorschlag.Jahresbeitrag),
                    vorschlag.BeginnDatum,
                    status);
            }
            catch (DocumentPipelineException ex)
            {
                LogDocumentPipelineFailure(ex);
                return DokumentUploadResult.Fail(ex.Message, ex.DiagnosticCode);
            }
            catch (InvalidOperationException ex)
            {
                _logger?.LogWarning(ex, "CreateMitgliedsantragDokumentAsync validation failed for MitgliedId={MitgliedId}", mitgliedId);
                return DokumentUploadResult.Fail(ex.Message, "VALIDATION");
            }
            catch (Exception ex)
            {
                _logger?.LogError(ex, "CreateMitgliedsantragDokumentAsync failed for MitgliedId={MitgliedId}", mitgliedId);
                return DokumentUploadResult.Fail("Mitgliedsantrag konnte aktuell nicht erzeugt werden.", "UNEXPECTED");
            }
        }

        public async Task<DokumentUploadResult> CreateMitgliedsantragDokumentAsync(MitgliedsantragDokumentRequest request)
        {
            if (request == null || request.MitgliedId <= 0)
                return DokumentUploadResult.Fail("Bitte zuerst ein gültiges Mitglied auswählen.", "VALIDATION");

            try
            {
                var member = await GetMitgliedByIdAsync(request.MitgliedId);
                if (member == null)
                    return DokumentUploadResult.Fail("Mitglied konnte nicht geladen werden.", "NOT_FOUND");

                if (!OperationalDataFilter.IsOperationalMember(member))
                    return DokumentUploadResult.Fail("Für dieses Mitglied kann aktuell kein Antrag erzeugt werden.", "NOT_OPERATIONAL");

                var beginnDatum = request.BeginnDatum == default
                    ? (member.MitgliedSeit ?? DateTime.Today)
                    : request.BeginnDatum;
                var mitgliedsbeitrag = MitgliedsantragBeitragHelper.NormalizeBeitrag(request.Mitgliedsbeitrag);
                return await CreateMitgliedsantragDokumentInternalAsync(member, mitgliedsbeitrag, beginnDatum, request.Status);
            }
            catch (DocumentPipelineException ex)
            {
                LogDocumentPipelineFailure(ex);
                return DokumentUploadResult.Fail(ex.Message, ex.DiagnosticCode);
            }
            catch (InvalidOperationException ex)
            {
                _logger?.LogWarning(ex, "CreateMitgliedsantragDokumentAsync(request) validation failed for MitgliedId={MitgliedId}", request?.MitgliedId);
                return DokumentUploadResult.Fail(ex.Message, "VALIDATION");
            }
            catch (Exception ex)
            {
                _logger?.LogError(ex, "CreateMitgliedsantragDokumentAsync(request) failed for MitgliedId={MitgliedId}", request?.MitgliedId);
                return DokumentUploadResult.Fail("Mitgliedsantrag konnte aktuell nicht erzeugt werden.", "UNEXPECTED");
            }
        }

        public Task<DokumentUploadRequest?> BuildMitgliedsantragPreviewAsync(MitgliedsantragDokumentRequest request) => ExecuteAsync<DokumentUploadRequest?>(
            "BuildMitgliedsantragPreviewAsync",
            async () =>
            {
                var context = await ResolveMitgliedsantragRequestAsync(request);
                return await MitgliedsantragDokumentFactory.CreateUploadRequestAsync(context.Member, context.Mitgliedsbeitrag, context.Aufnahmegebuehr, context.BeginnDatum, context.GesetzlicherVertreterSnapshot, context.ZweitePrivateParteiArt, context.VereinskonfigurationSnapshot, FormularDokumentStatus.Unsigniert, _pdfTemplateProvider, request.VereinsunterlagenNachweis, request.Antragsnummer);
            },
            null);

        public Task<DokumentUploadResult> CreateSignedMitgliedsantragDokumentAsync(
            MitgliedsantragDokumentRequest request,
            DigitalSignatureCapture antragSignatureCapture,
            DigitalSignatureCapture datenschutzSignatureCapture,
            DigitalSignatureCapture vereinSignatureCapture,
            DigitalSignatureCapture? zweitePrivateParteiAntragSignatureCapture = null,
            DigitalSignatureCapture? zweitePrivateParteiDatenschutzSignatureCapture = null) => ExecuteAsync(
            "CreateSignedMitgliedsantragDokumentAsync",
            async () =>
            {
                if (antragSignatureCapture == null || !antragSignatureCapture.HasContent)
                    return DokumentUploadResult.Fail("Bitte zuerst die Unterschrift zum Mitgliedsantrag erfassen.", "VALIDATION");
                if (datenschutzSignatureCapture == null || !datenschutzSignatureCapture.HasContent)
                    return DokumentUploadResult.Fail("Bitte zusätzlich die Unterschrift zur Datenschutzerklärung erfassen.", "VALIDATION");
                if (vereinSignatureCapture == null || !vereinSignatureCapture.HasContent)
                    return DokumentUploadResult.Fail("Bitte zusätzlich die Unterschrift für den Verein erfassen.", "VALIDATION");

                var context = await ResolveMitgliedsantragRequestAsync(request);
                if (context.ZweitePrivateParteiArt != MitgliedsantragZweitePrivateParteiArt.Keine
                    && (zweitePrivateParteiAntragSignatureCapture == null || !zweitePrivateParteiAntragSignatureCapture.HasContent
                        || zweitePrivateParteiDatenschutzSignatureCapture == null || !zweitePrivateParteiDatenschutzSignatureCapture.HasContent))
                {
                    var rolle = context.ZweitePrivateParteiArt == MitgliedsantragZweitePrivateParteiArt.Nebenmitglied ? "Nebenmitglieds" : "gesetzlichen Vertretung";
                    return DokumentUploadResult.Fail($"Die Unterschriften des {rolle} für Antrag und Datenschutzerklärung sind erforderlich.", "VALIDATION");
                }

                if (context.IstMinderjaehrig)
                {
                    var vertreterMitgliedId = await EnsureGesetzlicherVertreterMitgliedAsync(context, request);
                    var savedRelation = await SaveGesetzlichenVertreterAsync(new GesetzlicherVertreterSaveRequest
                    {
                        MinderjaehrigesMitgliedId = context.Member.Id,
                        VertreterMitgliedId = vertreterMitgliedId,
                        GueltigAb = context.BeginnDatum,
                        Bemerkung = "Automatisch aus Mitgliedsantrag übernommen."
                    });

                    if (savedRelation == null)
                        return DokumentUploadResult.Fail("Gesetzlicher Vertreter konnte nicht gespeichert werden.", "VALIDATION");
                }

                var previewUploadRequest = await MitgliedsantragDokumentFactory.CreateUploadRequestAsync(context.Member, context.Mitgliedsbeitrag, context.Aufnahmegebuehr, context.BeginnDatum, context.GesetzlicherVertreterSnapshot, context.ZweitePrivateParteiArt, context.VereinskonfigurationSnapshot, FormularDokumentStatus.Unsigniert, _pdfTemplateProvider, request.VereinsunterlagenNachweis);
                var finalUploadRequest = await MitgliedsantragDokumentFactory.CreateUploadRequestAsync(context.Member, context.Mitgliedsbeitrag, context.Aufnahmegebuehr, context.BeginnDatum, context.GesetzlicherVertreterSnapshot, context.ZweitePrivateParteiArt, context.VereinskonfigurationSnapshot, FormularDokumentStatus.Signiert, _pdfTemplateProvider, request.VereinsunterlagenNachweis);
                var signatures = new List<PdfSignatureCaptureAssignment>
                {
                    new("unterschrift_antragsteller", antragSignatureCapture)
                };
                if (context.ZweitePrivateParteiArt != MitgliedsantragZweitePrivateParteiArt.Keine)
                {
                    signatures.Add(new PdfSignatureCaptureAssignment("unterschrift_vertreter", zweitePrivateParteiAntragSignatureCapture!));
                    signatures.Add(new PdfSignatureCaptureAssignment("datenschutz_unterschrift_vertreter", zweitePrivateParteiDatenschutzSignatureCapture!));
                }
                signatures.Add(new PdfSignatureCaptureAssignment("unterschrift_verein", vereinSignatureCapture));
                signatures.Add(new PdfSignatureCaptureAssignment("datenschutz_unterschrift_antragsteller", datenschutzSignatureCapture));

                return await FinalizeAndStoreGeneratedDocumentAsync(previewUploadRequest, finalUploadRequest, signatures);
            },
            DokumentUploadResult.Fail("Mitgliedsantrag konnte aktuell nicht signiert gespeichert werden.", "UNEXPECTED"));

        private async Task<DokumentUploadResult> CreateMitgliedsantragDokumentInternalAsync(MitgliedRecord member, decimal mitgliedsbeitrag, DateTime beginnDatum, string? status)
        {
            var gesetzlicherVertreter = await ResolveGesetzlicherVertreterAsync(member.Id, beginnDatum);
            var bankverbindungSnapshot = await ResolveVereinskonfigurationSnapshotAsync();
            var aufnahmegebuehr = await ResolveMitgliedsantragAufnahmegebuehrAsync(beginnDatum);
            var uploadRequest = await MitgliedsantragDokumentFactory.CreateUploadRequestAsync(member, mitgliedsbeitrag, aufnahmegebuehr, beginnDatum,
                gesetzlicherVertreter.IstMinderjaehrig ? BuildMitgliedsantragVertreterSnapshot(gesetzlicherVertreter.Vorbelegung) : null,
                gesetzlicherVertreter.IstMinderjaehrig ? MitgliedsantragZweitePrivateParteiArt.GesetzlicherVertreter : MitgliedsantragZweitePrivateParteiArt.Keine,
                bankverbindungSnapshot, status, _pdfTemplateProvider);
            return await CreateDokumentAsync(uploadRequest);
        }

        private async Task<int> LoadMitgliedsantragAntragsnummerAsync(long kommunikationsvorgangId)
        {
            var client = await EnsureClientAsync();
            var response = await client.From<FachnummerReservierungRecord>()
                .Where(x => x.QuelleArt == "kommunikationsvorgang")
                .Where(x => x.QuelleId == kommunikationsvorgangId)
                .Get();
            var reservation = response.Models?.SingleOrDefault(x => x.Art == "mitgliedsantrag");
            if (reservation is null || reservation.Nummer is < 10000 or > 19999)
                throw new InvalidOperationException("Für den signaturbereiten Mitgliedsantrag fehlt eine gültige reservierte Antragsnummer.");
            return reservation.Nummer;
        }

        private async Task<(MitgliedRecord Member, decimal Mitgliedsbeitrag, decimal Aufnahmegebuehr, DateTime BeginnDatum, bool IstMinderjaehrig, MitgliedsantragVertreterSnapshot? GesetzlicherVertreterSnapshot, int? GesetzlicherVertreterMitgliedId, MitgliedsantragZweitePrivateParteiArt ZweitePrivateParteiArt, VereinskonfigurationSnapshot VereinskonfigurationSnapshot)> ResolveMitgliedsantragRequestAsync(MitgliedsantragDokumentRequest request)
        {
            if (request == null || request.MitgliedId <= 0)
                throw new InvalidOperationException("Bitte zuerst ein gültiges Mitglied auswählen.");

            var member = await GetMitgliedByIdAsync(request.MitgliedId);
            if (member == null)
                throw new InvalidOperationException("Mitglied konnte nicht geladen werden.");

            if (!OperationalDataFilter.IsOperationalMember(member))
                throw new InvalidOperationException("Für dieses Mitglied kann aktuell kein Antrag erzeugt werden.");

            request.Antragsnummer = request.KommunikationsvorgangId > 0
                ? await LoadMitgliedsantragAntragsnummerAsync(request.KommunikationsvorgangId)
                : null;

            var beginnDatum = request.BeginnDatum == default
                ? (member.MitgliedSeit ?? DateTime.Today)
                : request.BeginnDatum;
            var bankverbindungSnapshot = request.VereinskonfigurationSnapshot != null
                ? VereinskonfigurationSnapshotFactory.NormalizeForMembershipApplication(request.VereinskonfigurationSnapshot)
                : await ResolveVereinskonfigurationSnapshotAsync();
            request.VereinskonfigurationSnapshot = bankverbindungSnapshot;
            var aufnahmegebuehr = request.Aufnahmegebuehr.HasValue
                ? MitgliedsantragBeitragHelper.NormalizeBeitrag(request.Aufnahmegebuehr.Value)
                : await ResolveMitgliedsantragAufnahmegebuehrAsync(beginnDatum);
            request.Aufnahmegebuehr = aufnahmegebuehr;

            var istMinderjaehrig = GesetzlicherVertreterResolver.IsMinderjaehrig(member, beginnDatum);
            if (!istMinderjaehrig)
            {
                if (!request.NebenmitgliedEinbeziehen)
                    return (member, MitgliedsantragBeitragHelper.NormalizeBeitrag(request.Mitgliedsbeitrag), aufnahmegebuehr, beginnDatum, false, null, null, MitgliedsantragZweitePrivateParteiArt.Keine, bankverbindungSnapshot);

                var nebenmitglied = await GetNebenmitgliedByHauptmitgliedIdAsync(member.Id);
                if (nebenmitglied == null)
                    throw new InvalidOperationException("Das ausgewählte Nebenmitglied ist nicht mehr vorhanden. Bitte den Mitgliedsantrag erneut vorbereiten.");
                if (request.NebenmitgliedId is > 0 && request.NebenmitgliedId.Value != nebenmitglied.Id)
                    throw new InvalidOperationException("Das ausgewählte Nebenmitglied passt nicht zum Antragsteller.");

                return (member, MitgliedsantragBeitragHelper.NormalizeBeitrag(request.Mitgliedsbeitrag), aufnahmegebuehr, beginnDatum, false,
                    BuildMitgliedsantragVertreterSnapshot(nebenmitglied), null, MitgliedsantragZweitePrivateParteiArt.Nebenmitglied, bankverbindungSnapshot);
            }

            MitgliedsantragVertreterSnapshot? vertreterSnapshot = null;
            int? vertreterMitgliedId = null;

            if (request.GesetzlicherVertreterAusBestehendemMitglied && request.GesetzlicherVertreterMitgliedId is > 0)
            {
                var vertreterMitglied = await GetMitgliedByIdAsync(request.GesetzlicherVertreterMitgliedId.Value);
                if (vertreterMitglied == null)
                    throw new InvalidOperationException("Gesetzlicher Vertreter konnte nicht geladen werden.");
                if (vertreterMitglied.Id == member.Id)
                    throw new InvalidOperationException("Das aufzunehmende Mitglied kann nicht gleichzeitig eigener gesetzlicher Vertreter sein.");

                vertreterSnapshot = BuildMitgliedsantragVertreterSnapshot(vertreterMitglied);
                vertreterMitgliedId = vertreterMitglied.Id;
            }
            else if (request.GesetzlicherVertreterSnapshot != null)
            {
                vertreterSnapshot = NormalizeMitgliedsantragVertreterSnapshot(request.GesetzlicherVertreterSnapshot, member, request.GesetzlicherVertreterAdresseAbweichend);
            }
            else
            {
                var aufloesung = await ResolveGesetzlicherVertreterAsync(member.Id, beginnDatum);
                if (aufloesung.HatAktivenGesetzlichenVertreter)
                {
                    vertreterSnapshot = BuildMitgliedsantragVertreterSnapshot(aufloesung.Vorbelegung);
                    vertreterMitgliedId = aufloesung.VertreterMitglied?.Id;
                }
            }

            if (vertreterSnapshot == null || string.IsNullOrWhiteSpace(vertreterSnapshot.Vorname) || string.IsNullOrWhiteSpace(vertreterSnapshot.Nachname))
                throw new InvalidOperationException("Für Minderjährige ist ein gesetzlicher Vertreter mit Vor- und Nachname erforderlich.");

            return (member, MitgliedsantragBeitragHelper.NormalizeBeitrag(request.Mitgliedsbeitrag), aufnahmegebuehr, beginnDatum, true, vertreterSnapshot, vertreterMitgliedId, MitgliedsantragZweitePrivateParteiArt.GesetzlicherVertreter, bankverbindungSnapshot);
        }

        private async Task<int> EnsureGesetzlicherVertreterMitgliedAsync((MitgliedRecord Member, decimal Mitgliedsbeitrag, decimal Aufnahmegebuehr, DateTime BeginnDatum, bool IstMinderjaehrig, MitgliedsantragVertreterSnapshot? GesetzlicherVertreterSnapshot, int? GesetzlicherVertreterMitgliedId, MitgliedsantragZweitePrivateParteiArt ZweitePrivateParteiArt, VereinskonfigurationSnapshot VereinskonfigurationSnapshot) context, MitgliedsantragDokumentRequest request)
        {
            if (context.GesetzlicherVertreterMitgliedId is > 0)
                return context.GesetzlicherVertreterMitgliedId.Value;

            var snapshot = context.GesetzlicherVertreterSnapshot;
            if (snapshot == null)
                throw new InvalidOperationException("Gesetzlicher Vertreter konnte nicht vorbereitet werden.");

            return await EnsureGesetzlicherVertreterMitgliedInternalAsync(context.Member, context.BeginnDatum, snapshot, request.GesetzlicherVertreterAdresseAbweichend);
        }

        private async Task<int> EnsureGesetzlicherVertreterMitgliedInternalAsync(MitgliedRecord member, DateTime effectiveDate, MitgliedsantragVertreterSnapshot snapshot, bool adresseAbweichend)
        {
            var parentMitgliedId = member.HauptmitgliedId is > 0
                ? member.HauptmitgliedId.Value
                : member.Id;
            var created = await CreateNebenmitgliedAsync(new NebenmitgliedCreateDTO
            {
                HauptmitgliedId = parentMitgliedId,
                Vorname = snapshot.Vorname,
                Nachname = snapshot.Nachname,
                AdresseUebernehmen = !adresseAbweichend,
                Telefon = string.IsNullOrWhiteSpace(snapshot.Telefon) ? null : snapshot.Telefon,
                Handy = string.IsNullOrWhiteSpace(snapshot.Handy) ? null : snapshot.Handy,
                Adresse = string.IsNullOrWhiteSpace(snapshot.Adresse) ? null : snapshot.Adresse,
                Plz = string.IsNullOrWhiteSpace(snapshot.Plz) ? null : snapshot.Plz,
                Ort = string.IsNullOrWhiteSpace(snapshot.Ort) ? null : snapshot.Ort,
                Email = string.IsNullOrWhiteSpace(snapshot.Email) ? null : snapshot.Email,
                MitgliedSeit = effectiveDate,
                WhatsappEinwilligung = false
            });

            if (created == null)
                throw new InvalidOperationException("Gesetzlicher Vertreter konnte nicht als Nebenmitglied angelegt werden.");

            return created.Id;
        }

        private async Task<VereinskonfigurationSnapshot> ResolveVereinskonfigurationSnapshotAsync()
        {
            var vereinskonfiguration = await GetAktiveVereinskonfigurationAsync();
            if (vereinskonfiguration == null)
                throw new InvalidOperationException("Es ist keine aktive Vereinskonfiguration für den Mitgliedsantrag hinterlegt.");

            return VereinskonfigurationSnapshotFactory.NormalizeForMembershipApplication(VereinskonfigurationSnapshotFactory.FromActiveConfiguration(vereinskonfiguration));
        }

        private async Task<decimal> ResolveMitgliedsantragAufnahmegebuehrAsync(DateTime beginnDatum)
        {
            var saisonJahr = beginnDatum.Date.Year;
            var saisonen = await GetSaisonRecordsAsync();
            var saison = saisonen.FirstOrDefault(x => SaisonverwaltungHelper.GetSaisonJahr(x) == saisonJahr);
            if (saison == null)
                throw new InvalidOperationException($"Für die Saison {saisonJahr} fehlt die Aufnahmegebühr.");
            if (!saison.Aufnahmegebuehr.HasValue)
                throw new InvalidOperationException($"Für die Saison {saisonJahr} fehlt die Aufnahmegebühr.");
            if (saison.Aufnahmegebuehr.Value < 0m)
                throw new InvalidOperationException($"Für die Saison {saisonJahr} ist die Aufnahmegebühr ungültig.");

            return MitgliedsantragBeitragHelper.NormalizeBeitrag(saison.Aufnahmegebuehr.Value);
        }

        private static MitgliedsantragVertreterSnapshot? BuildMitgliedsantragVertreterSnapshot(MitgliedRecord? member)
            => member == null ? null : new MitgliedsantragVertreterSnapshot
            {
                VertreterMitgliedId = member.Id,
                Vorname = member.Vorname?.Trim() ?? string.Empty,
                Nachname = member.Name?.Trim() ?? string.Empty,
                Adresse = member.Adresse?.Trim() ?? string.Empty,
                Plz = member.Plz?.Trim() ?? string.Empty,
                Ort = member.Ort?.Trim() ?? string.Empty,
                Telefon = member.Telefon?.Trim() ?? string.Empty,
                Handy = member.Handy?.Trim() ?? string.Empty,
                Email = member.Email?.Trim() ?? string.Empty
            };

        private static MitgliedsantragVertreterSnapshot? BuildMitgliedsantragVertreterSnapshot(GesetzlicherVertreterVorbelegung? vorbelegung)
            => vorbelegung == null ? null : new MitgliedsantragVertreterSnapshot
            {
                VertreterMitgliedId = vorbelegung.VertreterMitgliedId > 0 ? vorbelegung.VertreterMitgliedId : null,
                Vorname = vorbelegung.Vorname,
                Nachname = vorbelegung.Nachname,
                Adresse = vorbelegung.Adresse,
                Plz = vorbelegung.Plz,
                Ort = vorbelegung.Ort,
                Telefon = vorbelegung.Telefon,
                Handy = vorbelegung.Handy,
                Email = vorbelegung.Email
            };

        private static MitgliedsantragVertreterSnapshot NormalizeMitgliedsantragVertreterSnapshot(MitgliedsantragVertreterSnapshot snapshot, MitgliedRecord member, bool adresseAbweichend)
        {
            return new MitgliedsantragVertreterSnapshot
            {
                VertreterMitgliedId = snapshot.VertreterMitgliedId,
                Vorname = CleanRequiredText(snapshot.Vorname),
                Nachname = CleanRequiredText(snapshot.Nachname),
                Adresse = adresseAbweichend ? CleanOptionalText(snapshot.Adresse) ?? string.Empty : member.Adresse?.Trim() ?? string.Empty,
                Plz = adresseAbweichend ? CleanOptionalText(snapshot.Plz) ?? string.Empty : member.Plz?.Trim() ?? string.Empty,
                Ort = adresseAbweichend ? CleanOptionalText(snapshot.Ort) ?? string.Empty : member.Ort?.Trim() ?? string.Empty,
                Telefon = CleanOptionalText(snapshot.Telefon) ?? string.Empty,
                Handy = CleanOptionalText(snapshot.Handy) ?? string.Empty,
                Email = CleanOptionalText(snapshot.Email) ?? string.Empty
            };
        }

        private static DocumentInfo CreatePreviewDocumentInfo(DokumentUploadRequest uploadRequest, string dokumenttyp, string status)
        {
            return new DocumentInfo
            {
                Title = uploadRequest.Titel,
                Dateiname = uploadRequest.FileName,
                Name = uploadRequest.FileName,
                MimeType = uploadRequest.MimeType,
                StoragePath = uploadRequest.FileName,
                Bucket = string.Empty,
                DriveFileId = string.Empty
            };
        }

        public async Task<DokumentUploadResult> CreateMitgliedsvertragDokumentAsync(int mitgliedId, string status = FormularDokumentStatus.Unsigniert)
        {
            if (mitgliedId <= 0)
                return DokumentUploadResult.Fail("Bitte zuerst ein gültiges Mitglied auswählen.", "VALIDATION");

            try
            {
                var member = await GetMitgliedByIdAsync(mitgliedId);
                if (member == null)
                    return DokumentUploadResult.Fail("Mitglied konnte nicht geladen werden.", "NOT_FOUND");

                if (!OperationalDataFilter.IsOperationalMember(member))
                    return DokumentUploadResult.Fail("Für dieses Mitglied kann aktuell kein Vertrag erzeugt werden.", "NOT_OPERATIONAL");

                var uploadRequest = MitgliedsvertragDokumentFactory.CreateUploadRequest(member, status);
                return await CreateDokumentAsync(uploadRequest);
            }
            catch (InvalidOperationException ex)
            {
                _logger?.LogWarning(ex, "CreateMitgliedsvertragDokumentAsync validation failed for MitgliedId={MitgliedId}", mitgliedId);
                return DokumentUploadResult.Fail(ex.Message, "VALIDATION");
            }
            catch (Exception ex)
            {
                _logger?.LogError(ex, "CreateMitgliedsvertragDokumentAsync failed for MitgliedId={MitgliedId}", mitgliedId);
                return DokumentUploadResult.Fail("Mitgliedsvertrag konnte aktuell nicht erzeugt werden.", "UNEXPECTED");
            }
        }

        public async Task<DokumentUploadResult> CreatePachtvertragDokumentAsync(int mitgliedId, int parzelleId, DateTime vertragsbeginn, string status = FormularDokumentStatus.Unsigniert)
        {
            if (mitgliedId <= 0)
                return DokumentUploadResult.Fail("Bitte zuerst ein gültiges Mitglied auswählen.", "VALIDATION");

            if (parzelleId <= 0)
                return DokumentUploadResult.Fail("Bitte zuerst eine gültige Parzelle auswählen.", "VALIDATION");

            var vertragsbeginnDatum = vertragsbeginn.Date;
            if (vertragsbeginnDatum == DateTime.MinValue)
                return DokumentUploadResult.Fail("Bitte ein gültiges Vertragsbeginn-Datum angeben.", "VALIDATION");

            try
            {
                var member = await GetMitgliedByIdAsync(mitgliedId);
                if (member == null)
                    return DokumentUploadResult.Fail("Mitglied konnte nicht geladen werden.", "NOT_FOUND");

                if (!OperationalDataFilter.IsOperationalMember(member))
                    return DokumentUploadResult.Fail("Für dieses Mitglied kann aktuell kein Pachtvertrag erzeugt werden.", "NOT_OPERATIONAL");

                if (member.HauptmitgliedId.HasValue && member.HauptmitgliedId.Value > 0)
                    return DokumentUploadResult.Fail("Pachtvertrag kann nur aus dem Hauptmitglied-Kontext erzeugt werden.", "NOT_MAIN_MEMBER");

                var client = await EnsureClientAsync();
                var parzelle = await LoadParzelleByIdAsync(client, parzelleId);
                if (parzelle == null)
                    return DokumentUploadResult.Fail("Parzelle konnte nicht geladen werden.", "PARCEL_NOT_FOUND");

                var saison = (await GetSaisonRecordsAsync())
                    .FirstOrDefault(x => x.Jahr == vertragsbeginnDatum.Year);
                if (saison == null)
                    return DokumentUploadResult.Fail($"Für das Vertragsjahr {vertragsbeginnDatum.Year} ist keine Saison hinterlegt.", "SAISON_NOT_FOUND");

                if (!saison.PachtProQm.HasValue)
                    return DokumentUploadResult.Fail($"Für die Saison {saison.Jahr} fehlt pacht_pro_qm.", "Pacht_PRO_QM_MISSING");

                var context = await ResolvePachtvertragRequestAsync(new PachtvertragDokumentRequest
                {
                    MitgliedId = mitgliedId,
                    ParzelleId = parzelleId,
                    Vertragsbeginn = vertragsbeginnDatum,
                    Status = status
                });
                var uploadRequest = await PachtvertragDokumentFactory.CreateUploadRequestAsync(context.Member, context.SecondaryMember, context.Parzelle, context.Saison, context.Vertragsbeginn, altvertragDatum: null, context.GesetzlicherVertreterSnapshot, context.VereinskonfigurationSnapshot, status, _pdfTemplateProvider);
                return await CreateDokumentAsync(uploadRequest);
            }
            catch (DocumentPipelineException ex)
            {
                LogDocumentPipelineFailure(ex);
                return DokumentUploadResult.Fail(ex.Message, ex.DiagnosticCode);
            }
            catch (InvalidOperationException ex)
            {
                _logger?.LogWarning(ex, "CreatePachtvertragDokumentAsync validation failed for MitgliedId={MitgliedId}, ParzelleId={ParzelleId}", mitgliedId, parzelleId);
                return DokumentUploadResult.Fail(ex.Message, "VALIDATION");
            }
            catch (Exception ex)
            {
                _logger?.LogError(ex, "CreatePachtvertragDokumentAsync failed for MitgliedId={MitgliedId}, ParzelleId={ParzelleId}", mitgliedId, parzelleId);
                return DokumentUploadResult.Fail("Pachtvertrag konnte aktuell nicht erzeugt werden.", "UNEXPECTED");
            }
        }

        public Task<DokumentUploadRequest?> BuildPachtvertragPreviewAsync(int mitgliedId, int parzelleId, DateTime vertragsbeginn) => ExecuteAsync<DokumentUploadRequest?>(
            "BuildPachtvertragPreviewAsync",
            async () =>
            {
                var context = await ResolvePachtvertragRequestAsync(new PachtvertragDokumentRequest
                {
                    MitgliedId = mitgliedId,
                    ParzelleId = parzelleId,
                    Vertragsbeginn = vertragsbeginn,
                    Status = FormularDokumentStatus.Unsigniert
                });
                return await PachtvertragDokumentFactory.CreateUploadRequestAsync(
                    context.Member,
                    context.SecondaryMember,
                    context.Parzelle,
                    context.Saison,
                    context.Vertragsbeginn,
                    altvertragDatum: null,
                    context.GesetzlicherVertreterSnapshot,
                    context.VereinskonfigurationSnapshot,
                    FormularDokumentStatus.Unsigniert, _pdfTemplateProvider);
            },
            null);

        public Task<DokumentUploadRequest?> BuildPachtvertragPreviewAsync(PachtvertragDokumentRequest request) => ExecuteAsync<DokumentUploadRequest?>(
            "BuildPachtvertragPreviewAsync(request)",
            async () =>
            {
                var context = await ResolvePachtvertragRequestAsync(request);
                var paechter2 = ResolvePachtvertragPaechter2(request, context.SecondaryMember, context.IstMinderjaehrig, context.GesetzlicherVertreterSnapshot);
                return await PachtvertragDokumentFactory.CreateUploadRequestAsync(
                    context.Member,
                    paechter2,
                    context.Parzelle,
                    context.Saison,
                    context.Vertragsbeginn,
                    altvertragDatum: request.AltvertragDatum,
                    context.GesetzlicherVertreterSnapshot,
                    context.VereinskonfigurationSnapshot,
                    FormularDokumentStatus.Unsigniert, _pdfTemplateProvider,
                    vertragsnummer: request.Vertragsnummer);
            },
            null);

        public Task<DokumentUploadResult> CreateSignedPachtvertragDokumentAsync(int mitgliedId, int parzelleId, DateTime vertragsbeginn, DigitalSignatureCapture paechterSignatureCapture, DigitalSignatureCapture vorstandSignatureCapture, DigitalSignatureCapture? paechter2SignatureCapture = null) => ExecuteAsync(
            "CreateSignedPachtvertragDokumentAsync",
            async () =>
            {
                if (paechterSignatureCapture == null || !paechterSignatureCapture.HasContent)
                    return DokumentUploadResult.Fail("Bitte zuerst die digitale Unterschrift des Pächters erfassen.", "VALIDATION");

                if (vorstandSignatureCapture == null || !vorstandSignatureCapture.HasContent)
                    return DokumentUploadResult.Fail("Bitte zusätzlich die digitale Unterschrift des Vorstands erfassen.", "VALIDATION");

                var context = await ResolvePachtvertragRequestAsync(new PachtvertragDokumentRequest
                {
                    MitgliedId = mitgliedId,
                    ParzelleId = parzelleId,
                    Vertragsbeginn = vertragsbeginn,
                    Status = FormularDokumentStatus.Signiert
                });
                if (context.IstMinderjaehrig)
                    return DokumentUploadResult.Fail("Für Minderjährige ist zusätzlich die digitale Unterschrift des gesetzlichen Vertreters erforderlich.", "VALIDATION");

                if (context.SecondaryMember != null && (paechter2SignatureCapture == null || !paechter2SignatureCapture.HasContent))
                    return DokumentUploadResult.Fail("Bitte zusätzlich die digitale Unterschrift von Pächter/in 2 erfassen.", "VALIDATION");

                var previewUploadRequest = await PachtvertragDokumentFactory.CreateUploadRequestAsync(
                    context.Member,
                    context.SecondaryMember,
                    context.Parzelle,
                    context.Saison,
                    context.Vertragsbeginn,
                    altvertragDatum: null,
                    context.GesetzlicherVertreterSnapshot,
                    context.VereinskonfigurationSnapshot,
                    FormularDokumentStatus.Unsigniert, _pdfTemplateProvider);
                var finalUploadRequest = await PachtvertragDokumentFactory.CreateUploadRequestAsync(
                    context.Member,
                    context.SecondaryMember,
                    context.Parzelle,
                    context.Saison,
                    context.Vertragsbeginn,
                    altvertragDatum: null,
                    context.GesetzlicherVertreterSnapshot,
                    context.VereinskonfigurationSnapshot,
                    FormularDokumentStatus.Signiert, _pdfTemplateProvider);
                var signatures = new List<PdfSignatureCaptureAssignment>
                {
                    new("unterschrift_paechter", paechterSignatureCapture)
                };
                if (paechter2SignatureCapture != null)
                    signatures.Add(new PdfSignatureCaptureAssignment("unterschrift_zweite_partei", paechter2SignatureCapture));
                signatures.Add(new PdfSignatureCaptureAssignment("unterschrift_vorstand", vorstandSignatureCapture));

                return await FinalizeAndStoreGeneratedDocumentAsync(previewUploadRequest, finalUploadRequest, signatures);
            },
            DokumentUploadResult.Fail("Pachtvertrag konnte aktuell nicht signiert gespeichert werden.", "UNEXPECTED"));

        public Task<DokumentUploadResult> CreateSignedPachtvertragDokumentAsync(PachtvertragDokumentRequest request, DigitalSignatureCapture paechterSignatureCapture, DigitalSignatureCapture vorstandSignatureCapture, DigitalSignatureCapture? zweiteParteiSignatureCapture = null) => ExecuteAsync(
            "CreateSignedPachtvertragDokumentAsync(request)",
            async () =>
            {
                if (paechterSignatureCapture == null || !paechterSignatureCapture.HasContent)
                    return DokumentUploadResult.Fail("Bitte zuerst die digitale Unterschrift des Pächters erfassen.", "VALIDATION");

                if (vorstandSignatureCapture == null || !vorstandSignatureCapture.HasContent)
                    return DokumentUploadResult.Fail("Bitte zusätzlich die digitale Unterschrift des Vorstands erfassen.", "VALIDATION");

                var context = await ResolvePachtvertragRequestAsync(request);
                var paechter2 = ResolvePachtvertragPaechter2(request, context.SecondaryMember, context.IstMinderjaehrig, context.GesetzlicherVertreterSnapshot);
                if (context.IstMinderjaehrig && (zweiteParteiSignatureCapture == null || !zweiteParteiSignatureCapture.HasContent))
                    return DokumentUploadResult.Fail("Für Minderjährige ist zusätzlich die digitale Unterschrift des gesetzlichen Vertreters erforderlich.", "VALIDATION");

                if (!context.IstMinderjaehrig && paechter2 != null && (zweiteParteiSignatureCapture == null || !zweiteParteiSignatureCapture.HasContent))
                    return DokumentUploadResult.Fail("Bitte zusätzlich die digitale Unterschrift von Pächter/in 2 erfassen.", "VALIDATION");

                var previewUploadRequest = await PachtvertragDokumentFactory.CreateUploadRequestAsync(
                    context.Member,
                    paechter2,
                    context.Parzelle,
                    context.Saison,
                    context.Vertragsbeginn,
                    request.AltvertragDatum,
                    context.GesetzlicherVertreterSnapshot,
                    context.VereinskonfigurationSnapshot,
                    FormularDokumentStatus.Unsigniert, _pdfTemplateProvider,
                    vertragsnummer: request.Vertragsnummer);
                var finalUploadRequest = await PachtvertragDokumentFactory.CreateUploadRequestAsync(
                    context.Member,
                    paechter2,
                    context.Parzelle,
                    context.Saison,
                    context.Vertragsbeginn,
                    request.AltvertragDatum,
                    context.GesetzlicherVertreterSnapshot,
                    context.VereinskonfigurationSnapshot,
                    FormularDokumentStatus.Signiert, _pdfTemplateProvider,
                    vertragsnummer: request.Vertragsnummer);
                var signatures = new List<PdfSignatureCaptureAssignment>
                {
                    new("unterschrift_paechter", paechterSignatureCapture)
                };
                if (zweiteParteiSignatureCapture != null)
                    signatures.Add(new PdfSignatureCaptureAssignment("unterschrift_zweite_partei", zweiteParteiSignatureCapture));
                signatures.Add(new PdfSignatureCaptureAssignment("unterschrift_vorstand", vorstandSignatureCapture));

                return await FinalizeAndStoreGeneratedDocumentAsync(previewUploadRequest, finalUploadRequest, signatures);
            },
            DokumentUploadResult.Fail("Pachtvertrag konnte aktuell nicht signiert gespeichert werden.", "UNEXPECTED"));

        private static MitgliedRecord? ResolvePachtvertragPaechter2(
            PachtvertragDokumentRequest request,
            MitgliedRecord? nebenmitglied,
            bool istMinderjaehrig,
            MitgliedsantragVertreterSnapshot? gesetzlicherVertreterSnapshot)
        {
            // Bei Minderjährigen bleibt der gesetzliche Vertreter – wie bisher im
            // direkten Erzeugungspfad – die zweite Vertragspartei, sofern kein
            // Nebenmitglied ausdrücklich ausgewählt wurde.
            if (istMinderjaehrig && gesetzlicherVertreterSnapshot != null)
            {
                return new MitgliedRecord
                {
                    Id = 0,
                    Vorname = gesetzlicherVertreterSnapshot.Vorname?.Trim() ?? string.Empty,
                    Name = gesetzlicherVertreterSnapshot.Nachname?.Trim() ?? string.Empty,
                    Adresse = gesetzlicherVertreterSnapshot.Adresse?.Trim() ?? string.Empty,
                    Plz = gesetzlicherVertreterSnapshot.Plz?.Trim() ?? string.Empty,
                    Ort = gesetzlicherVertreterSnapshot.Ort?.Trim() ?? string.Empty,
                    Telefon = gesetzlicherVertreterSnapshot.Telefon?.Trim() ?? string.Empty,
                    Handy = gesetzlicherVertreterSnapshot.Handy?.Trim() ?? string.Empty,
                    Email = gesetzlicherVertreterSnapshot.Email?.Trim() ?? string.Empty
                };
            }

            if (request.IncludeSecondaryMember == true)
                return nebenmitglied;

            // Eine explizite Nein-Entscheidung darf nicht wieder auf das
            // vorhandene Nebenmitglied zurückfallen.
            if (request.IncludeSecondaryMember == false)
                return null;

            // Bestehende direkte Aufrufer ohne Auswahl behalten ihr bisheriges
            // Verhalten und übernehmen das Nebenmitglied.
            return nebenmitglied;
        }

        private async Task<(MitgliedRecord Member, MitgliedRecord? SecondaryMember, ParzelleRecord Parzelle, SaisonRecord Saison, DateTime Vertragsbeginn, bool IstMinderjaehrig, MitgliedsantragVertreterSnapshot? GesetzlicherVertreterSnapshot, int? GesetzlicherVertreterMitgliedId, VereinskonfigurationSnapshot VereinskonfigurationSnapshot)> ResolvePachtvertragRequestAsync(PachtvertragDokumentRequest request)
        {
            if (request == null)
                throw new InvalidOperationException("Bitte zuerst einen gültigen Pachtvertrag vorbereiten.");

            if (request.MitgliedId <= 0)
                throw new InvalidOperationException("Bitte zuerst ein gültiges Mitglied auswählen.");

            if (request.ParzelleId <= 0)
                throw new InvalidOperationException("Bitte zuerst eine gültige Parzelle auswählen.");

            var vertragsbeginnDatum = request.Vertragsbeginn.Date;
            if (vertragsbeginnDatum == DateTime.MinValue)
                throw new InvalidOperationException("Bitte ein gültiges Vertragsbeginn-Datum angeben.");

            var member = await GetMitgliedByIdAsync(request.MitgliedId);
            if (member == null)
                throw new InvalidOperationException("Mitglied konnte nicht geladen werden.");

            if (!OperationalDataFilter.IsOperationalMember(member))
                throw new InvalidOperationException("Für dieses Mitglied kann aktuell kein Pachtvertrag erzeugt werden.");

            if (member.HauptmitgliedId.HasValue && member.HauptmitgliedId.Value > 0)
                throw new InvalidOperationException("Pachtvertrag kann nur aus dem Hauptmitglied-Kontext erzeugt werden.");

            if (!await HasSignedMitgliedsantragAsync(member.Id))
                throw new InvalidOperationException("Ein Pachtvertrag kann erst nach dem signierten Mitgliedsantrag erstellt werden.");

            var client = await EnsureClientAsync();
            var parzelle = await LoadParzelleByIdAsync(client, request.ParzelleId);
            if (parzelle == null)
                throw new InvalidOperationException("Parzelle konnte nicht geladen werden.");

            var saison = (await GetSaisonRecordsAsync())
                .FirstOrDefault(x => x.Jahr == vertragsbeginnDatum.Year);
            if (saison == null)
                throw new InvalidOperationException($"Für das Vertragsjahr {vertragsbeginnDatum.Year} ist keine Saison hinterlegt.");

            if (!saison.PachtProQm.HasValue)
                throw new InvalidOperationException($"Für die Saison {saison.Jahr} fehlt pacht_pro_qm.");

            var bankverbindungSnapshot = request.VereinskonfigurationSnapshot != null
                ? VereinskonfigurationSnapshotFactory.NormalizeForLeaseContract(request.VereinskonfigurationSnapshot)
                : VereinskonfigurationSnapshotFactory.NormalizeForLeaseContract(await ResolveVereinskonfigurationSnapshotAsync());
            request.VereinskonfigurationSnapshot = bankverbindungSnapshot;

            var secondaryMember = await GetNebenmitgliedByHauptmitgliedIdAsync(member.Id);
            var istMinderjaehrig = GesetzlicherVertreterResolver.IsMinderjaehrig(member, vertragsbeginnDatum);
            if (!istMinderjaehrig)
                return (member, secondaryMember, parzelle, saison, vertragsbeginnDatum, false, null, null, bankverbindungSnapshot);

            var aufloesung = await ResolveGesetzlicherVertreterAsync(member.Id, vertragsbeginnDatum);
            var vertreterSnapshot = aufloesung.HatAktivenGesetzlichenVertreter
                ? BuildMitgliedsantragVertreterSnapshot(aufloesung.Vorbelegung)
                : null;
            var vertreterMitgliedId = aufloesung.VertreterMitglied?.Id;

            if (vertreterSnapshot == null || string.IsNullOrWhiteSpace(vertreterSnapshot.Vorname) || string.IsNullOrWhiteSpace(vertreterSnapshot.Nachname))
                throw new InvalidOperationException("Für dieses minderjährige Mitglied ist im signierten Mitgliedsantrag kein gesetzlicher Vertreter hinterlegt.");

            return (member, secondaryMember, parzelle, saison, vertragsbeginnDatum, true, vertreterSnapshot, vertreterMitgliedId, bankverbindungSnapshot);
        }

        public async Task<DokumentUploadResult> UploadSignedVertragsdokumentAsync(int mitgliedId, DocumentInfo sourceDocument, byte[] fileContent, string originalFileName, string mimeType = "application/pdf")
        {
            if (mitgliedId <= 0)
                return DokumentUploadResult.Fail("Bitte zuerst ein gültiges Mitglied auswählen.", "VALIDATION");

            if (sourceDocument == null)
                return DokumentUploadResult.Fail("Bitte zuerst ein unsigniertes Vertragsdokument auswählen.", "VALIDATION");

            if ((fileContent?.Length ?? 0) <= 0)
                return DokumentUploadResult.Fail("Bitte eine signierte PDF-Datei auswählen.", "VALIDATION");

            if (!string.Equals(sourceDocument.FormularDokumentStatusKey, FormularDokumentStatus.Unsigniert, StringComparison.Ordinal))
                return DokumentUploadResult.Fail("Als Quelle muss eine vorhandene unsignierte Vertragsfassung ausgewählt werden.", "STATUS_INVALID");

            var dokumenttyp = FormularDokumentTyp.Normalize(sourceDocument.FormularDokumentTypKey);
            if (dokumenttyp is not FormularDokumentTyp.Mitgliedsvertrag and not FormularDokumentTyp.Pachtvertrag)
                return DokumentUploadResult.Fail("Signierte Fassungen können in diesem Block nur für Mitgliedsvertrag oder Pachtvertrag abgelegt werden.", "TYPE_INVALID");

            var normalizedMimeType = string.IsNullOrWhiteSpace(mimeType) ? "application/pdf" : mimeType.Trim();
            var originalName = CleanRequiredText(originalFileName);
            var isPdfUpload = string.Equals(normalizedMimeType, "application/pdf", StringComparison.OrdinalIgnoreCase)
                || originalName.EndsWith(".pdf", StringComparison.OrdinalIgnoreCase);
            if (!isPdfUpload)
                return DokumentUploadResult.Fail("Bitte eine signierte PDF-Datei hochladen.", "PDF_REQUIRED");

            try
            {
                var member = await GetMitgliedByIdAsync(mitgliedId);
                if (member == null)
                    return DokumentUploadResult.Fail("Mitglied konnte nicht geladen werden.", "NOT_FOUND");

                if (!OperationalDataFilter.IsOperationalMember(member))
                    return DokumentUploadResult.Fail("Für dieses Mitglied kann aktuell keine signierte Vertragsfassung abgelegt werden.", "NOT_OPERATIONAL");

                if (dokumenttyp == FormularDokumentTyp.Pachtvertrag && !await HasSignedMitgliedsantragAsync(member.Id))
                    return DokumentUploadResult.Fail("Ein Pachtvertrag kann erst nach dem signierten Mitgliedsantrag erstellt werden.", "MITGLIEDSANTRAG_REQUIRED");

                var uploadRequest = BuildSignedVertragsdokumentUploadRequest(member, dokumenttyp, fileContent);
                return await CreateDokumentAsync(uploadRequest);
            }
            catch (Exception ex)
            {
                _logger?.LogError(ex, "UploadSignedVertragsdokumentAsync failed for MitgliedId={MitgliedId}, SourceDocumentId={DokumentId}", mitgliedId, sourceDocument.Id);
                return DokumentUploadResult.Fail("Signierte Vertragsfassung konnte aktuell nicht abgelegt werden.", "UNEXPECTED");
            }
        }

        public async Task<DokumentUploadResult> CreateSignedVertragsdokumentAsync(int mitgliedId, DocumentInfo sourceDocument, DigitalSignatureCapture signatureCapture)
        {
            if (mitgliedId <= 0)
                return DokumentUploadResult.Fail("Bitte zuerst ein gültiges Mitglied auswählen.", "VALIDATION");

            if (sourceDocument == null)
                return DokumentUploadResult.Fail("Bitte zuerst ein unsigniertes Vertragsdokument auswählen.", "VALIDATION");

            if (signatureCapture == null || !signatureCapture.HasContent)
                return DokumentUploadResult.Fail("Bitte zuerst eine digitale Signatur erfassen.", "VALIDATION");

            var dokumenttyp = FormularDokumentTyp.Normalize(sourceDocument.FormularDokumentTypKey);
            if (!string.Equals(sourceDocument.FormularDokumentStatusKey, FormularDokumentStatus.Unsigniert, StringComparison.Ordinal))
                return DokumentUploadResult.Fail("Als Quelle muss eine vorhandene unsignierte Vertragsfassung ausgewählt werden.", "STATUS_INVALID");
            if (dokumenttyp is not FormularDokumentTyp.Mitgliedsvertrag and not FormularDokumentTyp.Pachtvertrag)
                return DokumentUploadResult.Fail("Digitale Signaturen sind in diesem Block nur für Mitgliedsvertrag oder Pachtvertrag verfügbar.", "TYPE_INVALID");

            try
            {
                var member = await GetMitgliedByIdAsync(mitgliedId);
                if (member == null)
                    return DokumentUploadResult.Fail("Mitglied konnte nicht geladen werden.", "NOT_FOUND");

                if (!OperationalDataFilter.IsOperationalMember(member))
                    return DokumentUploadResult.Fail("Für dieses Mitglied kann aktuell keine digitale Signatur abgelegt werden.", "NOT_OPERATIONAL");

                if (dokumenttyp == FormularDokumentTyp.Pachtvertrag && !await HasSignedMitgliedsantragAsync(member.Id))
                    return DokumentUploadResult.Fail("Ein Pachtvertrag kann erst nach dem signierten Mitgliedsantrag erstellt werden.", "MITGLIEDSANTRAG_REQUIRED");

                var originalPdf = await DownloadDokumentContentAsync(sourceDocument);
                if ((originalPdf?.Length ?? 0) <= 0)
                    return DokumentUploadResult.Fail("Die unsignierte Vertragsfassung konnte nicht als PDF geladen werden.", "SOURCE_DOWNLOAD_FAILED");

                var signedPdf = SignedVertragsdokumentPdfBuilder.Build(member, sourceDocument, originalPdf, signatureCapture);
                var uploadRequest = BuildSignedVertragsdokumentUploadRequest(member, dokumenttyp, signedPdf);
                return await CreateDokumentAsync(uploadRequest);
            }
            catch (InvalidOperationException ex)
            {
                _logger?.LogWarning(ex, "CreateSignedVertragsdokumentAsync validation failed for MitgliedId={MitgliedId}, SourceDocumentId={DokumentId}", mitgliedId, sourceDocument.Id);
                return DokumentUploadResult.Fail(ex.Message, "VALIDATION");
            }
            catch (Exception ex)
            {
                _logger?.LogError(ex, "CreateSignedVertragsdokumentAsync failed for MitgliedId={MitgliedId}, SourceDocumentId={DokumentId}", mitgliedId, sourceDocument.Id);
                return DokumentUploadResult.Fail("Digital signierte Vertragsfassung konnte aktuell nicht erzeugt werden.", "UNEXPECTED");
            }
        }

        private async Task<DokumentUploadResult> FinalizeAndStoreGeneratedDocumentAsync(
            DokumentUploadRequest preview,
            DokumentUploadRequest final,
            IReadOnlyList<PdfSignatureCaptureAssignment> signatures)
        {
            try
            {
                var signedRequest = DocumentGenerationPipeline.ApplySignatures(preview, final, signatures);
                return await CreateDokumentAsync(signedRequest);
            }
            catch (DocumentPipelineException ex)
            {
                LogDocumentPipelineFailure(ex);
                return DokumentUploadResult.Fail(ex.Message, ex.DiagnosticCode);
            }
        }

        private void LogDocumentPipelineFailure(DocumentPipelineException exception)
            => _logger?.LogWarning(
                exception,
                "Document pipeline failed. Stage={Stage} DocumentType={DocumentType} Operation={Operation} TemplateVersion={TemplateVersion} RendererVersion={RendererVersion}",
                exception.Stage,
                exception.DocumentType,
                exception.Operation,
                exception.TemplateVersion,
                exception.RendererVersion);

        public async Task<DokumentUploadResult> CreateDokumentAsync(DokumentUploadRequest request)
        {
            if (request == null)
                return DokumentUploadResult.Fail("Dokumentdaten fehlen.", "VALIDATION");

            if (request.HistoricalContractType != null &&
                (request.HistoricalOperationId is null || request.HistoricalOperationId == Guid.Empty
                 || request.HistoricalContractType is not (HistoricalContractDocumentTypes.MembershipAndLeaseInitialContract or HistoricalContractDocumentTypes.LeaseFollowUpContract)
                 || request.MitgliedId is not > 0 || request.ParzelleId.HasValue))
                return DokumentUploadResult.Fail("Historischer Upload benötigt eine gültige Vertragsart und ein Mitglied.", "VALIDATION");

            var normalizedTitle = CleanRequiredText(request.Titel);
            if (string.IsNullOrWhiteSpace(normalizedTitle))
                return DokumentUploadResult.Fail("Bitte einen Dokumenttitel eingeben.", "VALIDATION");

            if ((request.FileContent?.Length ?? 0) <= 0)
                return DokumentUploadResult.Fail("Bitte eine Dokumentdatei auswählen.", "VALIDATION");

            if (!request.MitgliedId.HasValue || request.MitgliedId.Value <= 0)
                return DokumentUploadResult.Fail("Ein Dokument muss einem gültigen Mitglied zugeordnet sein.", "VALIDATION");

            var uploadResult = await UploadDokumentToDriveAsync(request, normalizedTitle);
            if (!uploadResult.Success)
                return uploadResult;
            return uploadResult;
        }

        public Task<DokumentDeleteResult> DeleteDokumentAsync(DocumentInfo? document)
        {
            // FR2-08: Registered document and contract bytes are immutable.
            // In particular, never delete a Google Drive file before a DB DELETE
            // that would be blocked by security policies or archive history.
            return Task.FromResult(DokumentDeleteResult.Fail(
                "Registrierte Dokumente dürfen nicht physisch gelöscht werden. Bitte die geschützte Archivierung verwenden.",
                "PHYSICAL_DELETE_DISABLED"));
        }

        public async Task<DokumentDeleteResult> ArchiveDokumentAsync(DocumentInfo? document, string? archivePassword, string? reason)
        {
            if (document == null || document.Id <= 0 || string.IsNullOrWhiteSpace(archivePassword) || string.IsNullOrWhiteSpace(reason))
                return DokumentDeleteResult.Fail("Dokument, Archivpasswort und Begründung sind erforderlich.", "VALIDATION");

            var token = await _authService.GetAccessTokenAsync();
            if (string.IsNullOrWhiteSpace(token))
                return DokumentDeleteResult.Fail("Die aktuelle Anmeldung ist abgelaufen. Bitte erneut anmelden.", "ARCHIVE_AUTH_TOKEN_MISSING");

            if (string.IsNullOrWhiteSpace(_supabaseUrl) || string.IsNullOrWhiteSpace(_publishableKey))
                return DokumentDeleteResult.Fail("Supabase-URL oder Publishable Key ist nicht konfiguriert.", "ARCHIVE_CONFIG_MISSING");

            try
            {
                var endpoint = new Uri(new Uri(_supabaseUrl.TrimEnd('/') + "/"), $"functions/v1/{DokumentUploadFunctionName}");
                using var message = new HttpRequestMessage(HttpMethod.Post, endpoint)
                {
                    Content = new StringContent(
                        JsonSerializer.Serialize(new { action = "archive", document_id = document.Id, archive_password = archivePassword.Trim(), reason = reason.Trim() }),
                        Encoding.UTF8,
                        "application/json")
                };
                message.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
                message.Headers.Add("apikey", _publishableKey);

                using var response = await _documentUploadHttpClient.SendAsync(message, HttpCompletionOption.ResponseHeadersRead);
                var body = await response.Content.ReadAsStringAsync();
                var archiveResponse = DeserializeDokumentUploadResponse(body);
                if (!response.IsSuccessStatusCode)
                    return DokumentDeleteResult.Fail(
                        archiveResponse?.Message ?? "Dokument konnte nicht archiviert werden.",
                        archiveResponse?.ErrorCode ?? $"ARCHIVE_HTTP_{(int)response.StatusCode}",
                        archiveResponse?.RequestId);

                return DokumentDeleteResult.Ok(archiveResponse?.RequestId, "Dokument wurde archiviert. Die Originaldatei bleibt erhalten.");
            }
            catch (Exception ex)
            {
                _logger?.LogError(ex, "ArchiveDokumentAsync failed. DokumentId={DokumentId}", document.Id);
                return DokumentDeleteResult.Fail("Dokument konnte aktuell nicht archiviert werden.", "ARCHIVE_SEND_FAIL");
            }
        }

        private async Task<ParzelleRecord?> LoadParzelleByIdAsync(Client client, int parzelleId)
        {
            var response = await client
                .From<ParzelleRecord>()
                .Where(x => x.Id == parzelleId)
                .Get();

            return response?.Models?.FirstOrDefault();
        }

        public Task<List<DocumentInfo>> GetParzelleDokumenteAsync(int parzelleId) => ExecuteAsync(
            "GetParzelleDokumenteAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client
                    .From<DokumentRecord>()
                    .Where(x => x.ParzelleId == parzelleId)
                    .Get();

                return response?.Models?
                    .OrderByDescending(x => x.UpdatedAt)
                    .ThenBy(x => x.Dateiname ?? x.Titel ?? string.Empty, StringComparer.CurrentCultureIgnoreCase)
                    .Select(MapDocumentInfo)
                    .ToList()
                    ?? new List<DocumentInfo>();
            },
            new List<DocumentInfo>());

        public Task<PflichtstundenUebersichtRecord?> GetPflichtstundenUebersichtForMitgliedAsync(int mitgliedId) => ExecuteAsync<PflichtstundenUebersichtRecord?>(
            "GetPflichtstundenUebersichtForMitgliedAsync",
            async () =>
            {
                if (mitgliedId <= 0)
                    return null;

                var client = await EnsureClientAsync();
                var saisons = await GetSaisonRecordsAsync();

                foreach (var saison in GetPflichtstundenCandidateSeasons(saisons, DateTime.Today.Year))
                {
                    var records = await LoadPflichtstundenForSaisonAsync(client, mitgliedId, saison.Id);
                    var record = records
                        .Where(x => x.MitgliedId == mitgliedId)
                        .OrderByDescending(GetPflichtstundenYear)
                        .ThenByDescending(x => x.SaisonId ?? 0)
                        .FirstOrDefault();

                    if (record != null)
                        return record;
                }

                return null;
            },
            null);

        public Task<WartungsvertragRecord?> GetWartungsvertragByIdAsync(long wartungsvertragId) => ExecuteAsync<WartungsvertragRecord?>(
            "GetWartungsvertragByIdAsync",
            async () =>
            {
                if (wartungsvertragId <= 0)
                    return null;

                var client = await EnsureClientAsync();
                var contract = await GetWartungsvertragByIdInternalAsync(client, wartungsvertragId);
                return contract;
            },
            null);

        public async Task<int?> GetWartungsvertragFachnummerAsync(long wartungsvertragId)
        {
            if (wartungsvertragId <= 0)
                throw new ArgumentOutOfRangeException(nameof(wartungsvertragId));

            var response = await (await EnsureClientAsync()).From<WartungsvertragFachnummerRecord>()
                .Where(x => x.WartungsvertragId == wartungsvertragId)
                .Get();
            return response?.Models?.FirstOrDefault()?.Vertragsnummer;
        }

        public Task<List<WartungsvertragOverviewItem>> GetWartungsvertraegeOverviewAsync() => ExecuteAsync(
            "GetWartungsvertraegeOverviewAsync",
            async () =>
            {
                var bundle = await LoadWartungsvertragBundleAsync();
                var countsByContractId = bundle.ActiveAssignments
                    .GroupBy(x => x.WartungsvertragId)
                    .ToDictionary(x => x.Key, x => x.Count());

                return bundle.Contracts
                    .OrderByDescending(x => x.Aktiv)
                    .ThenBy(x => x.Titel ?? string.Empty, StringComparer.CurrentCultureIgnoreCase)
                    .Select(contract => CreateWartungsvertragOverviewItem(contract, countsByContractId))
                    .ToList();
            },
            new List<WartungsvertragOverviewItem>());

        public Task<WartungsvertragDetailItem?> GetWartungsvertragDetailAsync(long wartungsvertragId) => ExecuteAsync<WartungsvertragDetailItem?>(
            "GetWartungsvertragDetailAsync",
            async () =>
            {
                if (wartungsvertragId <= 0)
                    return null;

                var bundle = await LoadWartungsvertragBundleAsync();
                var contract = bundle.Contracts.FirstOrDefault(x => x.Id == wartungsvertragId);
                if (contract == null)
                    return null;

                var countsByContractId = bundle.ActiveAssignments
                    .GroupBy(x => x.WartungsvertragId)
                    .ToDictionary(x => x.Key, x => x.Count());

                var assignedMembers = bundle.Assignments
                    .Where(x => x.WartungsvertragId == wartungsvertragId)
                    .Select(x => CreateWartungsvertragAssignedMemberItem(x, bundle))
                    .ToList();
                var aktuelleMitglieder = assignedMembers.Where(x => x.Zeitstatus == WartungsvertragZeitstatus.Aktuell)
                    .OrderBy(x => x.GueltigAb).ThenBy(x => x.DisplayName, StringComparer.CurrentCultureIgnoreCase).ToList();
                var zukuenftigeMitglieder = assignedMembers.Where(x => x.Zeitstatus == WartungsvertragZeitstatus.Zukuenftig)
                    .OrderBy(x => x.GueltigAb).ThenBy(x => x.DisplayName, StringComparer.CurrentCultureIgnoreCase).ToList();
                var historischeMitglieder = assignedMembers.Where(x => x.Zeitstatus == WartungsvertragZeitstatus.Historisch)
                    .OrderByDescending(x => x.GueltigBis).ThenBy(x => x.DisplayName, StringComparer.CurrentCultureIgnoreCase).ToList();

                var overview = CreateWartungsvertragOverviewItem(contract, countsByContractId);
                return new WartungsvertragDetailItem
                {
                    Id = overview.Id,
                    Titel = overview.Titel,
                    Kurzbeschreibung = overview.Kurzbeschreibung,
                    MaxKontingent = overview.MaxKontingent,
                    Belegt = overview.Belegt,
                    Frei = overview.Frei,
                    BefreitVonPflichtstunden = overview.BefreitVonPflichtstunden,
                    ArbeitsstundenGutschrift = overview.ArbeitsstundenGutschrift,
                    Aktiv = overview.Aktiv,
                    Beschreibung = CleanWartungsvertragText(contract.Beschreibung, string.Empty),
                    Bereich = CleanWartungsvertragText(contract.Bereich, string.Empty),
                    Bemerkung = CleanWartungsvertragText(contract.Bemerkung, string.Empty),
                    AktuelleZugeordneteMitglieder = aktuelleMitglieder,
                    ZukuenftigeZugeordneteMitglieder = zukuenftigeMitglieder,
                    HistorischeZugeordneteMitglieder = historischeMitglieder,
                    ZugeordneteMitglieder = aktuelleMitglieder
                };
            },
            null);

        public Task<List<MemberWartungsvertragItem>> GetWartungsvertraegeForMitgliedAsync(int mitgliedId) => ExecuteAsync(
            "GetWartungsvertraegeForMitgliedAsync",
            async () =>
            {
                if (mitgliedId <= 0)
                    return new List<MemberWartungsvertragItem>();

                var normalizedMitgliedId = await ResolveHomeMitgliedIdAsync(mitgliedId);

                var bundle = await LoadWartungsvertragBundleAsync();
                var countsByContractId = bundle.ActiveAssignments
                    .GroupBy(x => x.WartungsvertragId)
                    .ToDictionary(x => x.Key, x => x.Count());
                var contractsById = bundle.Contracts.ToDictionary(x => x.Id);
                var today = DateTime.Today;

                var memberItems = bundle.Assignments
                    .Where(x => x.HauptmitgliedId == normalizedMitgliedId)
                    .Select(x => CreateMemberWartungsvertragItem(x, contractsById, countsByContractId, bundle.ContractNumbersById, today))
                    .Where(x => x != null)
                    .Cast<MemberWartungsvertragItem>()
                    .ToList();

                return memberItems
                    .Where(x => x.Zeitstatus == WartungsvertragZeitstatus.Aktuell)
                    .OrderBy(x => x.Titel, StringComparer.CurrentCultureIgnoreCase)
                    .ThenBy(x => x.GueltigAb)
                    .Concat(memberItems
                        .Where(x => x.Zeitstatus == WartungsvertragZeitstatus.Zukuenftig)
                        .OrderBy(x => x.GueltigAb)
                        .ThenBy(x => x.Titel, StringComparer.CurrentCultureIgnoreCase))
                    .Concat(memberItems
                        .Where(x => x.Zeitstatus == WartungsvertragZeitstatus.Historisch)
                        .OrderByDescending(x => x.GueltigBis)
                        .ThenBy(x => x.Titel, StringComparer.CurrentCultureIgnoreCase))
                    .ToList();
            },
            new List<MemberWartungsvertragItem>());

        public Task<List<WartungsvertragOverviewItem>> GetAssignableWartungsvertraegeForMitgliedAsync(int mitgliedId) => ExecuteAsync(
            "GetAssignableWartungsvertraegeForMitgliedAsync",
            async () =>
            {
                if (mitgliedId <= 0)
                    return new List<WartungsvertragOverviewItem>();

                var normalizedMitgliedId = await ResolveHomeMitgliedIdAsync(mitgliedId);

                var bundle = await LoadWartungsvertragBundleAsync();
                var countsByContractId = bundle.ActiveAssignments
                    .GroupBy(x => x.WartungsvertragId)
                    .ToDictionary(x => x.Key, x => x.Count());
                var assignedContractIds = bundle.ActiveAssignments
                    .Where(x => x.HauptmitgliedId == normalizedMitgliedId)
                    .Select(x => x.WartungsvertragId)
                    .ToHashSet();

                return bundle.Contracts
                    .Where(x => x.Aktiv)
                    .Select(contract => CreateWartungsvertragOverviewItem(contract, countsByContractId))
                    .Where(item => item.Frei > 0)
                    .Where(item => !assignedContractIds.Contains(item.Id))
                    .OrderBy(x => x.Titel, StringComparer.CurrentCultureIgnoreCase)
                    .ToList();
            },
            new List<WartungsvertragOverviewItem>());

        public async Task<WartungsvertragRecord?> CreateWartungsvertragAsync(WartungsvertragInsertRecord request)
        {
            try
            {
                if (request == null || string.IsNullOrWhiteSpace(request.Titel))
                    return null;

                var client = await EnsureClientAsync();
                var now = DateTime.UtcNow;
                var insertRecord = new WartungsvertragInsertRecord
                {
                    Titel = CleanRequiredText(request.Titel),
                    Beschreibung = CleanOptionalText(request.Beschreibung),
                    Bereich = CleanOptionalText(request.Bereich),
                    MaxAktiveZuordnungen = NormalizeWartungsvertragKontingent(request.MaxAktiveZuordnungen),
                    BefreitVonPflichtstunden = request.BefreitVonPflichtstunden,
                    ArbeitsstundenGutschrift = request.BefreitVonPflichtstunden ? 0 : NormalizeWartungsvertragArbeitsstundenGutschrift(request.ArbeitsstundenGutschrift),
                    Aktiv = request.Aktiv,
                    Bemerkung = CleanOptionalText(request.Bemerkung),
                    CreatedAt = now,
                    UpdatedAt = now
                };

                await client.From<WartungsvertragInsertRecord>().Insert(insertRecord);
                var reloadCandidate = new WartungsvertragRecord
                {
                    Titel = insertRecord.Titel,
                    Beschreibung = insertRecord.Beschreibung,
                    Bereich = insertRecord.Bereich,
                    MaxAktiveZuordnungen = insertRecord.MaxAktiveZuordnungen,
                    BefreitVonPflichtstunden = insertRecord.BefreitVonPflichtstunden,
                    ArbeitsstundenGutschrift = insertRecord.ArbeitsstundenGutschrift,
                    Aktiv = insertRecord.Aktiv,
                    Bemerkung = insertRecord.Bemerkung,
                    CreatedAt = insertRecord.CreatedAt,
                    UpdatedAt = insertRecord.UpdatedAt
                };
                var response = await client.From<WartungsvertragRecord>().Get();
                return response?.Models?
                    .Where(x => IsSameWartungsvertragForReload(x, reloadCandidate))
                    .OrderByDescending(x => x.Id)
                    .FirstOrDefault();
            }
            catch (PostgrestException ex)
            {
                LogPostgrestFailure("CreateWartungsvertragAsync", ex);
                throw CreatePostgrestSaveException("Der Wartungsvertrag konnte nicht gespeichert werden.", ex);
            }
            catch (Exception ex)
            {
                _logger?.LogError(ex, "CreateWartungsvertragAsync failed.");
                throw;
            }
        }

        private async Task<ZaehlerInsertResult> TryAddZaehlerCoreAsync(string medium, long parzelleId, string? zaehlernummer, DateTime eichdatum, DateTime eingebautAm)
        {
            var normalizedMedium = NormalizeZaehlerMedium(medium);
            if (string.IsNullOrWhiteSpace(normalizedMedium) || parzelleId <= 0)
                return ZaehlerInsertResult.Fail("Bitte Parzelle und Medium prüfen.", "VALIDATION");

            if (string.IsNullOrWhiteSpace(zaehlernummer))
                return ZaehlerInsertResult.Fail("Bitte eine Zählernummer eingeben.", "VALIDATION");

            try
            {
                await ValidateZaehlerInsertPreconditionsAsync(parzelleId, normalizedMedium);

                var client = await EnsureClientAsync();
                await client.From<ZaehlerInsertRecord>().Insert(new ZaehlerInsertRecord
                {
                    ParzelleId = parzelleId,
                    Medium = normalizedMedium,
                    Zaehlernummer = zaehlernummer.Trim(),
                    Eichdatum = NormalizeMeterEichjahr(eichdatum),
                    EingebautAm = NormalizeDateTime(eingebautAm.Date)
                });

                return ZaehlerInsertResult.Ok();
            }
            catch (InvalidOperationException ex)
            {
                var message = string.IsNullOrWhiteSpace(ex.Message)
                    ? "Der Zähler konnte nicht angelegt werden."
                    : ex.Message.Trim();
                return ZaehlerInsertResult.Fail(message, "PRECONDITION", ex.Message);
            }
            catch (PostgrestException ex) when (IsMissingZaehlerRfidPrecondition(ex))
            {
                return ZaehlerInsertResult.Fail(BuildMissingZaehlerRfidMessage(normalizedMedium), "RFID_MISSING", BuildPostgrestDiagnosticDetail(ex));
            }
            catch (PostgrestException ex) when (IsZaehlerMediumNotAllowedPrecondition(ex))
            {
                return ZaehlerInsertResult.Fail(BuildZaehlerMediumNotAllowedMessage(normalizedMedium), "MEDIUM_NOT_ALLOWED", BuildPostgrestDiagnosticDetail(ex));
            }
            catch (PostgrestException ex) when (IsUniqueViolation(ex))
            {
                return ZaehlerInsertResult.Fail("Diese Zählernummer ist bereits vorhanden.", "DUPLICATE", BuildPostgrestDiagnosticDetail(ex));
            }
            catch (PostgrestException ex) when (IsForeignKeyViolation(ex))
            {
                return ZaehlerInsertResult.Fail("Der Zähler konnte nicht angelegt werden (Bezug fehlt oder Parzelle ungültig).", "FOREIGN_KEY", BuildPostgrestDiagnosticDetail(ex));
            }
            catch (PostgrestException ex) when (IsCheckViolation(ex))
            {
                return ZaehlerInsertResult.Fail("Die Eingaben sind fachlich nicht zulässig. Bitte Daten prüfen.", "CHECK_VIOLATION", BuildPostgrestDiagnosticDetail(ex));
            }
            catch (PostgrestException ex) when (IsPermissionDenied(ex))
            {
                return ZaehlerInsertResult.Fail("Keine Berechtigung zum Anlegen des Zählers.", "PERMISSION", BuildPostgrestDiagnosticDetail(ex));
            }
            catch (PostgrestException ex)
            {
                LogPostgrestFailure($"TryAddZaehlerCoreAsync({normalizedMedium})", ex);
                return ZaehlerInsertResult.Fail("Der Zähler konnte nicht gespeichert werden.", "POSTGREST", BuildPostgrestDiagnosticDetail(ex));
            }
            catch (Exception ex)
            {
                _logger?.LogError(ex, "TryAddZaehlerCoreAsync({Medium}) failed.", normalizedMedium);
                return ZaehlerInsertResult.Fail("Der Zähler konnte nicht gespeichert werden.", "ERROR", ex.Message);
            }
        }

        private static bool IsUniqueViolation(PostgrestException ex)
        {
            var payload = TryParsePostgrestErrorPayload(ex.Content);
            if (string.Equals(payload?.Code, "23505", StringComparison.OrdinalIgnoreCase))
                return true;

            var content = (ex.Content ?? string.Empty).ToLowerInvariant();
            if (content.Contains("23505") || content.Contains("unique") || content.Contains("duplicate"))
                return true;

            var msg = ExtractPostgrestRelevantMessage(ex).ToLowerInvariant();
            return msg.Contains("23505") || msg.Contains("unique") || msg.Contains("duplicate");
        }

        private static bool IsForeignKeyViolation(PostgrestException ex)
        {
            var payload = TryParsePostgrestErrorPayload(ex.Content);
            if (string.Equals(payload?.Code, "23503", StringComparison.OrdinalIgnoreCase))
                return true;

            var content = (ex.Content ?? string.Empty).ToLowerInvariant();
            return content.Contains("23503") || content.Contains("foreign key") || content.Contains("violates foreign key");
        }

        private static bool IsCheckViolation(PostgrestException ex)
        {
            var payload = TryParsePostgrestErrorPayload(ex.Content);
            if (string.Equals(payload?.Code, "23514", StringComparison.OrdinalIgnoreCase))
                return true;

            var content = (ex.Content ?? string.Empty).ToLowerInvariant();
            return content.Contains("23514") || content.Contains("check constraint") || content.Contains("violates check");
        }

        private static bool IsPermissionDenied(PostgrestException ex)
        {
            var payload = TryParsePostgrestErrorPayload(ex.Content);
            if (string.Equals(payload?.Code, "42501", StringComparison.OrdinalIgnoreCase))
                return true;

            var content = (ex.Content ?? string.Empty).ToLowerInvariant();
            return content.Contains("42501") || content.Contains("permission denied") || content.Contains("not authorized") || content.Contains("not allowed");
        }

        public async Task<bool> UpdateWartungsvertragAsync(WartungsvertragRecord record)
        {
            try
            {
                if (record == null || record.Id <= 0 || string.IsNullOrWhiteSpace(record.Titel))
                    return false;

                var client = await EnsureClientAsync();
                await client
                    .From<WartungsvertragRecord>()
                    .Where(x => x.Id == record.Id)
                    .Set(x => x.Titel, CleanRequiredText(record.Titel))
                    .Set(x => x.Beschreibung, CleanOptionalText(record.Beschreibung))
                    .Set(x => x.Bereich, CleanOptionalText(record.Bereich))
                    .Set(x => x.MaxAktiveZuordnungen, NormalizeWartungsvertragKontingent(record.MaxAktiveZuordnungen))
                    .Set(x => x.BefreitVonPflichtstunden, record.BefreitVonPflichtstunden)
                    .Set(x => x.ArbeitsstundenGutschrift, record.BefreitVonPflichtstunden ? 0 : NormalizeWartungsvertragArbeitsstundenGutschrift(record.ArbeitsstundenGutschrift))
                    .Set(x => x.Aktiv, record.Aktiv)
                    .Set(x => x.Bemerkung, CleanOptionalText(record.Bemerkung))
                    .Set(x => x.UpdatedAt, DateTime.UtcNow)
                    .Update();

                return true;
            }
            catch (PostgrestException ex)
            {
                LogPostgrestFailure("UpdateWartungsvertragAsync", ex);
                throw CreatePostgrestSaveException("Der Wartungsvertrag konnte nicht gespeichert werden.", ex);
            }
            catch (Exception ex)
            {
                _logger?.LogError(ex, "UpdateWartungsvertragAsync failed.");
                throw;
            }
        }

        public async Task<WartungsvertragAssignmentSaveResult> AssignMitgliederToWartungsvertragAsync(long wartungsvertragId, DateTime gueltigAb, IReadOnlyCollection<int> mitgliedIds)
        {
            var requestedIds = (mitgliedIds ?? Array.Empty<int>())
                .Where(x => x > 0)
                .Distinct()
                .ToList();

            if (wartungsvertragId > 0 && requestedIds.Count > 0)
                return await SaveWartungsvertragAssignmentsForMembersAsync(wartungsvertragId, gueltigAb, requestedIds);

            try
            {
                if (wartungsvertragId <= 0)
                    return CreateWartungsvertragAssignmentSaveResult(false, "Der Wartungsvertrag fehlt.", 0, 0, 0);

                if (requestedIds.Count == 0)
                    return CreateWartungsvertragAssignmentSaveResult(false, "Bitte mindestens ein Mitglied auswählen.", 0, 0, 0);

                var client = await EnsureClientAsync();
                var contract = await GetWartungsvertragByIdInternalAsync(client, wartungsvertragId);
                if (contract == null)
                    return CreateWartungsvertragAssignmentSaveResult(false, "Der ausgewählte Wartungsvertrag konnte nicht geladen werden.", requestedIds.Count, 0, 0);

                var bundle = await LoadWartungsvertragBundleAsync();
                var activeAssignments = bundle.ActiveAssignments
                    .Where(x => x.WartungsvertragId == wartungsvertragId)
                    .ToList();
                var activeMemberIds = activeAssignments
                    .Select(x => x.HauptmitgliedId)
                    .ToHashSet();

                var normalizedMemberIds = new List<long>();
                foreach (var requestedId in requestedIds)
                {
                    if (!bundle.MembersById.ContainsKey(requestedId))
                        continue;

                    var normalizedId = await ResolveHomeMitgliedIdAsync(requestedId);
                    if (normalizedId > 0 && !normalizedMemberIds.Contains(normalizedId))
                        normalizedMemberIds.Add(normalizedId);
                }

                var newMemberIds = normalizedMemberIds
                    .Where(x => !activeMemberIds.Contains(x))
                    .ToList();
                var maxKontingent = NormalizeWartungsvertragKontingent(contract.MaxAktiveZuordnungen);
                var freiePlaetze = Math.Max(0, maxKontingent - activeAssignments.Count);

                if (newMemberIds.Count == 0)
                    return CreateWartungsvertragAssignmentSaveResult(false, "Die ausgewählten Mitglieder sind bereits aktiv zugeordnet oder derzeit nicht zuweisbar.", requestedIds.Count, 0, freiePlaetze);

                if (newMemberIds.Count > freiePlaetze)
                {
                    return CreateWartungsvertragAssignmentSaveResult(
                        false,
                        freiePlaetze <= 0
                            ? "Für diesen Wartungsvertrag sind aktuell keine freien Plätze mehr verfügbar."
                            : $"Es sind nur noch {freiePlaetze} freie Plätze verfügbar.",
                        requestedIds.Count,
                        0,
                        freiePlaetze);
                }

                var normalizedStartDate = gueltigAb.Date;
                var now = DateTime.UtcNow;
                var insertRecords = newMemberIds
                    .Select(x => new WartungsvertragZuordnungInsertRecord
                    {
                        WartungsvertragId = wartungsvertragId,
                        HauptmitgliedId = x,
                        GueltigAb = normalizedStartDate,
                        CreatedAt = now,
                        UpdatedAt = now
                    })
                    .ToList();

                await client.From<WartungsvertragZuordnungInsertRecord>().Insert(insertRecords);

                var remainingFreeSlots = Math.Max(0, freiePlaetze - newMemberIds.Count);
                return CreateWartungsvertragAssignmentSaveResult(
                    true,
                    newMemberIds.Count == 1
                        ? "1 Zuordnung wurde gespeichert."
                        : $"{newMemberIds.Count} Zuordnungen wurden gespeichert.",
                    requestedIds.Count,
                    newMemberIds.Count,
                    remainingFreeSlots);
            }
            catch (PostgrestException ex)
            {
                LogPostgrestFailure("AssignMitgliederToWartungsvertragAsync", ex);
                return CreateWartungsvertragAssignmentSaveResult(
                    false,
                    BuildPostgrestUserMessage("Die Zuordnungen konnten nicht gespeichert werden.", ex),
                    requestedIds.Count,
                    0,
                    0);
            }
            catch (Exception ex)
            {
                _logger?.LogError(ex, "AssignMitgliederToWartungsvertragAsync failed.");
                return CreateWartungsvertragAssignmentSaveResult(false, "Die Zuordnungen konnten aktuell nicht gespeichert werden.", requestedIds.Count, 0, 0);
            }
        }

        public async Task<WartungsvertragAssignmentSaveResult> AssignWartungsvertraegeToMitgliedAsync(int mitgliedId, DateTime gueltigAb, IReadOnlyCollection<long> wartungsvertragIds)
        {
            var requestedContractIds = (wartungsvertragIds ?? Array.Empty<long>())
                .Where(x => x > 0)
                .Distinct()
                .ToList();

            if (mitgliedId > 0 && requestedContractIds.Count > 0)
                return await SaveWartungsvertragAssignmentsForContractsAsync(mitgliedId, gueltigAb, requestedContractIds);

            try
            {
                if (mitgliedId <= 0)
                    return CreateWartungsvertragAssignmentSaveResult(false, "Das ausgewählte Mitglied fehlt.", 0, 0, 0);

                if (requestedContractIds.Count == 0)
                    return CreateWartungsvertragAssignmentSaveResult(false, "Bitte mindestens einen Wartungsvertrag auswählen.", 0, 0, 0);

                var normalizedMitgliedId = await ResolveHomeMitgliedIdAsync(mitgliedId);
                if (normalizedMitgliedId <= 0)
                    return CreateWartungsvertragAssignmentSaveResult(false, "Das ausgewählte Mitglied konnte nicht belastbar aufgelöst werden.", requestedContractIds.Count, 0, 0);

                var bundle = await LoadWartungsvertragBundleAsync();
                if (!bundle.MembersById.ContainsKey(mitgliedId))
                    return CreateWartungsvertragAssignmentSaveResult(false, "Das ausgewählte Mitglied konnte nicht belastbar aufgelöst werden.", requestedContractIds.Count, 0, 0);

                var countsByContractId = bundle.ActiveAssignments
                    .GroupBy(x => x.WartungsvertragId)
                    .ToDictionary(x => x.Key, x => x.Count());
                var activeContractIds = bundle.ActiveAssignments
                    .Where(x => x.HauptmitgliedId == normalizedMitgliedId)
                    .Select(x => x.WartungsvertragId)
                    .ToHashSet();
                var normalizedStartDate = gueltigAb.Date;
                var now = DateTime.UtcNow;
                var insertRecords = new List<WartungsvertragZuordnungInsertRecord>();

                foreach (var contractId in requestedContractIds)
                {
                    var contract = bundle.Contracts.FirstOrDefault(x => x.Id == contractId);
                    if (contract == null || !contract.Aktiv)
                        continue;

                    if (activeContractIds.Contains(contractId))
                        continue;

                    var activeCount = countsByContractId.TryGetValue(contractId, out var count) ? count : 0;
                    var freiePlaetze = Math.Max(0, NormalizeWartungsvertragKontingent(contract.MaxAktiveZuordnungen) - activeCount);
                    if (freiePlaetze <= 0)
                        continue;

                    insertRecords.Add(new WartungsvertragZuordnungInsertRecord
                    {
                        WartungsvertragId = contractId,
                        HauptmitgliedId = normalizedMitgliedId,
                        GueltigAb = normalizedStartDate,
                        CreatedAt = now,
                        UpdatedAt = now
                    });

                    countsByContractId[contractId] = activeCount + 1;
                }

                if (insertRecords.Count == 0)
                {
                    return CreateWartungsvertragAssignmentSaveResult(
                        false,
                        "Die ausgewählten Wartungsverträge sind bereits aktiv zugeordnet oder aktuell nicht mehr frei.",
                        requestedContractIds.Count,
                        0,
                        0);
                }

                var client = await EnsureClientAsync();
                await client.From<WartungsvertragZuordnungInsertRecord>().Insert(insertRecords);

                var skippedCount = requestedContractIds.Count - insertRecords.Count;
                var message = skippedCount <= 0
                    ? insertRecords.Count == 1
                        ? "1 Zuordnung wurde gespeichert."
                        : $"{insertRecords.Count} Zuordnungen wurden gespeichert."
                    : $"{insertRecords.Count} Zuordnung(en) wurden gespeichert, {skippedCount} konnten nicht übernommen werden.";

                return CreateWartungsvertragAssignmentSaveResult(
                    true,
                    message,
                    requestedContractIds.Count,
                    insertRecords.Count,
                    0);
            }
            catch (PostgrestException ex)
            {
                LogPostgrestFailure("AssignWartungsvertraegeToMitgliedAsync", ex);
                return CreateWartungsvertragAssignmentSaveResult(
                    false,
                    BuildPostgrestUserMessage("Die Zuordnungen konnten nicht gespeichert werden.", ex),
                    requestedContractIds.Count,
                    0,
                    0);
            }
            catch (Exception ex)
            {
                _logger?.LogError(ex, "AssignWartungsvertraegeToMitgliedAsync failed.");
                return CreateWartungsvertragAssignmentSaveResult(false, "Die Zuordnungen konnten aktuell nicht gespeichert werden.", requestedContractIds.Count, 0, 0);
            }
        }

        public Task<bool> EndWartungsvertragZuordnungAsync(long wartungsvertragZuordnungId, DateTime gueltigBis) => ExecuteAsync(
            "EndWartungsvertragZuordnungAsync",
            async () =>
            {
                if (wartungsvertragZuordnungId <= 0)
                    return false;

                var client = await EnsureClientAsync();
                var response = await client
                    .From<WartungsvertragZuordnungRecord>()
                    .Where(x => x.Id == wartungsvertragZuordnungId)
                    .Get();

                var assignment = response?.Models?.FirstOrDefault();
                if (assignment == null)
                    return false;

                var effectiveEndDate = gueltigBis.Date.AddDays(-1);
                if (effectiveEndDate < assignment.GueltigAb.Date)
                    effectiveEndDate = assignment.GueltigAb.Date;

                await client
                    .From<WartungsvertragZuordnungRecord>()
                    .Where(x => x.Id == wartungsvertragZuordnungId)
                    .Set(x => x.GueltigBis, effectiveEndDate)
                    .Set(x => x.UpdatedAt, DateTime.UtcNow)
                    .Update();

                return true;
            },
            false);

        public async Task<WartungsvertragDokumentWorkflowRecord?> GetWartungsvertragDokumentWorkflowAsync(long wartungsvertragZuordnungId)
        {
            if (wartungsvertragZuordnungId <= 0)
                throw new ArgumentOutOfRangeException(nameof(wartungsvertragZuordnungId));

            try
            {
                var client = await EnsureClientAsync();
                var response = await client.From<WartungsvertragDokumentWorkflowRecord>()
                    .Where(x => x.WartungsvertragZuordnungId == wartungsvertragZuordnungId)
                    .Get();
                return response?.Models?.SingleOrDefault();
            }
            catch (Exception ex)
            {
                _logger?.LogError(ex, "GetWartungsvertragDokumentWorkflowAsync failed for assignment {AssignmentId}.", wartungsvertragZuordnungId);
                throw;
            }
        }

        public async Task<WartungsvertragDokumentWorkflowRecord> EnsureWartungsvertragDokumentWorkflowAsync(long wartungsvertragZuordnungId)
        {
            if (wartungsvertragZuordnungId <= 0)
                throw new ArgumentOutOfRangeException(nameof(wartungsvertragZuordnungId));

            try
            {
                var client = await EnsureClientAsync();
                var records = await client.Rpc<List<WartungsvertragDokumentWorkflowRecord>>(
                    "ensure_wartungsvertrag_dokument_workflow",
                    new { p_zuordnung_id = wartungsvertragZuordnungId });
                return records?.SingleOrDefault()
                    ?? throw new InvalidOperationException("Der Wartungsvertrags-Dokumentvorgang wurde nicht bestätigt.");
            }
            catch (Exception ex)
            {
                _logger?.LogError(ex, "EnsureWartungsvertragDokumentWorkflowAsync failed for assignment {AssignmentId}.", wartungsvertragZuordnungId);
                throw;
            }
        }

        public Task<List<WartungsvertragFortfuehrungDetail>> GetAuslaufendeWartungsvertragZuordnungenAsync() => ExecuteAsync(
            "GetAuslaufendeWartungsvertragZuordnungenAsync",
            async () => await (await EnsureClientAsync()).Rpc<List<WartungsvertragFortfuehrungDetail>>(
                "get_auslaufende_wartungsvertrag_zuordnungen", new { }) ?? new List<WartungsvertragFortfuehrungDetail>(),
            new List<WartungsvertragFortfuehrungDetail>());

        public Task<WartungsvertragFortfuehrungDetail?> GetWartungsvertragFortfuehrungDetailAsync(long vorgaengerZuordnungId) => ExecuteAsync<WartungsvertragFortfuehrungDetail?>(
            "GetWartungsvertragFortfuehrungDetailAsync",
            async () =>
            {
                if (vorgaengerZuordnungId <= 0) return null;
                var rows = await (await EnsureClientAsync()).Rpc<List<WartungsvertragFortfuehrungDetail>>(
                    "get_wartungsvertrag_folgeentscheidung_detail", new { p_vorgaenger_zuordnung_id = vorgaengerZuordnungId });
                return rows?.FirstOrDefault();
            }, null);

        public async Task<WartungsvertragVerlaengerungResult> VerlaengereWartungsvertragAsync(long vorgaengerZuordnungId, DateTime neuesGueltigBis, DateTime vorstandsbeschlussdatum, string? bemerkung)
        {
            var rows = await (await EnsureClientAsync()).Rpc<List<WartungsvertragVerlaengerungResult>>("verlaengere_wartungsvertrag", new
            {
                p_vorgaenger_zuordnung_id = vorgaengerZuordnungId,
                p_neues_gueltig_bis = neuesGueltigBis.ToString("yyyy-MM-dd"),
                p_vorstandsbeschlussdatum = vorstandsbeschlussdatum.ToString("yyyy-MM-dd"),
                p_bemerkung = string.IsNullOrWhiteSpace(bemerkung) ? null : bemerkung.Trim()
            });
            return rows?.FirstOrDefault() ?? throw new InvalidOperationException("Die Verlängerungsentscheidung wurde nicht bestätigt.");
        }

        public async Task<WartungsvertragGrundlegendeAenderungResult> StarteWartungsvertragGrundlegendeAenderungAsync(WartungsvertragGrundlegendeAenderungRequest request)
        {
            ArgumentNullException.ThrowIfNull(request);
            if (request.VorgaengerZuordnungId <= 0 || string.IsNullOrWhiteSpace(request.Titel))
                throw new ArgumentException("Ausgangszuordnung und Vertragstitel sind erforderlich.", nameof(request));
            var rows = await (await EnsureClientAsync()).Rpc<List<WartungsvertragGrundlegendeAenderungResult>>("start_wartungsvertrag_grundlegende_aenderung", new
            {
                p_vorgaenger_zuordnung_id = request.VorgaengerZuordnungId,
                p_titel = request.Titel.Trim(),
                p_beschreibung = string.IsNullOrWhiteSpace(request.Beschreibung) ? null : request.Beschreibung.Trim(),
                p_bereich = string.IsNullOrWhiteSpace(request.Bereich) ? null : request.Bereich.Trim(),
                p_max_aktive_zuordnungen = request.MaxAktiveZuordnungen,
                p_befreit_von_pflichtstunden = request.BefreitVonPflichtstunden,
                p_arbeitsstunden_gutschrift = request.ArbeitsstundenGutschrift,
                p_gueltig_ab = request.GueltigAb.ToString("yyyy-MM-dd"),
                p_bemerkung = string.IsNullOrWhiteSpace(request.Bemerkung) ? null : request.Bemerkung.Trim()
            });
            return rows?.FirstOrDefault() ?? throw new InvalidOperationException("Der neue Wartungsvertragsvorgang wurde nicht bestätigt.");
        }

        public async Task NichtverlaengerungEntscheidenAsync(long vorgaengerZuordnungId, string initiator, DateTime entscheidungsdatum, DateTime? vorstandsbeschlussdatum, string? begruendung)
        {
            await (await EnsureClientAsync()).Rpc<long>("entscheide_wartungsvertrag_nichtverlaengerung", new
            {
                p_vorgaenger_zuordnung_id = vorgaengerZuordnungId,
                p_initiator = initiator,
                p_entscheidungsdatum = entscheidungsdatum.ToString("yyyy-MM-dd"),
                p_vorstandsbeschlussdatum = vorstandsbeschlussdatum?.ToString("yyyy-MM-dd"),
                p_begruendung = string.IsNullOrWhiteSpace(begruendung) ? null : begruendung.Trim()
            });
        }

        public async Task NichtverlaengerungZuruecknehmenAsync(long folgeentscheidungId, string? ruecknahmebegruendung)
        {
            await (await EnsureClientAsync()).Rpc<long>("nehme_wartungsvertrag_nichtverlaengerung_zurueck", new
            {
                p_folgeentscheidung_id = folgeentscheidungId,
                p_ruecknahmebegruendung = string.IsNullOrWhiteSpace(ruecknahmebegruendung) ? null : ruecknahmebegruendung.Trim()
            });
        }

        public async Task DokumenterzeugungWartungsvertragVerlaengerungWiederholenAsync(long vertragsparteiMitgliedId, long kommunikationsvorgangId)
        {
            if (vertragsparteiMitgliedId <= 0 || kommunikationsvorgangId <= 0)
                throw new ArgumentOutOfRangeException(nameof(kommunikationsvorgangId));
            var token = await _authService.GetAccessTokenAsync();
            if (string.IsNullOrWhiteSpace(token)) throw new InvalidOperationException("Für die Dokumenterzeugung ist eine gültige Anmeldung erforderlich.");
            using var request = new HttpRequestMessage(HttpMethod.Post, $"{_supabaseUrl.TrimEnd('/')}/functions/v1/kgv-generate-contract");
            request.Headers.Add("apikey", _publishableKey);
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
            request.Content = new StringContent(JsonSerializer.Serialize(new { action = "finalize", type = "wartungsvertrag_verlaengerung", member_id = vertragsparteiMitgliedId, start_date = "", kommunikationsvorgang_id = kommunikationsvorgangId }), Encoding.UTF8, "application/json");
            using var response = await _documentUploadHttpClient.SendAsync(request);
            if (!response.IsSuccessStatusCode)
                throw new InvalidOperationException($"Dokumenterzeugung fehlgeschlagen ({(int)response.StatusCode}).");
        }

        public Task<HomeOverviewDTO> GetHomeOverviewAsync(UserRole role, int? mitgliedId) => ExecuteAsync(
            "GetHomeOverviewAsync",
            async () =>
            {
                var overview = HomeOverviewFactory.Build(role);
                var operationalItems = new List<HomeOperationalItem>();
                HomeWorkHoursSummary? workHoursSummary = null;
                var workAssignmentsEmptyText = "Für Home sind aktuell keine Arbeitseinsätze in der Startseiten-View vorhanden.";
                var appointmentsEmptyText = "Für Home sind aktuell keine Termine in der Startseiten-View vorhanden.";
                var announcementEmptyText = "Für Home sind aktuell keine Bekanntmachungen in der Startseiten-View vorhanden.";

                Task<(HomeWorkHoursSummary? Result, bool Success)> summaryTask = Task.FromResult(((HomeWorkHoursSummary?)null, true));

                if (mitgliedId is > 0)
                {
                    summaryTask = TryLoadHomeSectionAsync(
                        "LoadPflichtstundenSummaryAsync",
                        () => LoadPflichtstundenSummaryAsync(mitgliedId.Value, DateTime.Today.Year),
                        (HomeWorkHoursSummary?)null);
                }

                var workAssignmentsTask = TryLoadHomeSectionAsync(
                    "LoadStartseiteArbeitseinsaetzeAsync",
                    LoadStartseiteArbeitseinsaetzeAsync,
                    new List<HomeWorkAssignmentItem>());

                var appointmentsTask = TryLoadHomeSectionAsync(
                    "LoadStartseiteTermineAsync",
                    LoadStartseiteTermineAsync,
                    new List<HomeAppointmentItem>());

                var announcementsTask = TryLoadHomeSectionAsync(
                    "LoadStartseiteBekanntmachungenAsync",
                    LoadStartseiteBekanntmachungenAsync,
                    new List<HomeAnnouncementItem>());

                await Task.WhenAll(summaryTask, workAssignmentsTask, appointmentsTask, announcementsTask);

                var (loadedSummary, summaryLoaded) = await summaryTask;
                workHoursSummary = loadedSummary;
                if (workHoursSummary != null)
                    operationalItems.Add(BuildWorkHoursItem(workHoursSummary));
                else if (mitgliedId is > 0 && !summaryLoaded)
                    workHoursSummary = new HomeWorkHoursSummary { Year = DateTime.Today.Year, RuleReason = "Pflichtstunden konnten aktuell nicht geladen werden. Details stehen im Debug-/Anwendungslog." };

                var (workAssignments, workAssignmentsLoaded) = await workAssignmentsTask;
                var (appointments, appointmentsLoaded) = await appointmentsTask;
                var (announcements, announcementsLoaded) = await announcementsTask;

                if (!workAssignmentsLoaded)
                    workAssignmentsEmptyText = "Arbeitseinsätze konnten aktuell nicht geladen werden. Details stehen im Debug-/Anwendungslog.";

                if (!appointmentsLoaded)
                    appointmentsEmptyText = "Termine konnten aktuell nicht geladen werden. Details stehen im Debug-/Anwendungslog.";

                if (!announcementsLoaded)
                    announcementEmptyText = "Bekanntmachungen konnten aktuell nicht geladen werden. Details stehen im Debug-/Anwendungslog.";
                else if (announcements.Count == 0)
                    LogHomeLoadInfo("LoadStartseiteBekanntmachungenAsync", "Die Startseiten-View lieferte aktuell keine Bekanntmachungen.");

                return new HomeOverviewDTO
                {
                    Description = overview.Description,
                    QuickLinksTitle = overview.QuickLinksTitle,
                    QuickLinksEmptyText = overview.QuickLinksEmptyText,
                    OperationalTitle = overview.OperationalTitle,
                    OperationalEmptyText = overview.OperationalEmptyText,
                    AnnouncementTitle = overview.AnnouncementTitle,
                    AnnouncementHintText = overview.AnnouncementHintText,
                    AnnouncementEmptyText = announcementEmptyText,
                    WorkAssignmentsEmptyText = workAssignmentsEmptyText,
                    AppointmentsEmptyText = appointmentsEmptyText,
                    WorkHoursSummary = workHoursSummary,
                    WorkAssignments = workAssignments,
                    Appointments = appointments,
                    QuickLinks = overview.QuickLinks,
                    OperationalItems = operationalItems,
                    Announcements = announcements
                };
            },
            HomeOverviewFactory.Build(role));

        public Task<List<HomeWorkAssignmentItem>> GetStartseiteArbeitseinsaetzeAsync() => ExecuteAsync(
            "GetStartseiteArbeitseinsaetzeAsync",
            LoadStartseiteArbeitseinsaetzeAsync,
            new List<HomeWorkAssignmentItem>());

        public Task<HomeWorkAssignmentItem?> GetStartseiteArbeitseinsatzByIdAsync(int arbeitseinsatzId) => ExecuteAsync<HomeWorkAssignmentItem?>(
            "GetStartseiteArbeitseinsatzByIdAsync",
            async () =>
            {
                if (arbeitseinsatzId <= 0)
                    return null;

                var client = await EnsureClientAsync();
                return await TryLoadHomeWorkAssignmentItemAsync(client, arbeitseinsatzId);
            },
            null);

        public Task<List<WorkAssignmentParticipantItem>> GetArbeitseinsatzParticipantsAsync(int arbeitseinsatzId) => ExecuteAsync(
            "GetArbeitseinsatzParticipantsAsync",
            async () =>
            {
                if (arbeitseinsatzId <= 0)
                    return new List<WorkAssignmentParticipantItem>();

                var client = await EnsureClientAsync();
                var activeRegistrations = await GetAktiveArbeitseinsatzAnmeldungenAsync(client, arbeitseinsatzId);
                if (activeRegistrations.Count == 0)
                    return new List<WorkAssignmentParticipantItem>();

                var members = await GetMitgliederAsync();
                var memberById = members.ToDictionary(x => x.Id, x => x);

                return activeRegistrations
                    .OrderBy(x => x.AngemeldetAm)
                    .ThenBy(x => x.MitgliedId)
                    .Select(x => new WorkAssignmentParticipantItem
                    {
                        MitgliedId = x.MitgliedId,
                        DisplayName = memberById.TryGetValue(x.MitgliedId, out var member)
                            ? FormatMemberReferenceLabel(member)
                            : "Mitglied unbekannt",
                        StatusText = $"Angemeldet am {x.AngemeldetAm:dd.MM.yyyy HH:mm}"
                    })
                    .ToList();
            },
            new List<WorkAssignmentParticipantItem>());

        public Task<List<WorkAssignmentManagementParticipantItem>> GetArbeitseinsatzManagementParticipantsAsync(int arbeitseinsatzId) => ExecuteAsync(
            "GetArbeitseinsatzManagementParticipantsAsync",
            async () =>
            {
                if (arbeitseinsatzId <= 0)
                    return new List<WorkAssignmentManagementParticipantItem>();

                var client = await EnsureClientAsync();
                var response = await client.From<ArbeitseinsatzAnmeldungRecord>()
                    .Filter("arbeitseinsatz_id", global::Supabase.Postgrest.Constants.Operator.Equals, arbeitseinsatzId)
                    .Get();
                var membersById = (await GetMitgliederAsync()).ToDictionary(x => x.Id, x => x);
                return (response?.Models ?? new List<ArbeitseinsatzAnmeldungRecord>())
                    .Select(x => new WorkAssignmentManagementParticipantItem
                    {
                        RegistrationId = x.Id,
                        MitgliedId = x.MitgliedId,
                        DisplayName = membersById.TryGetValue(x.MitgliedId, out var member)
                            ? FormatMemberReferenceLabel(member)
                            : "Mitglied unbekannt",
                        Status = x.Status,
                        AngemeldetAm = x.AngemeldetAm
                    })
                    .ToList();
            },
            new List<WorkAssignmentManagementParticipantItem>());

        private static string FormatMemberReferenceLabel(MitgliedRecord member)
        {
            var name = $"{member.Vorname} {member.Name}".Trim();
            if (member.Mitgliedsnummer <= 0)
                return "Mitgliedsnummer nicht verfügbar";

            return string.IsNullOrWhiteSpace(name)
                ? $"Mgl.-Nr. {member.Mitgliedsnummer}"
                : $"{name} · Mgl.-Nr. {member.Mitgliedsnummer}";
        }

        public Task<List<HomeAppointmentItem>> GetStartseiteTermineAsync() => ExecuteAsync(
            "GetStartseiteTermineAsync",
            LoadStartseiteTermineAsync,
            new List<HomeAppointmentItem>());

        public Task<WorkAssignmentRegistrationResult> SignUpForArbeitseinsatzAsync(int arbeitseinsatzId, int mitgliedId) => ExecuteAsync(
            "SignUpForArbeitseinsatzAsync",
            async () =>
            {
                if (arbeitseinsatzId <= 0 || mitgliedId <= 0)
                    return CreateRegistrationResult(false, "Die Anmeldung konnte nicht gestartet werden, weil Arbeitseinsatz oder Mitglied fehlen.");

                var client = await EnsureClientAsync();

                try
                {
                    await client.Rpc<ArbeitseinsatzAnmeldungRecord>(
                        "sign_up_for_arbeitseinsatz",
                        new
                        {
                            p_arbeitseinsatz_id = arbeitseinsatzId,
                            p_mitglied_id = mitgliedId
                        });
                }
                catch (Exception ex)
                {
                    _logger?.LogWarning(ex, "SignUpForArbeitseinsatzAsync RPC failed for arbeitseinsatz {ArbeitseinsatzId} and mitglied {MitgliedId}", arbeitseinsatzId, mitgliedId);

                    var refreshedItem = await TryLoadHomeWorkAssignmentItemAsync(client, arbeitseinsatzId);
                    return CreateRegistrationResult(false, ex.Message, refreshedItem);
                }

                var updatedItem = await TryLoadHomeWorkAssignmentItemAsync(client, arbeitseinsatzId);
                return CreateRegistrationResult(true, "Die Anmeldung zum Arbeitseinsatz wurde gespeichert.", updatedItem);
            },
            new WorkAssignmentRegistrationResult());

        public Task<WorkAssignmentRegistrationResult> SignOffFromArbeitseinsatzAsync(int arbeitseinsatzId, int mitgliedId) => ExecuteAsync(
            "SignOffFromArbeitseinsatzAsync",
            async () =>
            {
                if (arbeitseinsatzId <= 0 || mitgliedId <= 0)
                    return CreateRegistrationResult(false, "Die Abmeldung konnte nicht gestartet werden, weil Arbeitseinsatz oder Mitglied fehlen.");

                var client = await EnsureClientAsync();

                try
                {
                    await client.Rpc<ArbeitseinsatzAnmeldungRecord>(
                        "sign_off_from_arbeitseinsatz",
                        new
                        {
                            p_arbeitseinsatz_id = arbeitseinsatzId,
                            p_mitglied_id = mitgliedId
                        });
                }
                catch (Exception ex)
                {
                    _logger?.LogWarning(ex, "SignOffFromArbeitseinsatzAsync RPC failed for arbeitseinsatz {ArbeitseinsatzId} and mitglied {MitgliedId}", arbeitseinsatzId, mitgliedId);

                    var refreshedItem = await TryLoadHomeWorkAssignmentItemAsync(client, arbeitseinsatzId);
                    return CreateRegistrationResult(false, ex.Message, refreshedItem);
                }

                var updatedItem = await TryLoadHomeWorkAssignmentItemAsync(client, arbeitseinsatzId);
                return CreateRegistrationResult(true, "Die Abmeldung vom Arbeitseinsatz wurde gespeichert.", updatedItem);
            },
            new WorkAssignmentRegistrationResult());

        public Task<WorkAssignmentRegistrationResult> ManageArbeitseinsatzParticipantAsync(int arbeitseinsatzId, int mitgliedId, string action) => ExecuteAsync(
            "ManageArbeitseinsatzParticipantAsync",
            async () =>
            {
                if (arbeitseinsatzId <= 0 || mitgliedId <= 0 || action is not ("anmelden" or "absagen" or "nicht_erschienen"))
                    return CreateRegistrationResult(false, "Die Teilnehmeraktion enthält ungültige Angaben.");

                var client = await EnsureClientAsync();
                try
                {
                    await client.Rpc<ArbeitseinsatzAnmeldungRecord>(
                        "manage_arbeitseinsatz_anmeldung",
                        new { p_arbeitseinsatz_id = arbeitseinsatzId, p_mitglied_id = mitgliedId, p_action = action });
                    return CreateRegistrationResult(true, "Die Teilnehmeraktion wurde gespeichert.");
                }
                catch (Exception ex)
                {
                    _logger?.LogWarning(ex, "ManageArbeitseinsatzParticipantAsync RPC failed for arbeitseinsatz {ArbeitseinsatzId}, mitglied {MitgliedId}, action {Action}", arbeitseinsatzId, mitgliedId, action);
                    return CreateRegistrationResult(false, ex.Message);
                }
            },
            new WorkAssignmentRegistrationResult());

        public Task<ArbeitsstundeRecord?> GetLinkedArbeitseinsatzWorkHourAsync(long registrationId) => ExecuteAsync(
            "GetLinkedArbeitseinsatzWorkHourAsync",
            async () =>
            {
                if (registrationId <= 0) return null;
                var client = await EnsureClientAsync();
                var response = await client.From<ArbeitsstundeRecord>()
                    .Filter("arbeitseinsatz_anmeldung_id", global::Supabase.Postgrest.Constants.Operator.Equals, registrationId)
                    .Get();
                return response?.Models?.FirstOrDefault();
            }, null);

        public Task<ArbeitseinsatzAnmeldungRecord?> GetOwnArbeitseinsatzRegistrationAsync(int arbeitseinsatzId, int mitgliedId) => ExecuteAsync(
            "GetOwnArbeitseinsatzRegistrationAsync",
            async () =>
            {
                if (arbeitseinsatzId <= 0 || mitgliedId <= 0) return null;
                var client = await EnsureClientAsync();
                var response = await client.From<ArbeitseinsatzAnmeldungRecord>()
                    .Filter("arbeitseinsatz_id", global::Supabase.Postgrest.Constants.Operator.Equals, arbeitseinsatzId)
                    .Filter("mitglied_id", global::Supabase.Postgrest.Constants.Operator.Equals, mitgliedId)
                    .Get();
                return response?.Models?.FirstOrDefault();
            }, null);

        public Task<ArbeitseinsatzRecord?> GetArbeitseinsatzForMemberAsync(int arbeitseinsatzId) => ExecuteAsync(
            "GetArbeitseinsatzForMemberAsync",
            async () =>
            {
                if (arbeitseinsatzId <= 0) return null;
                var client = await EnsureClientAsync();
                var response = await client.From<ArbeitseinsatzRecord>()
                    .Filter("id", global::Supabase.Postgrest.Constants.Operator.Equals, arbeitseinsatzId)
                    .Get();
                return response?.Models?.Select(NormalizeArbeitseinsatzRecord).FirstOrDefault();
            }, null);

        public Task<WorkAssignmentWorkHourResult> SubmitArbeitseinsatzWorkHoursAsync(long registrationId, decimal hours, string? workType) => ExecuteWorkAssignmentWorkHourRpcAsync("submit_arbeitseinsatz_arbeitsstunde", registrationId, hours, workType);

        public Task<WorkAssignmentWorkHourResult> ConfirmArbeitseinsatzWorkHoursAsync(long registrationId, decimal hours, string? workType) => ExecuteWorkAssignmentWorkHourRpcAsync("confirm_arbeitseinsatz_arbeitsstunde", registrationId, hours, workType);

        private Task<WorkAssignmentWorkHourResult> ExecuteWorkAssignmentWorkHourRpcAsync(string rpcName, long registrationId, decimal hours, string? workType) => ExecuteAsync(
            rpcName,
            async () =>
            {
                if (registrationId <= 0 || hours <= 0) return new WorkAssignmentWorkHourResult { Message = "Anmeldung und Stunden müssen gültig sein." };
                try
                {
                    var client = await EnsureClientAsync();
                    var response = await client.Rpc<ArbeitsstundeRecord>(rpcName, new { p_arbeitseinsatz_anmeldung_id = registrationId, p_stunden = hours, p_art_der_arbeit = workType });
                    return new WorkAssignmentWorkHourResult { Success = true, Message = "Die Arbeitsstunden wurden gespeichert.", WorkHour = response };
                }
                catch (Exception ex)
                {
                    _logger?.LogWarning(ex, "{RpcName} failed for registration {RegistrationId}", rpcName, registrationId);
                    return new WorkAssignmentWorkHourResult { Message = ex.Message };
                }
            }, new WorkAssignmentWorkHourResult());

        public Task<List<HomeAnnouncementItem>> GetStartseiteBekanntmachungenAsync() => ExecuteAsync(
            "GetStartseiteBekanntmachungenAsync",
            LoadStartseiteBekanntmachungenAsync,
            new List<HomeAnnouncementItem>());

        public Task<List<ArbeitseinsatzRecord>> GetArbeitseinsaetzeVerwaltungAsync() => ExecuteAsync(
            "GetArbeitseinsaetzeVerwaltungAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client.From<ArbeitseinsatzRecord>().Get();

                return response?.Models?
                    .Select(NormalizeArbeitseinsatzRecord)
                    .Where(OperationalDataFilter.IsOperationalArbeitseinsatz)
                    .OrderBy(x => x.Datum)
                    .ThenBy(x => x.StartUhrzeit ?? TimeSpan.MaxValue)
                    .ThenBy(x => x.Titel ?? string.Empty, StringComparer.CurrentCultureIgnoreCase)
                    .ToList()
                    ?? new List<ArbeitseinsatzRecord>();
            },
            new List<ArbeitseinsatzRecord>());

        public Task<BrowserEditLockResult> AcquireBrowserEditLockAsync(string entityType, long entityId, Guid clientInstanceId, int timeoutSeconds = 600) => ExecuteAsync(
            "AcquireBrowserEditLockAsync",
            async () =>
            {
                if (string.IsNullOrWhiteSpace(entityType) || entityId <= 0 || clientInstanceId == Guid.Empty)
                    return new BrowserEditLockResult(false, "einem anderen Benutzer");

                var client = await EnsureClientAsync();
                var response = await client.Rpc<System.Text.Json.JsonElement[]>("acquire_browser_edit_lock_for_client", new
                {
                    p_entity_type = entityType,
                    p_entity_id = entityId.ToString(System.Globalization.CultureInfo.InvariantCulture),
                    p_client_instance_id = clientInstanceId,
                    p_timeout_seconds = timeoutSeconds
                });
                var row = response?.FirstOrDefault() ?? default;
                var acquired = row.ValueKind == System.Text.Json.JsonValueKind.Object
                    && row.TryGetProperty("acquired", out var acquiredValue)
                    && acquiredValue.ValueKind == System.Text.Json.JsonValueKind.True;
                var displayName = row.ValueKind == System.Text.Json.JsonValueKind.Object
                    && row.TryGetProperty("locked_by_display_name", out var displayNameValue)
                    ? displayNameValue.GetString()
                    : null;
                return new BrowserEditLockResult(acquired, string.IsNullOrWhiteSpace(displayName) ? "einem anderen Benutzer" : displayName);
            },
            new BrowserEditLockResult(false, "einem anderen Benutzer"));

        public async Task ReleaseBrowserEditLockAsync(string entityType, long entityId, Guid clientInstanceId)
        {
            await ExecuteAsync(
            "ReleaseBrowserEditLockAsync",
            async () =>
            {
                if (!string.IsNullOrWhiteSpace(entityType) && entityId > 0 && clientInstanceId != Guid.Empty)
                {
                    var client = await EnsureClientAsync();
                    await client.Rpc<bool>("release_browser_edit_lock_for_client", new
                    {
                        p_entity_type = entityType,
                        p_entity_id = entityId.ToString(System.Globalization.CultureInfo.InvariantCulture),
                        p_client_instance_id = clientInstanceId
                    });
                }
                return true;
            },
            false);
        }

        public async Task ReleaseAllBrowserEditLocksAsync(Guid clientInstanceId)
        {
            await ExecuteAsync(
            "ReleaseAllBrowserEditLocksAsync",
            async () =>
            {
                if (clientInstanceId != Guid.Empty)
                {
                    var client = await EnsureClientAsync();
                    await client.Rpc<bool>("release_all_browser_edit_locks_for_client", new { p_client_instance_id = clientInstanceId });
                }
                return true;
            },
            false);
        }

        public Task<ArbeitseinsatzRecord?> CreateArbeitseinsatzAsync(ArbeitseinsatzInsertRecord request) => ExecuteAsync<ArbeitseinsatzRecord?>(
            "CreateArbeitseinsatzAsync",
            async () =>
            {
                if (request == null || string.IsNullOrWhiteSpace(request.Titel))
                    return null;

                var now = DateTime.UtcNow;
                var insertRecord = new ArbeitseinsatzInsertRecord
                {
                    Titel = CleanRequiredText(request.Titel),
                    Beschreibung = CleanOptionalText(request.Beschreibung),
                    Datum = NormalizeDateOnly(request.Datum),
                    StartUhrzeit = NormalizeTerminTime(request.StartUhrzeit),
                    EndUhrzeit = NormalizeTerminTime(request.EndUhrzeit),
                    Treffpunkt = CleanOptionalText(request.Treffpunkt),
                    MaxTeilnehmer = request.MaxTeilnehmer,
                    StundenWert = request.StundenWert < 0 ? 0 : request.StundenWert,
                    SichtbarAb = NormalizeTimestampWithoutTimeZone(request.SichtbarAb),
                    SichtbarBis = NormalizeTimestampWithoutTimeZone(request.SichtbarBis),
                    AnmeldungBis = NormalizeTimestampWithoutTimeZone(request.AnmeldungBis),
                    Aktiv = request.Aktiv,
                    CreatedAt = now,
                    UpdatedAt = now
                };

                if (!await InsertArbeitseinsatzAsync(insertRecord))
                    return null;

                var client = await EnsureClientAsync();
                var reloadCandidate = new ArbeitseinsatzRecord
                {
                    Titel = insertRecord.Titel,
                    Beschreibung = insertRecord.Beschreibung,
                    Datum = insertRecord.Datum,
                    StartUhrzeit = insertRecord.StartUhrzeit,
                    EndUhrzeit = insertRecord.EndUhrzeit,
                    Treffpunkt = insertRecord.Treffpunkt,
                    MaxTeilnehmer = insertRecord.MaxTeilnehmer,
                    StundenWert = insertRecord.StundenWert,
                    SichtbarAb = insertRecord.SichtbarAb,
                    SichtbarBis = insertRecord.SichtbarBis,
                    AnmeldungBis = insertRecord.AnmeldungBis,
                    Aktiv = insertRecord.Aktiv,
                    CreatedAt = insertRecord.CreatedAt,
                    UpdatedAt = insertRecord.UpdatedAt
                };
                var reloadResponse = await client
                    .From<ArbeitseinsatzRecord>()
                    .Where(x => x.Titel == insertRecord.Titel)
                    .Where(x => x.Datum == insertRecord.Datum)
                    .Get();
                var reloadItems = reloadResponse?.Models?
                    .Select(NormalizeArbeitseinsatzRecord)
                    .ToList()
                    ?? new List<ArbeitseinsatzRecord>();
                var created = reloadItems
                    .Where(x => IsSameArbeitseinsatzForReload(x, reloadCandidate))
                    .OrderByDescending(x => x.Id)
                    .FirstOrDefault()
                    ?? reloadItems
                        .OrderByDescending(x => x.Id)
                        .FirstOrDefault();

                if (created == null)
                {
                    _logger?.LogWarning("CreateArbeitseinsatzAsync insert succeeded, but reload returned no matching row. Returning fallback record without reloaded id.");
                    created = NormalizeArbeitseinsatzRecord(reloadCandidate);
                }

                _logger?.LogInformation("CreateArbeitseinsatzAsync created arbeitseinsatz {ArbeitseinsatzId}", created?.Id);
                return created;
            },
            null);

        public Task<bool> UpdateArbeitseinsatzAsync(ArbeitseinsatzRecord record) => ExecuteAsync(
            "UpdateArbeitseinsatzAsync",
            async () =>
            {
                if (record == null || record.Id <= 0 || string.IsNullOrWhiteSpace(record.Titel))
                    return false;

                if (!await UpdateArbeitseinsatzPostgrestAsync(record))
                    return false;

                _logger?.LogInformation("UpdateArbeitseinsatzAsync updated arbeitseinsatz {ArbeitseinsatzId}", record.Id);
                return true;
            },
            false);

        public Task<bool> DeleteArbeitseinsatzAsync(long id) => ExecuteAsync(
            "DeleteArbeitseinsatzAsync",
            async () =>
            {
                if (id <= 0)
                    return false;

                var client = await EnsureClientAsync();
                await client
                    .From<ArbeitseinsatzRecord>()
                    .Where(x => x.Id == id)
                    .Delete();

                _logger?.LogInformation("DeleteArbeitseinsatzAsync deleted arbeitseinsatz {ArbeitseinsatzId}", id);
                return true;
            },
            false);

        public Task<List<TerminRecord>> GetTermineVerwaltungAsync() => ExecuteAsync(
            "GetTermineVerwaltungAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client.From<TerminRecord>().Get();

                return response?.Models?
                    .Select(NormalizeTerminRecord)
                    .OrderBy(x => x.Datum)
                    .ThenBy(x => x.StartUhrzeit ?? TimeSpan.MaxValue)
                    .ThenBy(x => x.EndUhrzeit ?? TimeSpan.MaxValue)
                    .ThenBy(x => x.Titel ?? string.Empty, StringComparer.CurrentCultureIgnoreCase)
                    .ToList()
                    ?? new List<TerminRecord>();
            },
            new List<TerminRecord>());

        public Task<TerminRecord?> CreateTerminAsync(TerminInsertRecord request) => ExecuteAsync<TerminRecord?>(
            "CreateTerminAsync",
            async () =>
            {
                if (request == null || string.IsNullOrWhiteSpace(request.Titel))
                    return null;

                var now = DateTime.UtcNow;
                var insertRecord = new TerminInsertRecord
                {
                    Titel = CleanRequiredText(request.Titel),
                    Beschreibung = CleanOptionalText(request.Beschreibung),
                    Datum = NormalizeDateOnly(request.Datum),
                    StartUhrzeit = NormalizeTerminTime(request.StartUhrzeit),
                    EndUhrzeit = NormalizeTerminTime(request.EndUhrzeit),
                    SichtbarAb = NormalizeTimestampWithoutTimeZone(request.SichtbarAb),
                    SichtbarBis = NormalizeTimestampWithoutTimeZone(request.SichtbarBis),
                    Aktiv = request.Aktiv,
                    CreatedAt = now,
                    UpdatedAt = now
                };

                if (!await InsertTerminAsync(insertRecord))
                    return null;

                var client = await EnsureClientAsync();
                var reloadCandidate = new TerminRecord
                {
                    Titel = insertRecord.Titel,
                    Beschreibung = insertRecord.Beschreibung,
                    Datum = insertRecord.Datum,
                    StartUhrzeit = insertRecord.StartUhrzeit,
                    EndUhrzeit = insertRecord.EndUhrzeit,
                    SichtbarAb = insertRecord.SichtbarAb,
                    SichtbarBis = insertRecord.SichtbarBis,
                    Aktiv = insertRecord.Aktiv,
                    CreatedAt = insertRecord.CreatedAt,
                    UpdatedAt = insertRecord.UpdatedAt
                };
                var reloadResponse = await client
                    .From<TerminRecord>()
                    .Where(x => x.Titel == insertRecord.Titel)
                    .Where(x => x.Datum == insertRecord.Datum)
                    .Get();
                var reloadItems = reloadResponse?.Models?
                    .Select(NormalizeTerminRecord)
                    .ToList()
                    ?? new List<TerminRecord>();
                var created = reloadItems
                    .Where(x => IsSameTerminForReload(x, reloadCandidate))
                    .OrderByDescending(x => x.Id)
                    .FirstOrDefault()
                    ?? reloadItems
                        .OrderByDescending(x => x.Id)
                        .FirstOrDefault();

                if (created == null)
                {
                    _logger?.LogWarning("CreateTerminAsync insert succeeded, but reload returned no matching row. Returning fallback record without reloaded id.");
                    created = NormalizeTerminRecord(reloadCandidate);
                }

                _logger?.LogInformation("CreateTerminAsync created termin {TerminId}", created?.Id);
                return created;
            },
            null);

        public Task<bool> UpdateTerminAsync(TerminRecord record) => ExecuteAsync(
            "UpdateTerminAsync",
            async () =>
            {
                if (record == null || record.Id <= 0 || string.IsNullOrWhiteSpace(record.Titel))
                    return false;

                if (!await UpdateTerminPostgrestAsync(record))
                    return false;

                _logger?.LogInformation("UpdateTerminAsync updated termin {TerminId}", record.Id);
                return true;
            },
            false);

        public Task<bool> DeleteTerminAsync(long id) => ExecuteAsync(
            "DeleteTerminAsync",
            async () =>
            {
                if (id <= 0)
                    return false;

                var client = await EnsureClientAsync();
                await client
                    .From<TerminRecord>()
                    .Where(x => x.Id == id)
                    .Delete();

                _logger?.LogInformation("DeleteTerminAsync deleted termin {TerminId}", id);
                return true;
            },
            false);

        public Task<List<BekanntmachungRecord>> GetBekanntmachungenVerwaltungAsync() => ExecuteAsync(
            "GetBekanntmachungenVerwaltungAsync",
            async () =>
            {
                var client = await EnsureClientAsync();
                var response = await client.From<BekanntmachungRecord>().Get();

                return response?.Models?
                    .Select(NormalizeBekanntmachungRecord)
                    .OrderBy(x => x.SortOrder ?? int.MaxValue)
                    .ThenByDescending(x => x.SichtbarAb ?? x.CreatedAt ?? DateTime.MinValue)
                    .ThenBy(x => x.Titel ?? string.Empty, StringComparer.CurrentCultureIgnoreCase)
                    .ToList()
                    ?? new List<BekanntmachungRecord>();
            },
            new List<BekanntmachungRecord>());

        public Task<BekanntmachungRecord?> CreateBekanntmachungAsync(BekanntmachungInsertRecord request) => ExecuteAsync<BekanntmachungRecord?>(
            "CreateBekanntmachungAsync",
            async () =>
            {
                if (request == null || string.IsNullOrWhiteSpace(request.Titel) || string.IsNullOrWhiteSpace(request.InhaltHtml))
                    return null;

                var client = await EnsureClientAsync();
                var now = DateTime.UtcNow;
                var insertRecord = new BekanntmachungInsertRecord
                {
                    Titel = CleanRequiredText(request.Titel),
                    InhaltHtml = CleanRequiredText(request.InhaltHtml),
                    SichtbarAb = NormalizeTimestampWithoutTimeZone(request.SichtbarAb),
                    SichtbarBis = NormalizeTimestampWithoutTimeZone(request.SichtbarBis),
                    SortOrder = request.SortOrder,
                    Aktiv = request.Aktiv,
                    CreatedAt = now,
                    UpdatedAt = now
                };

                await client.From<BekanntmachungInsertRecord>().Insert(insertRecord);
                var reloadCandidate = new BekanntmachungRecord
                {
                    Titel = insertRecord.Titel,
                    InhaltHtml = insertRecord.InhaltHtml,
                    SichtbarAb = insertRecord.SichtbarAb,
                    SichtbarBis = insertRecord.SichtbarBis,
                    SortOrder = insertRecord.SortOrder,
                    Aktiv = insertRecord.Aktiv,
                    CreatedAt = insertRecord.CreatedAt,
                    UpdatedAt = insertRecord.UpdatedAt
                };
                var reloadResponse = await client.From<BekanntmachungRecord>().Get();
                var reloadItems = reloadResponse?.Models?
                    .Select(NormalizeBekanntmachungRecord)
                    .ToList()
                    ?? new List<BekanntmachungRecord>();
                var created = reloadItems
                    .Where(x => IsSameBekanntmachungForReload(x, reloadCandidate))
                    .OrderByDescending(x => x.Id)
                    .FirstOrDefault()
                    ?? reloadItems
                        .Where(x => string.Equals(CleanRequiredText(x.Titel), insertRecord.Titel, StringComparison.CurrentCulture))
                        .OrderByDescending(x => x.Id)
                        .FirstOrDefault();

                if (created == null)
                {
                    _logger?.LogWarning("CreateBekanntmachungAsync insert succeeded, but reload returned no matching row. Returning fallback record without reloaded id.");
                    created = NormalizeBekanntmachungRecord(reloadCandidate);
                }

                _logger?.LogInformation("CreateBekanntmachungAsync created bekanntmachung {BekanntmachungId}", created?.Id);
                return created;
            },
            null);

        public Task<bool> UpdateBekanntmachungAsync(BekanntmachungRecord record) => ExecuteAsync(
            "UpdateBekanntmachungAsync",
            async () =>
            {
                if (record == null || record.Id <= 0 || string.IsNullOrWhiteSpace(record.Titel) || string.IsNullOrWhiteSpace(record.InhaltHtml))
                    return false;

                var client = await EnsureClientAsync();
                await client
                    .From<BekanntmachungRecord>()
                    .Where(x => x.Id == record.Id)
                    .Set(x => x.Titel, CleanRequiredText(record.Titel))
                    .Set(x => x.InhaltHtml, CleanRequiredText(record.InhaltHtml))
                    .Set(x => x.SichtbarAb, NormalizeTimestampWithoutTimeZone(record.SichtbarAb))
                    .Set(x => x.SichtbarBis, NormalizeTimestampWithoutTimeZone(record.SichtbarBis))
                    .Set(x => x.SortOrder, record.SortOrder)
                    .Set(x => x.Aktiv, record.Aktiv)
                    .Update();

                _logger?.LogInformation("UpdateBekanntmachungAsync updated bekanntmachung {BekanntmachungId}", record.Id);
                return true;
            },
            false);

        public Task<bool> DeleteBekanntmachungAsync(long id) => ExecuteAsync(
            "DeleteBekanntmachungAsync",
            async () =>
            {
                if (id <= 0)
                    return false;

                var client = await EnsureClientAsync();
                await client
                    .From<BekanntmachungRecord>()
                    .Where(x => x.Id == id)
                    .Delete();

                _logger?.LogInformation("DeleteBekanntmachungAsync deleted bekanntmachung {BekanntmachungId}", id);
                return true;
            },
            false);

        private async Task<(T Result, bool Success)> TryLoadHomeSectionAsync<T>(string sectionName, Func<Task<T>> loader, T fallback)
        {
            try
            {
                return (await loader(), true);
            }
            catch (Exception ex)
            {
                LogHomeLoadFailure(sectionName, ex);
                return (fallback, false);
            }
        }

        public Task<string?> CreateDokumentSignedUrlAsync(string storagePath, int expiresInSeconds = 3600) => ExecuteAsync<string?>(
            "CreateDokumentSignedUrlAsync",
            async () =>
            {
                if (!TryParseStorageReference(storagePath, out var bucket, out var path))
                    return null;

                var client = await EnsureClientAsync();
                return await client.Storage.From(bucket).CreateSignedUrl(path, expiresInSeconds);
            },
            null);

        private Task<T> Unavailable<T>()
        {
            _logger?.LogWarning("Recovered placeholder SupabaseService invoked without reconstructed implementation. User context available: {HasUserContext}", _currentUserContextAccessor?.Invoke() != null);
            return Task.FromException<T>(CreateUnavailableException());
        }

        private async Task<Client> EnsureClientAsync()
        {
            if (_client == null)
                _client = await _clientFactory.CreateAsync();

            return _client;
        }

        private async Task<T> ExecuteAsync<T>(string operation, Func<Task<T>> action, T fallback)
        {
            try
            {
                return await action();
            }
            catch (Exception ex)
            {
                _logger?.LogError(ex, "{Operation} failed.", operation);
                return fallback;
            }
        }

        private static async Task<AppUserRecord?> GetAppUserByMitgliedIdAsync(Client client, int mitgliedId, Guid? authUserId = null)
        {
            AppUserRecord? appUser = null;

            if (mitgliedId > 0)
            {
                var response = await client
                    .From<AppUserRecord>()
                    .Get();

                appUser = response?.Models?
                    .Where(x => x.MitgliedId == mitgliedId)
                    .OrderByDescending(x => x.UpdatedAt)
                    .FirstOrDefault();
            }

            if (appUser != null || !authUserId.HasValue)
                return appUser;

            return await GetAppUserByUserIdAsync(client, authUserId.Value);
        }

        private static async Task<AppUserRecord?> GetAppUserByUserIdAsync(Client client, Guid userId)
        {
            var response = await client
                .From<AppUserRecord>()
                .Where(x => x.UserId == userId)
                .Get();

            return response?.Models?.FirstOrDefault();
        }

        private static async Task ApplyAppUserRolesAsync(Client client, IReadOnlyCollection<MitgliedRecord> members)
        {
            if (members == null || members.Count == 0)
                return;

            try
            {
                var appUsersResponse = await client.From<AppUserRecord>().Get();
                var appUsers = appUsersResponse?.Models?.ToList() ?? new List<AppUserRecord>();

                foreach (var member in members)
                    ApplyAppUserRole(member, appUsers);
            }
            catch
            {
                foreach (var member in members)
                    member.Role = NormalizeAppUserRole(null);
            }
        }

        private static async Task<MitgliedRecord?> ApplyAppUserRoleAsync(Client client, MitgliedRecord? member)
        {
            if (member == null)
                return null;

            try
            {
                var appUser = await GetAppUserByMitgliedIdAsync(client, member.Id, member.AuthUserId);
                member.Role = NormalizeAppUserRole(appUser?.Role);
            }
            catch
            {
                member.Role = NormalizeAppUserRole(null);
            }

            return member;
        }

        private static void ApplyAppUserRole(MitgliedRecord member, IReadOnlyCollection<AppUserRecord> appUsers)
        {
            if (member == null)
                return;

            var appUser = appUsers.FirstOrDefault(x => x.MitgliedId == (long?)member.Id);
            if (appUser == null && member.AuthUserId.HasValue)
                appUser = appUsers.FirstOrDefault(x => x.UserId == member.AuthUserId.Value);

            member.Role = NormalizeAppUserRole(appUser?.Role);
        }

        private static string NormalizeAppUserRole(string? role)
        {
            return UserRoles.ToStorageValue(UserRoles.Parse(role));
        }

        private static DateTime? NormalizeDate(DateTime? value)
        {
            if (!value.HasValue)
                return null;

            var normalized = value.Value.Date.AddHours(12);
            return DateTime.SpecifyKind(normalized, DateTimeKind.Unspecified);
        }

        private static bool HasActiveForeignMitgliedLock(MitgliedRecord member, Guid userGuid, int timeoutMinutes)
        {
            var now = DateTime.SpecifyKind(DateTime.UtcNow, DateTimeKind.Unspecified);
            return member.LockedByUserId.HasValue
                && member.LockedByUserId.Value != userGuid
                && (!member.LockedAt.HasValue || member.LockedAt.Value.AddMinutes(timeoutMinutes) > now);
        }

        private static DateTime NormalizeMeterEichjahr(DateTime value)
        {
            var normalized = new DateTime(value.Year, 1, 1, 12, 0, 0);
            return DateTime.SpecifyKind(normalized, DateTimeKind.Unspecified);
        }

        private static DateTime NormalizeDateTime(DateTime value)
        {
            return DateTime.SpecifyKind(value, DateTimeKind.Unspecified);
        }

        private static string CleanRequiredText(string? value)
        {
            return string.IsNullOrWhiteSpace(value) ? string.Empty : value.Trim();
        }

        private static string? CleanOptionalText(string? value)
        {
            return string.IsNullOrWhiteSpace(value) ? null : value.Trim();
        }

        private static bool IsBelegungActiveOn(ParzellenBelegungRecord belegung, DateTime date)
        {
            var onDate = date.Date;
            var von = (belegung.VonDatum ?? DateTime.MinValue).Date;
            var bis = belegung.BisDatum?.Date;
            return von <= onDate && (bis == null || bis.Value >= onDate);
        }

        private static int GetGartenNrSortKey(string? gartenNr)
        {
            if (string.IsNullOrWhiteSpace(gartenNr))
                return int.MaxValue;

            var digits = new string(gartenNr.TakeWhile(char.IsDigit).ToArray());
            return int.TryParse(digits, out var value) ? value : int.MaxValue;
        }

        private static bool IsMeterActiveOn(DateTime eingebautAm, DateTime? ausgebautAm, DateTime onDate)
        {
            var date = onDate.Date;
            return eingebautAm.Date <= date && (ausgebautAm == null || ausgebautAm.Value.Date >= date);
        }

        private static TimeSpan? NormalizeTerminTime(TimeSpan? value)
        {
            return value.HasValue
                ? new TimeSpan(value.Value.Hours, value.Value.Minutes, 0)
                : null;
        }

        private static DateTime NormalizeDateOnly(DateTime value)
        {
            return new DateTime(value.Year, value.Month, value.Day, 0, 0, 0, DateTimeKind.Unspecified);
        }

        private static DateTime? NormalizeDateOnly(DateTime? value)
        {
            return value.HasValue
                ? NormalizeDateOnly(value.Value)
                : null;
        }

        private static DateTime? NormalizeTimestampWithoutTimeZone(DateTime? value)
        {
            if (!value.HasValue)
                return null;

            var timestamp = value.Value;
            return new DateTime(timestamp.Year, timestamp.Month, timestamp.Day, timestamp.Hour, timestamp.Minute, timestamp.Second, timestamp.Millisecond, DateTimeKind.Unspecified);
        }

        private static DateTime CreateEditorNowDefault()
        {
            return Vereinszeit.NowToMinute();
        }

        private async Task<bool> InsertArbeitseinsatzAsync(ArbeitseinsatzInsertRecord record)
        {
            var payload = new Dictionary<string, object?>
            {
                ["titel"] = record.Titel,
                ["beschreibung"] = record.Beschreibung,
                ["datum"] = FormatPostgresDate(NormalizeDateOnly(record.Datum)),
                ["start_uhrzeit"] = FormatPostgresTime(record.StartUhrzeit),
                ["end_uhrzeit"] = FormatPostgresTime(record.EndUhrzeit),
                ["treffpunkt"] = record.Treffpunkt,
                ["max_teilnehmer"] = record.MaxTeilnehmer,
                ["stunden_wert"] = record.StundenWert,
                ["sichtbar_ab"] = FormatPostgresTimestampWithoutTimeZone(record.SichtbarAb),
                ["sichtbar_bis"] = FormatPostgresTimestampWithoutTimeZone(record.SichtbarBis),
                ["anmeldung_bis"] = FormatPostgresTimestampWithoutTimeZone(record.AnmeldungBis),
                ["aktiv"] = record.Aktiv,
                ["created_at"] = FormatPostgresTimestampWithoutTimeZone(record.CreatedAt),
                ["updated_at"] = FormatPostgresTimestampWithoutTimeZone(record.UpdatedAt)
            };

            return await SendPostgrestWriteAsync(HttpMethod.Post, "arbeitseinsatz", payload);
        }

        private async Task<bool> UpdateArbeitseinsatzPostgrestAsync(ArbeitseinsatzRecord record)
        {
            var payload = new Dictionary<string, object?>
            {
                ["titel"] = CleanRequiredText(record.Titel),
                ["beschreibung"] = CleanOptionalText(record.Beschreibung),
                ["datum"] = FormatPostgresDate(NormalizeDateOnly(record.Datum)),
                ["start_uhrzeit"] = FormatPostgresTime(NormalizeTerminTime(record.StartUhrzeit)),
                ["end_uhrzeit"] = FormatPostgresTime(NormalizeTerminTime(record.EndUhrzeit)),
                ["treffpunkt"] = CleanOptionalText(record.Treffpunkt),
                ["max_teilnehmer"] = record.MaxTeilnehmer,
                ["stunden_wert"] = record.StundenWert < 0 ? 0 : record.StundenWert,
                ["sichtbar_ab"] = FormatPostgresTimestampWithoutTimeZone(NormalizeTimestampWithoutTimeZone(record.SichtbarAb)),
                ["sichtbar_bis"] = FormatPostgresTimestampWithoutTimeZone(NormalizeTimestampWithoutTimeZone(record.SichtbarBis)),
                ["anmeldung_bis"] = FormatPostgresTimestampWithoutTimeZone(NormalizeTimestampWithoutTimeZone(record.AnmeldungBis)),
                ["aktiv"] = record.Aktiv,
                ["updated_at"] = FormatPostgresTimestampWithoutTimeZone(NormalizeTimestampWithoutTimeZone(DateTime.UtcNow))
            };

            return await SendPostgrestWriteAsync(HttpMethod.Patch, $"arbeitseinsatz?id=eq.{record.Id}", payload);
        }

        private async Task<bool> InsertTerminAsync(TerminInsertRecord record)
        {
            var payload = new Dictionary<string, object?>
            {
                ["titel"] = record.Titel,
                ["beschreibung"] = record.Beschreibung,
                ["datum"] = FormatPostgresDate(NormalizeDateOnly(record.Datum)),
                ["start_uhrzeit"] = FormatPostgresTime(record.StartUhrzeit),
                ["end_uhrzeit"] = FormatPostgresTime(record.EndUhrzeit),
                ["sichtbar_ab"] = FormatPostgresTimestampWithoutTimeZone(record.SichtbarAb),
                ["sichtbar_bis"] = FormatPostgresTimestampWithoutTimeZone(record.SichtbarBis),
                ["aktiv"] = record.Aktiv,
                ["created_at"] = FormatPostgresTimestampWithoutTimeZone(record.CreatedAt),
                ["updated_at"] = FormatPostgresTimestampWithoutTimeZone(record.UpdatedAt)
            };

            return await SendPostgrestWriteAsync(HttpMethod.Post, "termin", payload);
        }

        private async Task<bool> UpdateTerminPostgrestAsync(TerminRecord record)
        {
            var payload = new Dictionary<string, object?>
            {
                ["titel"] = CleanRequiredText(record.Titel),
                ["beschreibung"] = CleanOptionalText(record.Beschreibung),
                ["datum"] = FormatPostgresDate(NormalizeDateOnly(record.Datum)),
                ["start_uhrzeit"] = FormatPostgresTime(NormalizeTerminTime(record.StartUhrzeit)),
                ["end_uhrzeit"] = FormatPostgresTime(NormalizeTerminTime(record.EndUhrzeit)),
                ["sichtbar_ab"] = FormatPostgresTimestampWithoutTimeZone(NormalizeTimestampWithoutTimeZone(record.SichtbarAb)),
                ["sichtbar_bis"] = FormatPostgresTimestampWithoutTimeZone(NormalizeTimestampWithoutTimeZone(record.SichtbarBis)),
                ["aktiv"] = record.Aktiv,
                ["updated_at"] = FormatPostgresTimestampWithoutTimeZone(NormalizeTimestampWithoutTimeZone(DateTime.UtcNow))
            };

            return await SendPostgrestWriteAsync(HttpMethod.Patch, $"termin?id=eq.{record.Id}", payload);
        }

        private async Task<bool> SendPostgrestWriteAsync(HttpMethod method, string relativePathAndQuery, IReadOnlyDictionary<string, object?> payload)
        {
            var accessToken = await _authService.GetAccessTokenAsync();
            using var request = new HttpRequestMessage(method, BuildPostgrestUri(relativePathAndQuery));
            request.Headers.Add("apikey", _publishableKey);
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", string.IsNullOrWhiteSpace(accessToken) ? _publishableKey : accessToken);
            request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
            request.Headers.TryAddWithoutValidation("Prefer", "return=minimal");
            request.Content = new StringContent(JsonSerializer.Serialize(payload), Encoding.UTF8, "application/json");

            using var response = await _documentUploadHttpClient.SendAsync(request);
            if (response.IsSuccessStatusCode)
                return true;

            var responseContent = await response.Content.ReadAsStringAsync();
            _logger?.LogWarning("PostgREST write failed for {RelativePath}. Status={StatusCode} Content={Content}", relativePathAndQuery, (int)response.StatusCode, responseContent);
            return false;
        }

        private async Task<List<Dictionary<string, string>>> RunExportRpcViaHttpAsync(string rpcName, object? parameters)
        {
            var accessToken = await _authService.GetAccessTokenAsync();
            using var request = new HttpRequestMessage(HttpMethod.Post, BuildPostgrestUri($"rpc/{Uri.EscapeDataString(rpcName)}"));
            request.Headers.Add("apikey", _publishableKey);
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", string.IsNullOrWhiteSpace(accessToken) ? _publishableKey : accessToken);
            request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
            request.Content = new StringContent(JsonSerializer.Serialize(parameters ?? new { }), Encoding.UTF8, "application/json");

            using var response = await _documentUploadHttpClient.SendAsync(request);
            var responseBody = await response.Content.ReadAsStringAsync();
            if (!response.IsSuccessStatusCode)
                throw new InvalidOperationException($"Export-RPC {rpcName} fehlgeschlagen ({(int)response.StatusCode}): {responseBody}");

            using var document = JsonDocument.Parse(responseBody);
            var result = new List<Dictionary<string, string>>();
            var root = document.RootElement;

            if (root.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in root.EnumerateArray())
                    result.Add(UnwrapJsonElementToDictionary(item));
            }
            else if (root.ValueKind == JsonValueKind.Object)
            {
                result.Add(UnwrapJsonElementToDictionary(root));
            }
            else if (root.ValueKind != JsonValueKind.Null)
            {
                result.Add(new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
                {
                    ["value"] = root.ToString()
                });
            }

            _logger?.LogInformation("Export-RPC {Rpc} returned {Count} materialized rows via HTTP", rpcName, result.Count);
            return result;
        }

        private Uri BuildPostgrestUri(string relativePathAndQuery)
            => new($"{_supabaseUrl.TrimEnd('/')}/rest/v1/{relativePathAndQuery.TrimStart('/')}", UriKind.Absolute);

        private static string FormatPostgresDate(DateTime value)
            => NormalizeDateOnly(value).ToString("yyyy-MM-dd");

        private static string? FormatPostgresTimestampWithoutTimeZone(DateTime? value)
        {
            var normalized = NormalizeTimestampWithoutTimeZone(value);
            return normalized?.ToString("yyyy-MM-dd'T'HH:mm:ss.fffffff");
        }

        private static string? FormatPostgresTime(TimeSpan? value)
            => value.HasValue ? value.Value.ToString(@"hh\:mm\:ss") : null;

        private static DateTime CreateEndOfDayTimestamp(DateTime date)
        {
            var normalized = NormalizeDateOnly(date);
            return new DateTime(normalized.Year, normalized.Month, normalized.Day, 23, 59, 0, DateTimeKind.Unspecified);
        }

        private static string FormatNullableDateTime(DateTime? value)
            => value.HasValue ? value.Value.ToString("O") : "null";

        private static TimeSpan CreateDefaultTerminStartTime()
        {
            var now = Vereinszeit.Now;
            return new TimeSpan(now.Hour, now.Minute, 0);
        }

        private static TimeSpan CreateDefaultTerminEndTime(TimeSpan startTime)
        {
            var candidate = startTime.Add(TimeSpan.FromHours(1));
            return candidate > new TimeSpan(23, 59, 0) ? new TimeSpan(23, 59, 0) : candidate;
        }

        private static bool IsCurrentlyVisible(bool aktiv, DateTime? sichtbarAb, DateTime? sichtbarBis, DateTime referenceTime)
        {
            return aktiv
                && (!sichtbarAb.HasValue || sichtbarAb.Value <= referenceTime)
                && (!sichtbarBis.HasValue || sichtbarBis.Value >= referenceTime);
        }

        private static MitgliedGesetzlicherVertreterRecord? ResolveAktivenGesetzlichenVertreter(IEnumerable<MitgliedGesetzlicherVertreterRecord>? records, DateTime? stichtag = null)
        {
            var referenceDate = (stichtag ?? DateTime.Today).Date;
            return (records ?? Enumerable.Empty<MitgliedGesetzlicherVertreterRecord>())
                .Where(x => x.MinderjaehrigesMitgliedId > 0 && x.VertreterMitgliedId > 0)
                .Where(x => x.GueltigAb.Date <= referenceDate)
                .Where(x => !x.GueltigBis.HasValue || x.GueltigBis.Value.Date >= referenceDate)
                .OrderByDescending(x => !x.GueltigBis.HasValue)
                .ThenByDescending(x => x.GueltigAb)
                .ThenByDescending(x => x.Id)
                .FirstOrDefault();
        }

        private static ArbeitseinsatzRecord NormalizeArbeitseinsatzRecord(ArbeitseinsatzRecord record)
        {
            return new ArbeitseinsatzRecord
            {
                Id = record.Id,
                Titel = record.Titel,
                Beschreibung = record.Beschreibung,
                Datum = NormalizeDateOnly(record.Datum),
                StartUhrzeit = NormalizeTerminTime(record.StartUhrzeit),
                EndUhrzeit = NormalizeTerminTime(record.EndUhrzeit),
                Treffpunkt = record.Treffpunkt,
                MaxTeilnehmer = record.MaxTeilnehmer,
                StundenWert = record.StundenWert,
                SichtbarAb = NormalizeTimestampWithoutTimeZone(record.SichtbarAb),
                SichtbarBis = NormalizeTimestampWithoutTimeZone(record.SichtbarBis),
                AnmeldungBis = NormalizeTimestampWithoutTimeZone(record.AnmeldungBis),
                Aktiv = record.Aktiv,
                CreatedAt = record.CreatedAt,
                UpdatedAt = record.UpdatedAt
            };
        }

        private static TerminRecord NormalizeTerminRecord(TerminRecord record)
        {
            return new TerminRecord
            {
                Id = record.Id,
                Titel = record.Titel,
                Beschreibung = record.Beschreibung,
                Datum = NormalizeDateOnly(record.Datum),
                StartUhrzeit = NormalizeTerminTime(record.StartUhrzeit),
                EndUhrzeit = NormalizeTerminTime(record.EndUhrzeit),
                SichtbarAb = NormalizeTimestampWithoutTimeZone(record.SichtbarAb),
                SichtbarBis = NormalizeTimestampWithoutTimeZone(record.SichtbarBis),
                Aktiv = record.Aktiv,
                CreatedAt = record.CreatedAt,
                UpdatedAt = record.UpdatedAt
            };
        }

        private static BekanntmachungRecord NormalizeBekanntmachungRecord(BekanntmachungRecord record)
        {
            return new BekanntmachungRecord
            {
                Id = record.Id,
                Titel = record.Titel,
                InhaltHtml = record.InhaltHtml,
                SichtbarAb = NormalizeTimestampWithoutTimeZone(record.SichtbarAb),
                SichtbarBis = NormalizeTimestampWithoutTimeZone(record.SichtbarBis),
                SortOrder = record.SortOrder,
                Aktiv = record.Aktiv,
                CreatedAt = record.CreatedAt,
                UpdatedAt = record.UpdatedAt
            };
        }

        private static bool IsArbeitsstundeOffen(ArbeitsstundeRecord record)
            => ArbeitsstundenPruefprozess.IsOffenerPrueffall(record.Status, record.Freigegeben);

        private static bool HasActiveArbeitsstundenLock(ArbeitsstundeRecord record, string currentUserId, DateTime now, int timeoutMinutes)
        {
            return !string.IsNullOrWhiteSpace(record.LockedByUserId)
                && !string.Equals(record.LockedByUserId, currentUserId, StringComparison.OrdinalIgnoreCase)
                && record.LockedAt.HasValue
                && record.LockedAt.Value.AddMinutes(timeoutMinutes) > now;
        }

        private async Task<ArbeitsstundenReviewLockResult> BuildArbeitsstundenReviewLockResultAsync(bool acquired, string? lockedByUserId, DateTime? lockedAt)
        {
            var displayName = lockedByUserId;
            if (Guid.TryParse(lockedByUserId, out var authGuid))
            {
                var mitglieder = await GetMitgliederAsync();
                var mitglied = mitglieder.FirstOrDefault(x => x.AuthUserId == authGuid);
                if (mitglied != null)
                    displayName = FormatMemberName(mitglied);
            }

            return new ArbeitsstundenReviewLockResult
            {
                Acquired = acquired,
                LockedByUserId = lockedByUserId,
                LockedByDisplayName = displayName,
                LockedAt = lockedAt
            };
        }

        private static bool IsSameTerminForReload(TerminRecord left, TerminRecord right)
        {
            return string.Equals(CleanRequiredText(left.Titel), CleanRequiredText(right.Titel), StringComparison.CurrentCulture)
                && string.Equals(CleanOptionalText(left.Beschreibung), CleanOptionalText(right.Beschreibung), StringComparison.CurrentCulture)
                && left.Datum.Date == right.Datum.Date
                && NormalizeTerminTime(left.StartUhrzeit) == NormalizeTerminTime(right.StartUhrzeit)
                && NormalizeTerminTime(left.EndUhrzeit) == NormalizeTerminTime(right.EndUhrzeit)
                && left.Aktiv == right.Aktiv
                && left.SichtbarAb == right.SichtbarAb
                && left.SichtbarBis == right.SichtbarBis;
        }

        private static bool IsSameBekanntmachungForReload(BekanntmachungRecord left, BekanntmachungRecord right)
        {
            return string.Equals(CleanRequiredText(left.Titel), CleanRequiredText(right.Titel), StringComparison.CurrentCulture)
                && string.Equals(CleanRequiredText(left.InhaltHtml), CleanRequiredText(right.InhaltHtml), StringComparison.CurrentCulture)
                && left.SichtbarAb == right.SichtbarAb
                && left.SichtbarBis == right.SichtbarBis
                && left.SortOrder == right.SortOrder
                && left.Aktiv == right.Aktiv;
        }

        private static bool IsSameArbeitseinsatzForReload(ArbeitseinsatzRecord left, ArbeitseinsatzRecord right)
        {
            return string.Equals(CleanRequiredText(left.Titel), CleanRequiredText(right.Titel), StringComparison.CurrentCulture)
                && string.Equals(CleanOptionalText(left.Beschreibung), CleanOptionalText(right.Beschreibung), StringComparison.CurrentCulture)
                && left.Datum.Date == right.Datum.Date
                && NormalizeTerminTime(left.StartUhrzeit) == NormalizeTerminTime(right.StartUhrzeit)
                && NormalizeTerminTime(left.EndUhrzeit) == NormalizeTerminTime(right.EndUhrzeit)
                && string.Equals(CleanOptionalText(left.Treffpunkt), CleanOptionalText(right.Treffpunkt), StringComparison.CurrentCulture)
                && left.MaxTeilnehmer == right.MaxTeilnehmer
                && left.StundenWert == right.StundenWert
                && left.SichtbarAb == right.SichtbarAb
                && left.SichtbarBis == right.SichtbarBis
                && left.AnmeldungBis == right.AnmeldungBis
                && left.Aktiv == right.Aktiv;
        }

        private async Task<List<StromzaehlerRecord>> GetStromzaehlerForParzelleAsync(int parzelleId)
            => (await GetZaehlerForParzelleAsync(parzelleId, "strom"))
                .Select(MapStromzaehlerRecord)
                .ToList();

        private async Task<List<WasserzaehlerRecord>> GetWasserzaehlerForParzelleAsync(int parzelleId)
            => (await GetZaehlerForParzelleAsync(parzelleId, "wasser"))
                .Select(MapWasserzaehlerRecord)
                .ToList();

        private async Task<bool> AddZaehlerCoreAsync(string medium, long parzelleId, string? zaehlernummer, DateTime eichdatum, DateTime eingebautAm)
        {
            var normalizedMedium = NormalizeZaehlerMedium(medium);
            if (string.IsNullOrWhiteSpace(normalizedMedium) || parzelleId <= 0 || string.IsNullOrWhiteSpace(zaehlernummer))
                return false;

            try
            {
                await ValidateZaehlerInsertPreconditionsAsync(parzelleId, normalizedMedium);

                var client = await EnsureClientAsync();
                await client.From<ZaehlerInsertRecord>().Insert(new ZaehlerInsertRecord
                {
                    ParzelleId = parzelleId,
                    Medium = normalizedMedium,
                    Zaehlernummer = zaehlernummer.Trim(),
                    Eichdatum = NormalizeMeterEichjahr(eichdatum),
                    EingebautAm = NormalizeDateTime(eingebautAm.Date)
                });

                return true;
            }
            catch (InvalidOperationException)
            {
                throw;
            }
            catch (PostgrestException ex) when (IsMissingZaehlerRfidPrecondition(ex))
            {
                throw new InvalidOperationException(BuildMissingZaehlerRfidMessage(normalizedMedium), ex);
            }
            catch (PostgrestException ex) when (IsZaehlerMediumNotAllowedPrecondition(ex))
            {
                throw new InvalidOperationException(BuildZaehlerMediumNotAllowedMessage(normalizedMedium), ex);
            }
            catch (PostgrestException ex)
            {
                LogPostgrestFailure($"AddZaehlerCoreAsync({normalizedMedium})", ex);
                return false;
            }
            catch (Exception ex)
            {
                _logger?.LogError(ex, "AddZaehlerCoreAsync({Medium}) failed.", normalizedMedium);
                return false;
            }
        }

        private async Task ValidateZaehlerInsertPreconditionsAsync(long parzelleId, string normalizedMedium)
        {
            var parzelle = await GetParzelleRecordByIdAsync(parzelleId)
                ?? throw new InvalidOperationException("Die gewählte Parzelle wurde nicht gefunden.");

            if (string.Equals(normalizedMedium, "wasser", StringComparison.OrdinalIgnoreCase))
            {
                if (!parzelle.HatWasser)
                    throw new InvalidOperationException($"Für {parzelle.DisplayName} ist Wasser nicht freigeschaltet.");

                if (string.IsNullOrWhiteSpace(parzelle.RfidWasser))
                    throw new InvalidOperationException(BuildMissingZaehlerRfidMessage(normalizedMedium));

                return;
            }

            if (!parzelle.HatStrom)
                throw new InvalidOperationException($"Für {parzelle.DisplayName} ist Strom nicht freigeschaltet.");

            if (string.IsNullOrWhiteSpace(parzelle.RfidStrom))
                throw new InvalidOperationException(BuildMissingZaehlerRfidMessage(normalizedMedium));
        }

        private async Task<ParzelleRecord?> GetParzelleRecordByIdAsync(long parzelleId)
        {
            if (parzelleId <= 0 || parzelleId > int.MaxValue)
                return null;

            var client = await EnsureClientAsync();
            var response = await client
                .From<ParzelleRecord>()
                .Where(x => x.Id == (int)parzelleId)
                .Get();

            return response?.Models?.FirstOrDefault();
        }

        private async Task<List<ZaehlerRecord>> GetZaehlerForParzelleAsync(int parzelleId, string medium)
        {
            var normalizedMedium = NormalizeZaehlerMedium(medium);
            if (string.IsNullOrWhiteSpace(normalizedMedium))
                return new List<ZaehlerRecord>();

            var client = await EnsureClientAsync();
            var response = await client
                .From<ZaehlerRecord>()
                .Where(x => x.ParzelleId == parzelleId)
                .Where(x => x.Medium == normalizedMedium)
                .Get();

            return response?.Models?
                .OrderByDescending(x => x.EingebautAm)
                .ThenByDescending(x => x.Id)
                .ToList()
                ?? new List<ZaehlerRecord>();
        }

        private static StromzaehlerRecord MapStromzaehlerRecord(ZaehlerRecord source)
        {
            return new StromzaehlerRecord
            {
                Id = source.Id,
                ParzelleId = source.ParzelleId,
                IstHauptzaehler = source.IstHauptzaehler,
                Anlagenbereich = source.Anlagenbereich,
                Zaehlernummer = source.Zaehlernummer,
                Eichdatum = source.Eichdatum,
                EingebautAm = source.EingebautAm,
                AusgebautAm = source.AusgebautAm
            };
        }

        private static SelectableActiveMeter MapSelectableActiveMeter(ZaehlerRecord source)
            => new(
                source.Id,
                source.Medium,
                source.Zaehlernummer,
                source.ParzelleId,
                source.IstHauptzaehler,
                source.Anlagenbereich,
                source.EingebautAm);

        private static WasserzaehlerRecord MapWasserzaehlerRecord(ZaehlerRecord source)
        {
            return new WasserzaehlerRecord
            {
                Id = source.Id,
                ParzelleId = source.ParzelleId,
                IstHauptzaehler = source.IstHauptzaehler,
                Anlagenbereich = source.Anlagenbereich,
                Zaehlernummer = source.Zaehlernummer,
                Eichdatum = source.Eichdatum,
                EingebautAm = source.EingebautAm,
                AusgebautAm = source.AusgebautAm
            };
        }

        private async Task<List<ZaehlerAblesungDTO>> GetAblesungenAsync<TMeter>(IReadOnlyCollection<TMeter> meters)
            where TMeter : class
        {
            if (meters.Count == 0)
                return new List<ZaehlerAblesungDTO>();

            var client = await EnsureClientAsync();
            var response = await client.From<AblesungRecord>().Get();
            var ablesungen = response?.Models ?? new List<AblesungRecord>();

            if (typeof(TMeter) == typeof(StromzaehlerRecord))
            {
                var meterById = meters.Cast<StromzaehlerRecord>().ToDictionary(x => x.Id, x => x);
                return ablesungen
                    .Where(x => meterById.ContainsKey(x.ZaehlerId))
                    .Where(x => !AblesungPruefstatus.IsAbgelehnt(x.Pruefstatus))
                    .OrderByDescending(x => x.Ablesedatum)
                    .ThenByDescending(x => x.Id)
                    .Select(x => MapZaehlerAblesungDto(x, meterById[x.ZaehlerId].Zaehlernummer, meterById[x.ZaehlerId].Eichdatum))
                    .ToList();
            }

            var wasserById = meters.Cast<WasserzaehlerRecord>().ToDictionary(x => x.Id, x => x);
            return ablesungen
                .Where(x => wasserById.ContainsKey(x.ZaehlerId))
                .Where(x => !AblesungPruefstatus.IsAbgelehnt(x.Pruefstatus))
                .OrderByDescending(x => x.Ablesedatum)
                .ThenByDescending(x => x.Id)
                .Select(x => MapZaehlerAblesungDto(x, wasserById[x.ZaehlerId].Zaehlernummer, wasserById[x.ZaehlerId].Eichdatum))
                .ToList();
        }

        private async Task<AblesungRecord?> GetOffeneReviewAblesungAsync(long ablesungId)
        {
            if (ablesungId <= 0)
                return null;

            var client = await EnsureClientAsync();
            var response = await client
                .From<AblesungRecord>()
                .Where(x => x.Id == ablesungId)
                .Get();

            var existing = response?.Models?.FirstOrDefault();
            return existing != null
                   && string.Equals(AblesungPruefstatus.Normalize(existing.Pruefstatus, existing.Freigegeben), AblesungPruefstatus.Eingereicht, StringComparison.Ordinal)
                ? existing
                : null;
        }

        private static string BuildReviewCorrectionComment(string kommentar)
            => $"Korrigiert im Prüfprozess: {kommentar}";

        private static string BuildReviewRemovalComment(string begruendung)
            => $"Im Prüfprozess entfernt: {begruendung}";

        private static ZaehlerAblesungDTO MapZaehlerAblesungDto(AblesungRecord record, string zaehlernummer, DateTime eichdatum)
        {
            return new ZaehlerAblesungDTO
            {
                AblesungId = record.Id,
                ZaehlerId = record.ZaehlerId,
                Ablesedatum = record.Ablesedatum,
                Stand = record.Stand,
                Zaehlernummer = zaehlernummer,
                Eichdatum = eichdatum,
                Freigegeben = record.Freigegeben,
                Pruefstatus = AblesungPruefstatus.Normalize(record.Pruefstatus, record.Freigegeben),
                Pruefkommentar = record.Pruefkommentar,
                GeprueftVon = record.GeprueftVon,
                GeprueftAm = record.GeprueftAm,
                FotoPfad = record.FotoPfad,
                FotoDateiname = record.FotoDateiname,
                FotoDriveFileId = record.FotoDriveFileId
            };
        }

        private static string? FormatMemberName(MitgliedRecord? member)
        {
            if (member == null)
                return null;

            var fullName = $"{member.Vorname} {member.Name}".Trim();
            return string.IsNullOrWhiteSpace(fullName) ? member.Email : fullName;
        }

        private static string GetMemberLastNameSortKey(MitgliedRecord? member)
        {
            if (!string.IsNullOrWhiteSpace(member?.Name))
                return member.Name.Trim();

            return FormatMemberName(member) ?? string.Empty;
        }

        private static string GetMemberFirstNameSortKey(MitgliedRecord? member)
        {
            if (!string.IsNullOrWhiteSpace(member?.Vorname))
                return member.Vorname.Trim();

            return string.Empty;
        }

        private void LogPostgrestFailure(string operation, PostgrestException ex)
        {
            var detail = BuildPostgrestDiagnosticDetail(ex);
            _logger?.LogError(ex, "{Operation} failed. {Detail}", operation, detail);
            Debug.WriteLine($"[{operation}] {detail}");
        }

        private static InvalidOperationException CreatePostgrestSaveException(string fallbackMessage, PostgrestException ex)
            => new(BuildPostgrestUserMessage(fallbackMessage, ex), ex);

        private static string BuildPostgrestUserMessage(string fallbackMessage, PostgrestException ex)
        {
            var detail = ExtractPostgrestRelevantMessage(ex);
            return string.IsNullOrWhiteSpace(detail)
                ? fallbackMessage
                : $"{fallbackMessage} {detail}";
        }

        private static string BuildPostgrestDiagnosticDetail(PostgrestException ex)
        {
            var parts = new List<string>();
            if ((int)ex.StatusCode > 0)
                parts.Add($"HTTP {(int)ex.StatusCode}");

            if (!string.IsNullOrWhiteSpace(ex.Reason.ToString()))
                parts.Add($"Reason={ex.Reason}");

            var payload = TryParsePostgrestErrorPayload(ex.Content);
            if (payload != null)
            {
                if (!string.IsNullOrWhiteSpace(payload.Code))
                    parts.Add($"Code={payload.Code}");

                if (!string.IsNullOrWhiteSpace(payload.Message))
                    parts.Add($"Message={payload.Message}");

                if (!string.IsNullOrWhiteSpace(payload.Details))
                    parts.Add($"Details={payload.Details}");

                if (!string.IsNullOrWhiteSpace(payload.Hint))
                    parts.Add($"Hint={payload.Hint}");
            }
            else
            {
                var relevantMessage = ExtractPostgrestRelevantMessage(ex);
                if (!string.IsNullOrWhiteSpace(relevantMessage))
                    parts.Add(relevantMessage);
            }

            return string.Join(" | ", parts.Where(x => !string.IsNullOrWhiteSpace(x)).Distinct(StringComparer.CurrentCulture));
        }

        private static string ExtractPostgrestRelevantMessage(PostgrestException ex)
        {
            var payload = TryParsePostgrestErrorPayload(ex.Content);
            if (!string.IsNullOrWhiteSpace(payload?.Message))
                return payload!.Message!;

            if (!string.IsNullOrWhiteSpace(payload?.Details))
                return payload!.Details!;

            return string.IsNullOrWhiteSpace(ex.Message)
                ? string.Empty
                : Regex.Replace(ex.Message.Trim(), "\\s+", " ");
        }

        private static bool IsMissingZaehlerRfidPrecondition(PostgrestException ex)
        {
            var message = ExtractPostgrestRelevantMessage(ex).ToLowerInvariant();
            return message.Contains("rfid") && (message.Contains("parzelle") || message.Contains("medium") || message.Contains("zaehler"));
        }

        private static bool IsZaehlerMediumNotAllowedPrecondition(PostgrestException ex)
        {
            var message = ExtractPostgrestRelevantMessage(ex).ToLowerInvariant();
            return message.Contains("medium") && (message.Contains("not allowed") || message.Contains("nicht") || message.Contains("parzelle"));
        }

        private static string BuildMissingZaehlerRfidMessage(string medium)
            => $"Für diese Parzelle ist noch keine RFID für {MediumDisplayName(medium)} hinterlegt. Bitte zuerst RFID einrichten.";

        private static string BuildZaehlerMediumNotAllowedMessage(string medium)
            => $"Für diese Parzelle ist {MediumDisplayName(medium)} nicht freigeschaltet.";

        private static string? NormalizeZaehlerMedium(string? medium)
        {
            if (string.IsNullOrWhiteSpace(medium))
                return null;

            var normalized = medium.Trim().ToLowerInvariant();
            return normalized is "strom" or "wasser" ? normalized : null;
        }

        private static PostgrestErrorPayload? TryParsePostgrestErrorPayload(string? content)
        {
            if (string.IsNullOrWhiteSpace(content))
                return null;

            try
            {
                using var document = JsonDocument.Parse(content);
                if (document.RootElement.ValueKind != JsonValueKind.Object)
                    return null;

                return new PostgrestErrorPayload(
                    TryGetJsonString(document.RootElement, "code"),
                    TryGetJsonString(document.RootElement, "message"),
                    TryGetJsonString(document.RootElement, "details"),
                    TryGetJsonString(document.RootElement, "hint"));
            }
            catch
            {
                return null;
            }
        }

        private static string? TryGetJsonString(JsonElement element, string propertyName)
        {
            if (!element.TryGetProperty(propertyName, out var property) || property.ValueKind == JsonValueKind.Null)
                return null;

            return property.ValueKind == JsonValueKind.String
                ? property.GetString()
                : property.ToString();
        }

        private sealed record PostgrestErrorPayload(string? Code, string? Message, string? Details, string? Hint);

        private void LogHomeLoadFailure(string sectionName, Exception ex)
        {
            _logger?.LogError(ex, "Home load section {SectionName} failed.", sectionName);
            Debug.WriteLine($"[HomeLoad] {sectionName} failed: {ex}");
        }

        private void LogHomeLoadInfo(string sectionName, string message)
        {
            _logger?.LogInformation("Home load section {SectionName}: {Message}", sectionName, message);
            Debug.WriteLine($"[HomeLoad] {sectionName}: {message}");
        }

        private async Task<HomeWorkHoursSummary?> LoadPflichtstundenSummaryAsync(int mitgliedId, int year)
        {
            var client = await EnsureClientAsync();
            var homeMitgliedId = await ResolveHomeMitgliedIdAsync(mitgliedId);
            var saisons = await GetSaisonRecordsAsync();
            var currentSeason = saisons
                .OrderByDescending(x => x.Jahr == year)
                .ThenByDescending(x => x.Jahr)
                .FirstOrDefault();

            PflichtstundenUebersichtRecord? record = null;
            var loadedRecordCount = 0;

            foreach (var saison in GetPflichtstundenCandidateSeasons(saisons, year))
            {
                var records = await LoadPflichtstundenForSaisonAsync(client, homeMitgliedId, saison.Id);
                loadedRecordCount += records.Count;

                record = records
                    .Where(x => x.MitgliedId == homeMitgliedId)
                    .OrderByDescending(x => x.SaisonId == currentSeason?.Id)
                    .ThenByDescending(GetPflichtstundenYear)
                    .FirstOrDefault();

                if (record != null)
                    break;
            }

            LogHomeLoadInfo("LoadPflichtstundenSummaryAsync", $"Pflichtstunden-View lieferte {loadedRecordCount} Datensätze nach Hauptmitglied- und Saison-Filter.");

            if (record == null)
                return null;

            return new HomeWorkHoursSummary
            {
                Year = GetPflichtstundenYear(record),
                RequiredHours = record.PflichtstundenSoll,
                WorkedHours = record.GeleisteteStunden,
                OpenHours = record.OffeneStunden,
                MaintenanceWorkHoursCredit = record.WartungsvertragGutschriftStunden,
                HasMaintenanceContract = record.HatWartungsvertrag,
                IsAgeExempt = record.Altersbefreit,
                IsExempt = record.IstBefreit,
                RuleReason = record.Regelgrund?.Trim() ?? string.Empty
            };
        }

        private async Task<WartungsvertragBundle> LoadWartungsvertragBundleAsync()
        {
            var client = await EnsureClientAsync();
            var wartungsvertraegeResponse = await client.From<WartungsvertragRecord>().Get();
            var wartungsvertraege = wartungsvertraegeResponse?.Models?
                .ToList()
                ?? new List<WartungsvertragRecord>();

            if (wartungsvertraege.Count == 0)
                return new WartungsvertragBundle(new List<WartungsvertragRecord>(), new List<WartungsvertragZuordnungRecord>(), new List<WartungsvertragZuordnungRecord>(), new Dictionary<long, MitgliedRecord>(), new Dictionary<long, string>(), new Dictionary<long, int>());

            var contractIds = wartungsvertraege.Select(x => x.Id).ToHashSet();
            var numberResponse = await client.From<WartungsvertragFachnummerRecord>().Get();
            var contractNumbers = numberResponse?.Models?
                .Where(x => x.Vertragsnummer is >= 90000 and <= 99999)
                .ToDictionary(x => x.WartungsvertragId, x => x.Vertragsnummer!.Value)
                ?? new Dictionary<long, int>();
            var zuordnungenResponse = await client.From<WartungsvertragZuordnungRecord>().Get();
            var members = await GetMitgliederAsync();
            var operationalMembers = members
                .Where(OperationalDataFilter.IsOperationalMember)
                .Where(x => x.Id > 0)
                .ToDictionary(x => (long)x.Id, x => x);

            var activeDate = DateTime.Today;
            var assignments = zuordnungenResponse?.Models?
                .Where(x => x.WartungsvertragId > 0)
                .Where(x => x.HauptmitgliedId > 0)
                .Where(x => contractIds.Contains(x.WartungsvertragId))
                .Where(x => operationalMembers.ContainsKey(x.HauptmitgliedId))
                .OrderBy(x => x.WartungsvertragId)
                .ThenBy(x => x.GueltigAb)
                .ThenBy(x => x.Id)
                .ToList()
                ?? new List<WartungsvertragZuordnungRecord>();
            var activeAssignments = assignments.Where(x => IsWartungsvertragZuordnungAktivOn(x, activeDate)).ToList();

            var parzellen = await GetAllParzellenAsync();
            var belegungen = await GetAllParzellenBelegungenAsync();
            var gardenLookup = BuildWartungsvertragGardenLookup(parzellen, belegungen, operationalMembers.Keys, activeDate);

            return new WartungsvertragBundle(wartungsvertraege, assignments, activeAssignments, operationalMembers, gardenLookup, contractNumbers);
        }

        private async Task<WartungsvertragAssignmentSaveResult> SaveWartungsvertragAssignmentsForMembersAsync(long wartungsvertragId, DateTime gueltigAb, IReadOnlyCollection<int> mitgliedIds)
        {
            var client = await EnsureClientAsync();
            var contract = await GetWartungsvertragByIdInternalAsync(client, wartungsvertragId);
            if (contract == null)
                return CreateWartungsvertragAssignmentSaveResult(false, "Der ausgewählte Wartungsvertrag konnte nicht geladen werden.", mitgliedIds.Count, 0, 0);

            var bundle = await LoadWartungsvertragBundleAsync();
            var items = new List<WartungsvertragAssignmentSaveItem>();
            foreach (var memberId in mitgliedIds)
            {
                bundle.MembersById.TryGetValue(memberId, out var member);
                var memberName = BuildWartungsvertragMemberDisplayName(member);
                var normalizedId = member == null ? 0 : await ResolveHomeMitgliedIdAsync(memberId);
                if (normalizedId <= 0)
                {
                    items.Add(CreateWartungsvertragAssignmentSaveItem(memberId, memberName, contract, false, "Ungültiges Hauptmitglied."));
                    continue;
                }

                try
                {
                    await client.From<WartungsvertragZuordnungInsertRecord>().Insert(new WartungsvertragZuordnungInsertRecord
                    {
                        WartungsvertragId = wartungsvertragId, HauptmitgliedId = normalizedId, GueltigAb = gueltigAb.Date,
                        CreatedAt = DateTime.UtcNow, UpdatedAt = DateTime.UtcNow
                    });
                    var item = CreateWartungsvertragAssignmentSaveItem(memberId, memberName, contract, true, "Gespeichert.");
                    long? assignmentId;
                    try
                    {
                        assignmentId = await FindWartungsvertragZuordnungIdAsync(wartungsvertragId, normalizedId, gueltigAb.Date);
                    }
                    catch (Exception ex)
                    {
                        _logger?.LogError(ex, "Stored maintenance assignment could not be reloaded for document workflow. Contract {ContractId}, member {MemberId}.", wartungsvertragId, normalizedId);
                        items.Add(item with { DokumentMessage = "Zuordnung wurde gespeichert, das Wartungsvertragsdokument konnte jedoch nicht erstellt werden. Bitte den Dokumentworkflow aus der Mitgliedsansicht nachholen." });
                        continue;
                    }
                    items.Add(assignmentId is > 0
                        ? await AttachWartungsvertragDokumentWorkflowAsync(item, assignmentId.Value)
                        : item with { DokumentMessage = "Zuordnung wurde gespeichert, das Wartungsvertragsdokument konnte jedoch nicht erstellt werden. Die Zuordnung konnte für den Dokumentworkflow nicht wieder geladen werden; bitte aus der Mitgliedsansicht nachholen." });
                }
                catch (PostgrestException ex)
                {
                    LogPostgrestFailure("AssignMitgliederToWartungsvertragAsync", ex);
                    items.Add(CreateWartungsvertragAssignmentSaveItem(memberId, memberName, contract, false, BuildWartungsvertragAssignmentUserMessage(ex)));
                }
                catch (Exception ex)
                {
                    _logger?.LogError(ex, "AssignMitgliederToWartungsvertragAsync failed for member {MemberId}.", memberId);
                    items.Add(CreateWartungsvertragAssignmentSaveItem(memberId, memberName, contract, false, "Zuordnung konnte nicht gespeichert werden."));
                }
            }
            return CreateWartungsvertragAssignmentSaveResult(items, mitgliedIds.Count);
        }

        private async Task<WartungsvertragAssignmentSaveResult> SaveWartungsvertragAssignmentsForContractsAsync(int mitgliedId, DateTime gueltigAb, IReadOnlyCollection<long> contractIds)
        {
            var client = await EnsureClientAsync();
            var bundle = await LoadWartungsvertragBundleAsync();
            bundle.MembersById.TryGetValue(mitgliedId, out var member);
            var memberName = BuildWartungsvertragMemberDisplayName(member);
            var normalizedId = member == null ? 0 : await ResolveHomeMitgliedIdAsync(mitgliedId);
            var items = new List<WartungsvertragAssignmentSaveItem>();
            foreach (var contractId in contractIds)
            {
                var contract = bundle.Contracts.FirstOrDefault(x => x.Id == contractId);
                if (contract == null || !contract.Aktiv)
                {
                    items.Add(CreateWartungsvertragAssignmentSaveItem(mitgliedId, memberName, contractId, contract?.Titel, false, "Der Wartungsvertrag ist nicht aktiv oder nicht verfügbar."));
                    continue;
                }
                if (normalizedId <= 0)
                {
                    items.Add(CreateWartungsvertragAssignmentSaveItem(mitgliedId, memberName, contract, false, "Ungültiges Hauptmitglied."));
                    continue;
                }
                try
                {
                    await client.From<WartungsvertragZuordnungInsertRecord>().Insert(new WartungsvertragZuordnungInsertRecord
                    {
                        WartungsvertragId = contractId, HauptmitgliedId = normalizedId, GueltigAb = gueltigAb.Date,
                        CreatedAt = DateTime.UtcNow, UpdatedAt = DateTime.UtcNow
                    });
                    var item = CreateWartungsvertragAssignmentSaveItem(mitgliedId, memberName, contract, true, "Gespeichert.");
                    long? assignmentId;
                    try
                    {
                        assignmentId = await FindWartungsvertragZuordnungIdAsync(contractId, normalizedId, gueltigAb.Date);
                    }
                    catch (Exception ex)
                    {
                        _logger?.LogError(ex, "Stored maintenance assignment could not be reloaded for document workflow. Contract {ContractId}, member {MemberId}.", contractId, normalizedId);
                        items.Add(item with { DokumentMessage = "Zuordnung wurde gespeichert, das Wartungsvertragsdokument konnte jedoch nicht erstellt werden. Bitte den Dokumentworkflow aus der Mitgliedsansicht nachholen." });
                        continue;
                    }
                    items.Add(assignmentId is > 0
                        ? await AttachWartungsvertragDokumentWorkflowAsync(item, assignmentId.Value)
                        : item with { DokumentMessage = "Zuordnung wurde gespeichert, das Wartungsvertragsdokument konnte jedoch nicht erstellt werden. Die Zuordnung konnte für den Dokumentworkflow nicht wieder geladen werden; bitte aus der Mitgliedsansicht nachholen." });
                }
                catch (PostgrestException ex)
                {
                    LogPostgrestFailure("AssignWartungsvertraegeToMitgliedAsync", ex);
                    items.Add(CreateWartungsvertragAssignmentSaveItem(mitgliedId, memberName, contract, false, BuildWartungsvertragAssignmentUserMessage(ex)));
                }
                catch (Exception ex)
                {
                    _logger?.LogError(ex, "AssignWartungsvertraegeToMitgliedAsync failed for contract {ContractId}.", contractId);
                    items.Add(CreateWartungsvertragAssignmentSaveItem(mitgliedId, memberName, contract, false, "Zuordnung konnte nicht gespeichert werden."));
                }
            }
            return CreateWartungsvertragAssignmentSaveResult(items, contractIds.Count);
        }

        private static WartungsvertragAssignmentSaveItem CreateWartungsvertragAssignmentSaveItem(int memberId, string memberName, WartungsvertragRecord contract, bool success, string message)
            => CreateWartungsvertragAssignmentSaveItem(memberId, memberName, contract.Id, contract.Titel, success, message);

        private static WartungsvertragAssignmentSaveItem CreateWartungsvertragAssignmentSaveItem(int memberId, string memberName, long contractId, string? contractTitle, bool success, string message)
            => new() { MitgliedId = memberId, MitgliedName = memberName, WartungsvertragId = contractId, WartungsvertragTitel = CleanWartungsvertragText(contractTitle, "Wartungsvertrag"), Success = success, Message = message };

        private async Task<long?> FindWartungsvertragZuordnungIdAsync(long wartungsvertragId, long hauptmitgliedId, DateTime gueltigAb)
        {
            var client = await EnsureClientAsync();
            var response = await client.From<WartungsvertragZuordnungRecord>()
                .Where(x => x.WartungsvertragId == wartungsvertragId)
                .Where(x => x.HauptmitgliedId == hauptmitgliedId)
                .Where(x => x.GueltigAb == gueltigAb)
                .Get();
            return response?.Models?.OrderByDescending(x => x.Id).FirstOrDefault()?.Id;
        }

        private async Task<WartungsvertragAssignmentSaveItem> AttachWartungsvertragDokumentWorkflowAsync(
            WartungsvertragAssignmentSaveItem item,
            long wartungsvertragZuordnungId)
        {
            try
            {
                var workflow = await EnsureWartungsvertragDokumentWorkflowAsync(wartungsvertragZuordnungId);
                return item with
                {
                    ZuordnungId = wartungsvertragZuordnungId,
                    DokumentStatus = workflow.Status,
                    DokumentMessage = workflow.Fehlermeldung
                        ?? "Zuordnung gespeichert, Wartungsvertragsdokument noch nicht erzeugt."
                };
            }
            catch (Exception ex)
            {
                _logger?.LogError(ex, "Wartungsvertrag document workflow could not be ensured for assignment {AssignmentId}.", wartungsvertragZuordnungId);
                return item with
                {
                    ZuordnungId = wartungsvertragZuordnungId,
                    DokumentStatus = "dokument_ausstehend",
                    DokumentMessage = "Zuordnung wurde gespeichert, das Wartungsvertragsdokument konnte jedoch nicht erstellt werden. " + ex.Message
                };
            }
        }

        private static string BuildWartungsvertragAssignmentUserMessage(PostgrestException ex)
        {
            var text = (ex.Content ?? string.Empty).ToLowerInvariant();
            if (text.Contains("max_aktive") || text.Contains("kapaz") || text.Contains("kontingent")) return "Maximale Anzahl aktiver Zuordnungen erreicht.";
            if (text.Contains("overlap") || text.Contains("doppel") || text.Contains("bereits")) return "Doppelzuordnung im gewählten Zeitraum.";
            if (text.Contains("gueltig") || text.Contains("daterange")) return "Ungültiger Zeitraum.";
            if (text.Contains("hauptmitglied")) return "Ungültiges Hauptmitglied.";
            return "Zuordnung konnte nicht gespeichert werden.";
        }

        private static WartungsvertragAssignmentSaveResult CreateWartungsvertragAssignmentSaveResult(List<WartungsvertragAssignmentSaveItem> items, int requestedCount)
        {
            var successCount = items.Count(x => x.Success);
            var failed = items.Where(x => !x.Success).ToList();
            var message = failed.Count == 0
                ? $"{successCount} Zuordnung(en) wurden gespeichert."
                : successCount == 0
                    ? $"Keine von {requestedCount} Zuordnungen wurde gespeichert. {string.Join(" ", failed.Select(x => x.AnzeigeText))}"
                    : $"{successCount} von {requestedCount} Zuordnungen wurden gespeichert. {string.Join(" ", failed.Select(x => x.AnzeigeText))}";
            return new WartungsvertragAssignmentSaveResult { Success = successCount > 0, Message = message, RequestedCount = requestedCount, AddedCount = successCount, RemainingFreeSlots = 0, Items = items };
        }

        private static WartungsvertragAssignmentSaveResult CreateWartungsvertragAssignmentSaveResult(bool success, string message, int requestedCount, int addedCount, int remainingFreeSlots)
        {
            return new WartungsvertragAssignmentSaveResult
            {
                Success = success,
                Message = message,
                RequestedCount = requestedCount,
                AddedCount = addedCount,
                RemainingFreeSlots = remainingFreeSlots
            };
        }

        private async Task<WartungsvertragRecord?> GetWartungsvertragByIdInternalAsync(Client client, long wartungsvertragId)
        {
            var response = await client
                .From<WartungsvertragRecord>()
                .Where(x => x.Id == wartungsvertragId)
                .Get();

            return response?.Models?.FirstOrDefault();
        }

        private static bool IsWartungsvertragZuordnungAktivOn(WartungsvertragZuordnungRecord zuordnung, DateTime date)
        {
            var target = date.Date;
            var start = zuordnung.GueltigAb.Date;
            var end = zuordnung.GueltigBis?.Date;

            return start <= target && (!end.HasValue || end.Value >= target);
        }

        private static Dictionary<long, string> BuildWartungsvertragGardenLookup(
            IReadOnlyCollection<ParzelleRecord> parzellen,
            IReadOnlyCollection<ParzellenBelegungRecord> belegungen,
            IEnumerable<long> operationalMemberIds,
            DateTime activeDate)
        {
            var memberIds = operationalMemberIds.ToHashSet();
            var parzellenById = parzellen
                .Where(x => x.Id > 0)
                .ToDictionary(x => x.Id);

            return belegungen
                .Where(x => x.MitgliedId > 0 && memberIds.Contains(x.MitgliedId))
                .Where(x => x.ParzelleId > 0 && parzellenById.ContainsKey(x.ParzelleId))
                .Where(x => IsWartungsvertragBelegungAktivOn(x, activeDate))
                .GroupBy(x => (long)x.MitgliedId)
                .ToDictionary(
                    x => x.Key,
                    x => string.Join(", ", x
                        .Select(b => parzellenById[b.ParzelleId].GartenNr)
                        .Where(g => !string.IsNullOrWhiteSpace(g))
                        .Select(g => g.Trim())
                        .Distinct(StringComparer.CurrentCultureIgnoreCase)
                        .OrderBy(GetWartungsvertragGartenNrSortKey)
                        .ThenBy(g => g, StringComparer.CurrentCultureIgnoreCase)));
        }

        private static bool IsWartungsvertragBelegungAktivOn(ParzellenBelegungRecord belegung, DateTime date)
        {
            var target = date.Date;
            var start = belegung.VonDatum?.Date;
            var end = belegung.BisDatum?.Date;

            return (!start.HasValue || start.Value <= target)
                && (!end.HasValue || end.Value >= target);
        }

        private static ImpressumKontaktItem CreateImpressumKontaktItem(ImpressumKontaktRecord contact)
        {
            return new ImpressumKontaktItem
            {
                Funktion = string.IsNullOrWhiteSpace(contact.Bezeichnung) ? "Funktion" : contact.Bezeichnung.Trim(),
                Name = string.Join(" ", new[] { contact.Vorname, contact.Nachname }.Where(x => !string.IsNullOrWhiteSpace(x))).Trim(),
                Handy = contact.Handy?.Trim() ?? string.Empty,
                Adresse = string.Join(", ", new[] { contact.Adresse, string.Join(" ", new[] { contact.Plz, contact.Ort }.Where(x => !string.IsNullOrWhiteSpace(x))) }.Where(x => !string.IsNullOrWhiteSpace(x))).Trim(),
                IsHauptkontakt = contact.IstHauptkontakt
            };
        }

        private static string BuildImpressumDisplayName(MitgliedRecord? member)
        {
            if (member == null)
                return "Aktuell nicht hinterlegt.";

            var fullName = string.Join(" ", new[] { member.Vorname, member.Name }
                .Where(x => !string.IsNullOrWhiteSpace(x))
                .Select(x => x!.Trim()));

            return string.IsNullOrWhiteSpace(fullName)
                ? "Aktuell nicht hinterlegt."
                : fullName;
        }

        private static string BuildImpressumHandy(MitgliedRecord? member)
        {
            if (member == null)
                return string.Empty;

            return string.IsNullOrWhiteSpace(member.Handy)
                ? string.Empty
                : member.Handy.Trim();
        }

        private static string BuildImpressumAdresse(MitgliedRecord? member)
        {
            if (member == null)
                return string.Empty;

            var addressParts = new List<string>();
            if (!string.IsNullOrWhiteSpace(member.Adresse))
                addressParts.Add(member.Adresse.Trim());

            var cityParts = new[] { member.Plz, member.Ort }
                .Where(x => !string.IsNullOrWhiteSpace(x))
                .Select(x => x!.Trim())
                .ToList();

            if (cityParts.Count > 0)
                addressParts.Add(string.Join(" ", cityParts));

            return string.Join(", ", addressParts);
        }

        private static WartungsvertragOverviewItem CreateWartungsvertragOverviewItem(
            WartungsvertragRecord contract,
            IReadOnlyDictionary<long, int> countsByContractId)
        {
            var belegt = countsByContractId.TryGetValue(contract.Id, out var count) ? count : 0;
            var maxKontingent = Math.Max(1, contract.MaxAktiveZuordnungen);

            return new WartungsvertragOverviewItem
            {
                Id = contract.Id,
                Titel = CleanWartungsvertragText(contract.Titel, "Wartungsvertrag"),
                Kurzbeschreibung = BuildWartungsvertragKurzbeschreibung(contract),
                MaxKontingent = maxKontingent,
                Belegt = belegt,
                Frei = Math.Max(0, maxKontingent - belegt),
                BefreitVonPflichtstunden = contract.BefreitVonPflichtstunden,
                ArbeitsstundenGutschrift = contract.ArbeitsstundenGutschrift,
                Aktiv = contract.Aktiv
            };
        }

        private static MemberWartungsvertragItem? CreateMemberWartungsvertragItem(
            WartungsvertragZuordnungRecord zuordnung,
            IReadOnlyDictionary<long, WartungsvertragRecord> contractsById,
            IReadOnlyDictionary<long, int> countsByContractId,
            IReadOnlyDictionary<long, int> contractNumbersById,
            DateTime stichtag)
        {
            if (!contractsById.TryGetValue(zuordnung.WartungsvertragId, out var contract))
                return null;

            var overview = CreateWartungsvertragOverviewItem(contract, countsByContractId);
            return new MemberWartungsvertragItem
            {
                ZuordnungId = zuordnung.Id,
                Id = overview.Id,
                Vertragsnummer = contractNumbersById.TryGetValue(overview.Id, out var number) ? number : null,
                Titel = overview.Titel,
                Kurzbeschreibung = overview.Kurzbeschreibung,
                MaxKontingent = overview.MaxKontingent,
                Belegt = overview.Belegt,
                Frei = overview.Frei,
                BefreitVonPflichtstunden = overview.BefreitVonPflichtstunden,
                ArbeitsstundenGutschrift = overview.ArbeitsstundenGutschrift,
                Aktiv = overview.Aktiv,
                GueltigAb = zuordnung.GueltigAb,
                GueltigBis = zuordnung.GueltigBis,
                Zeitstatus = WartungsvertragZeitmodell.Klassifiziere(zuordnung.GueltigAb, zuordnung.GueltigBis, stichtag)
            };
        }

        private static WartungsvertragAssignedMemberItem CreateWartungsvertragAssignedMemberItem(
            WartungsvertragZuordnungRecord zuordnung,
            WartungsvertragBundle bundle)
        {
            bundle.MembersById.TryGetValue(zuordnung.HauptmitgliedId, out var member);

            return new WartungsvertragAssignedMemberItem
            {
                MitgliedId = zuordnung.HauptmitgliedId is > 0 and <= int.MaxValue ? (int)zuordnung.HauptmitgliedId : 0,
                DisplayName = BuildWartungsvertragMemberDisplayName(member),
                GartenNummern = bundle.GardenNumbersByMemberId.TryGetValue(zuordnung.HauptmitgliedId, out var gardens)
                    ? gardens
                    : string.Empty,
                MitgliedskontextText = member?.HauptmitgliedId is > 0
                    ? "Nebenmitglied"
                    : "Hauptmitglied",
                GueltigAb = zuordnung.GueltigAb,
                GueltigBis = zuordnung.GueltigBis,
                Zeitstatus = WartungsvertragZeitmodell.Klassifiziere(zuordnung.GueltigAb, zuordnung.GueltigBis, DateTime.Today)
            };
        }

        private static string BuildWartungsvertragMemberDisplayName(MitgliedRecord? member)
        {
            return member == null ? "Mitglied unbekannt" : FormatMemberReferenceLabel(member);
        }

        private static string BuildWartungsvertragKurzbeschreibung(WartungsvertragRecord contract)
        {
            var text = CleanWartungsvertragText(FirstNonEmpty(contract.Beschreibung, contract.Bereich, contract.Bemerkung));
            if (text.Length <= 140)
                return text;

            return text[..137].TrimEnd() + "...";
        }

        private static string CleanWartungsvertragText(string? text, string fallback = "-")
        {
            if (string.IsNullOrWhiteSpace(text))
                return fallback;

            var cleaned = Regex.Replace(text.Trim(), "\\s+", " ");
            return string.IsNullOrWhiteSpace(cleaned) ? fallback : cleaned;
        }

        private static int GetWartungsvertragGartenNrSortKey(string? gartenNr)
        {
            if (string.IsNullOrWhiteSpace(gartenNr))
                return int.MaxValue;

            var digits = new string(gartenNr.TakeWhile(char.IsDigit).ToArray());
            return int.TryParse(digits, out var number) ? number : int.MaxValue;
        }

        private static int NormalizeWartungsvertragKontingent(int maxAktiveZuordnungen)
            => Math.Max(1, maxAktiveZuordnungen);

        private static decimal NormalizeWartungsvertragArbeitsstundenGutschrift(decimal arbeitsstundenGutschrift)
            => Math.Max(0, arbeitsstundenGutschrift);

        private static bool IsSameWartungsvertragForReload(WartungsvertragRecord existing, WartungsvertragRecord candidate)
        {
            return string.Equals(NormalizeComparableWartungsvertragText(existing.Titel), NormalizeComparableWartungsvertragText(candidate.Titel), StringComparison.CurrentCulture)
                && string.Equals(NormalizeComparableWartungsvertragText(existing.Beschreibung), NormalizeComparableWartungsvertragText(candidate.Beschreibung), StringComparison.CurrentCulture)
                && existing.MaxAktiveZuordnungen == candidate.MaxAktiveZuordnungen
                && existing.Aktiv == candidate.Aktiv;
        }

        private static string NormalizeComparableWartungsvertragText(string? value)
            => string.IsNullOrWhiteSpace(value) ? string.Empty : value.Trim();

        private sealed record WartungsvertragBundle(
            List<WartungsvertragRecord> Contracts,
            List<WartungsvertragZuordnungRecord> Assignments,
            List<WartungsvertragZuordnungRecord> ActiveAssignments,
            Dictionary<long, MitgliedRecord> MembersById,
            Dictionary<long, string> GardenNumbersByMemberId,
            Dictionary<long, int> ContractNumbersById);

        private async Task<List<HomeWorkAssignmentItem>> LoadStartseiteArbeitseinsaetzeAsync()
        {
            var client = await EnsureClientAsync();
            var response = await client.From<StartseiteArbeitseinsatzRecord>().Get();
            var records = response?.Models?
                .Select(NormalizeStartseiteArbeitseinsatzRecord)
                .ToList()
                ?? new List<StartseiteArbeitseinsatzRecord>();

            await EnrichStartseiteArbeitseinsatzRegistrationStateAsync(client, records);

            return records
                .OrderBy(x => x.Datum)
                .ThenBy(x => x.StartUhrzeit ?? TimeSpan.MaxValue)
                .ThenBy(x => x.EndUhrzeit ?? TimeSpan.MaxValue)
                .ThenBy(x => x.Titel ?? string.Empty, StringComparer.CurrentCultureIgnoreCase)
                .Select(MapHomeWorkAssignment)
                .ToList()
                ?? new List<HomeWorkAssignmentItem>();
        }

        private async Task<List<HomeAppointmentItem>> LoadStartseiteTermineAsync()
        {
            var client = await EnsureClientAsync();
            var response = await client.From<StartseiteTerminRecord>().Get();
            var records = response?.Models?
                .Select(NormalizeStartseiteTerminRecord)
                .ToList()
                ?? new List<StartseiteTerminRecord>();

            return records
                .OrderBy(x => x.Datum ?? DateTime.MaxValue)
                .ThenBy(x => x.StartUhrzeit ?? TimeSpan.MaxValue)
                .ThenBy(x => x.EndUhrzeit ?? TimeSpan.MaxValue)
                .ThenBy(x => FirstNonEmpty(x.Titel, x.Thema) ?? string.Empty, StringComparer.CurrentCultureIgnoreCase)
                .ThenBy(x => x.Id)
                .Select(MapHomeAppointment)
                .ToList()
                ?? new List<HomeAppointmentItem>();
        }

        private async Task<List<HomeAnnouncementItem>> LoadStartseiteBekanntmachungenAsync()
        {
            var client = await EnsureClientAsync();
            var response = await client.From<StartseiteBekanntmachungRecord>().Get();
            var records = response?.Models?.ToList() ?? new List<StartseiteBekanntmachungRecord>();
            return records
                .OrderBy(x => x.SortOrder ?? int.MaxValue)
                .ThenByDescending(x => x.CreatedAt ?? DateTime.MinValue)
                .ThenByDescending(x => x.Id)
                .Select(MapHomeAnnouncement)
                .ToList()
                ?? new List<HomeAnnouncementItem>();
        }

        private async Task<List<StartseiteTerminRecord>> FilterVisibleStartseiteTermineAsync(global::Supabase.Client client, List<StartseiteTerminRecord> records)
        {
            if (records.Count == 0)
                return records;

            var response = await client.From<TerminRecord>().Get();
            var byId = response?.Models?
                .Select(NormalizeTerminRecord)
                .ToDictionary(x => x.Id) ?? new Dictionary<long, TerminRecord>();
            var now = CreateEditorNowDefault();

            return records
                .Where(x => byId.TryGetValue(x.Id, out var record)
                            && OperationalDataFilter.IsOperationalTermin(record)
                            && IsCurrentlyVisible(record.Aktiv, record.SichtbarAb, record.SichtbarBis, now))
                .ToList();
        }

        private static HomeOperationalItem BuildWorkHoursItem(HomeWorkHoursSummary summary)
        {
            var parts = new List<string>();
            if (summary.RequiredHours.HasValue)
                parts.Add($"Soll {FormatHours(summary.RequiredHours.Value)}");
            if (summary.WorkedHours.HasValue)
                parts.Add($"geleistet {FormatHours(summary.WorkedHours.Value)}");
            if (summary.OpenHours.HasValue)
                parts.Add($"offen {FormatHours(summary.OpenHours.Value)}");
            if (!string.IsNullOrWhiteSpace(summary.RuleReason))
                parts.Add(summary.RuleReason);

            return new HomeOperationalItem
            {
                Title = $"Arbeitsstunden {summary.Year}",
                Message = string.Join(" · ", parts),
                IsWarning = summary.OpenHours.GetValueOrDefault() > 0
            };
        }

        private HomeWorkAssignmentItem MapHomeWorkAssignment(StartseiteArbeitseinsatzRecord record)
        {
            var description = NormalizeHomeText(record.Beschreibung);
            var capacityText = BuildCapacityText(record.AngemeldetCount, record.FreiePlaetze);
            var title = record.Titel ?? "Arbeitseinsatz";
            var begin = FormatTimeValue(record.StartUhrzeit);
            var end = FormatTimeValue(record.EndUhrzeit);
            var now = Vereinszeit.Now;
            var canRegister = TryGetCurrentMitgliedId().HasValue
                && record.Aktiv
                && !record.IstAngemeldet
                && record.FreiePlaetze != 0
                && (!record.AnmeldungBis.HasValue || record.AnmeldungBis.Value >= now)
                && !WorkAssignmentRules.HasStarted(record.Datum, record.StartUhrzeit, now);
            var detailInfoLines = new List<string>();

            AddDetailLine(detailInfoLines, "Datum", record.Datum.ToString("dd.MM.yyyy"));
            AddDetailLine(detailInfoLines, "Treffpunkt", record.Treffpunkt);

            if (record.FreiePlaetze.HasValue)
                AddDetailLine(detailInfoLines, "Max. Teilnehmer", (record.AngemeldetCount + record.FreiePlaetze.Value).ToString());

            return new HomeWorkAssignmentItem
            {
                Id = record.Id,
                Title = title,
                Subtitle = record.Datum.ToString("dd.MM.yyyy"),
                StartTimeText = begin ?? string.Empty,
                EndTimeText = end ?? string.Empty,
                Details = description,
                DetailInfo = string.Join(Environment.NewLine, detailInfoLines),
                RegistrationInfo = BuildWorkAssignmentRegistrationInfo(record, capacityText, canRegister),
                CanRegister = canRegister,
                CanSignOff = record.IstAngemeldet
                    && !WorkAssignmentRules.HasStarted(
                        record.Datum,
                        record.StartUhrzeit,
                        now)
            };
        }

        private static string BuildWorkAssignmentRegistrationInfo(StartseiteArbeitseinsatzRecord record, string capacityText, bool canRegister)
        {
            if (record.IstAngemeldet)
            {
                return string.IsNullOrWhiteSpace(capacityText)
                    ? "Du bist angemeldet"
                    : $"Du bist angemeldet · {capacityText}";
            }

            if (!string.IsNullOrWhiteSpace(capacityText))
                return capacityText;

            return canRegister
                ? "Anmeldung möglich"
                : string.Empty;
        }

        private static HomeAppointmentItem MapHomeAppointment(StartseiteTerminRecord record)
        {
            var title = FirstNonEmpty(record.Titel, record.Thema) ?? "Termin";
            var details = NormalizeHomeText(FirstNonEmpty(record.Beschreibung, record.Inhalt));
            var detailInfoLines = new List<string>();
            var begin = FormatTimeValue(record.StartUhrzeit) ?? NormalizeTimeValue(record.Beginn);
            var end = FormatTimeValue(record.EndUhrzeit) ?? NormalizeTimeValue(record.Ende);

            AddDetailLine(detailInfoLines, "Thema", record.Thema, value => !string.Equals(value, title, StringComparison.CurrentCultureIgnoreCase));
            AddDetailLine(detailInfoLines, "Datum", record.Datum?.ToString("dd.MM.yyyy"));
            AddDetailLine(detailInfoLines, "Ort", record.Ort);

            return new HomeAppointmentItem
            {
                Id = record.Id,
                Date = record.Datum,
                StartTime = record.StartUhrzeit ?? ParseTimeValue(record.Beginn),
                EndTime = record.EndUhrzeit ?? ParseTimeValue(record.Ende),
                Title = title,
                Subtitle = record.Datum?.ToString("dd.MM.yyyy") ?? string.Empty,
                StartTimeText = begin ?? string.Empty,
                EndTimeText = end ?? string.Empty,
                Details = details,
                DetailInfo = string.Join(Environment.NewLine, detailInfoLines)
            };
        }

        private static HomeAnnouncementItem MapHomeAnnouncement(StartseiteBekanntmachungRecord record)
        {
            var published = record.SichtbarAb ?? record.CreatedAt ?? record.VeroeffentlichtAm ?? record.Datum ?? record.ErstelltAm ?? record.UpdatedAt;
            var created = record.CreatedAt ?? record.VeroeffentlichtAm ?? record.Datum ?? record.ErstelltAm ?? record.UpdatedAt;
            var title = FirstNonEmpty(record.Titel, record.Betreff, record.Thema) ?? "Bekanntmachung";
            var detailInfoLines = new List<string>();

            AddDetailLine(detailInfoLines, "Betreff", record.Betreff, value => !string.Equals(value, title, StringComparison.CurrentCultureIgnoreCase));
            AddDetailLine(detailInfoLines, "Thema", record.Thema, value => !string.Equals(value, title, StringComparison.CurrentCultureIgnoreCase) && !string.Equals(value, record.Betreff, StringComparison.CurrentCultureIgnoreCase));
            AddDetailLine(detailInfoLines, "Sichtbar ab", record.SichtbarAb?.ToString("dd.MM.yyyy HH:mm"));
            AddDetailLine(detailInfoLines, "Sichtbar bis", record.SichtbarBis?.ToString("dd.MM.yyyy HH:mm"));
            AddDetailLine(detailInfoLines, "Veröffentlicht am", created?.ToString("dd.MM.yyyy HH:mm"));
            AddDetailLine(detailInfoLines, "Kurztext", record.Kurztext);

            return new HomeAnnouncementItem
            {
                Id = record.Id,
                Title = title,
                Subtitle = published.HasValue ? published.Value.ToString("dd.MM.yyyy") : string.Empty,
                Content = NormalizeHomeText(FirstNonEmpty(record.Inhalt, record.Text, record.InhaltHtml, record.Beschreibung, record.Kurztext)),
                HtmlContent = FirstNonEmpty(record.InhaltHtml, record.Inhalt, record.Text, record.Beschreibung, record.Kurztext) ?? string.Empty,
                DetailInfo = string.Join(Environment.NewLine, detailInfoLines)
            };
        }

        private static void AddDetailLine(List<string> lines, string label, string? value, Func<string, bool>? predicate = null)
        {
            if (string.IsNullOrWhiteSpace(value))
                return;

            var trimmed = value.Trim();
            if (predicate != null && !predicate(trimmed))
                return;

            lines.Add($"{label}: {trimmed}");
        }

        private async Task<int> ResolveHomeMitgliedIdAsync(int mitgliedId)
        {
            var member = await GetMitgliedByIdAsync(mitgliedId);
            if (member?.HauptmitgliedId is > 0)
                return member.HauptmitgliedId.Value;

            return mitgliedId;
        }

        private static IEnumerable<SaisonRecord> GetPflichtstundenCandidateSeasons(IEnumerable<SaisonRecord> saisons, int year)
        {
            return saisons
                .OrderByDescending(x => x.Jahr == year)
                .ThenByDescending(x => x.Jahr)
                .ThenByDescending(x => x.Id);
        }

        private static async Task<List<PflichtstundenUebersichtRecord>> LoadPflichtstundenForSaisonAsync(
            Client client,
            int homeMitgliedId,
            int saisonId)
        {
            var response = await client
                .From<PflichtstundenUebersichtRecord>()
                .Filter("saison_id", global::Supabase.Postgrest.Constants.Operator.Equals, saisonId)
                .Filter("mitglied_id", global::Supabase.Postgrest.Constants.Operator.Equals, homeMitgliedId)
                .Get();

            return response?.Models?.ToList() ?? new List<PflichtstundenUebersichtRecord>();
        }

        private static int GetPflichtstundenYear(PflichtstundenUebersichtRecord record)
        {
            return record.Jahr ?? record.SaisonJahr ?? 0;
        }

        private static string BuildDateSubtitle(DateTime? date, string? begin, string? end)
        {
            var parts = new List<string>();
            if (date.HasValue)
                parts.Add(date.Value.ToString("dd.MM.yyyy"));

            var timePart = BuildTimeRange(begin, end);
            if (!string.IsNullOrWhiteSpace(timePart))
                parts.Add(timePart);

            return string.Join(" · ", parts);
        }

        private static WorkAssignmentRegistrationResult CreateRegistrationResult(bool success, string message, HomeWorkAssignmentItem? updatedItem = null)
        {
            return new WorkAssignmentRegistrationResult
            {
                Success = success,
                Message = message,
                UpdatedItem = updatedItem
            };
        }

        private async Task<ArbeitseinsatzRecord?> GetArbeitseinsatzByIdAsync(global::Supabase.Client client, int arbeitseinsatzId)
        {
            var response = await client
                .From<ArbeitseinsatzRecord>()
                .Where(x => x.Id == arbeitseinsatzId)
                .Get();

            var record = response?.Models?
                .Select(NormalizeArbeitseinsatzRecord)
                .FirstOrDefault();

            return OperationalDataFilter.IsOperationalArbeitseinsatz(record)
                ? record
                : null;
        }

        private async Task<List<ArbeitseinsatzAnmeldungRecord>> GetAktiveArbeitseinsatzAnmeldungenAsync(global::Supabase.Client client, int arbeitseinsatzId)
        {
            var response = await client
                .From<ArbeitseinsatzAnmeldungRecord>()
                .Where(x => x.ArbeitseinsatzId == arbeitseinsatzId)
                .Where(x => x.Status == "angemeldet")
                .Get();

            return response?.Models?.ToList() ?? new List<ArbeitseinsatzAnmeldungRecord>();
        }

        private async Task<HomeWorkAssignmentItem?> TryLoadHomeWorkAssignmentItemAsync(global::Supabase.Client client, int arbeitseinsatzId)
        {
            var response = await client
                .From<StartseiteArbeitseinsatzRecord>()
                .Where(x => x.Id == arbeitseinsatzId)
                .Get();

            var record = response?.Models?.FirstOrDefault();
            if (record == null)
                return null;

            await EnrichStartseiteArbeitseinsatzRegistrationStateAsync(client, new List<StartseiteArbeitseinsatzRecord> { record });
            return MapHomeWorkAssignment(record);
        }

        private async Task EnrichStartseiteArbeitseinsatzRegistrationStateAsync(global::Supabase.Client client, List<StartseiteArbeitseinsatzRecord> records)
        {
            if (records.Count == 0)
                return;

            var anmeldungenResponse = await client
                .From<ArbeitseinsatzAnmeldungRecord>()
                .Where(x => x.Status == "angemeldet")
                .Get();

            var anmeldungenByArbeitseinsatzId = anmeldungenResponse?.Models?
                .GroupBy(x => x.ArbeitseinsatzId)
                .ToDictionary(x => x.Key, x => x.ToList())
                ?? new Dictionary<int, List<ArbeitseinsatzAnmeldungRecord>>();

            var currentMemberId = TryGetCurrentMitgliedId();
            foreach (var record in records)
            {
                anmeldungenByArbeitseinsatzId.TryGetValue(record.Id, out var anmeldungen);
                anmeldungen ??= new List<ArbeitseinsatzAnmeldungRecord>();
                record.IstAngemeldet = currentMemberId.HasValue && anmeldungen.Any(x => x.MitgliedId == currentMemberId.Value);
            }
        }

        private int? TryGetCurrentMitgliedId()
        {
            var userContext = _currentUserContextAccessor?.Invoke();
            return userContext?.MitgliedId is > 0 and <= int.MaxValue
                ? (int)userContext.MitgliedId.Value
                : null;
        }

        private static async Task EnrichStartseiteTerminTimesAsync(global::Supabase.Client client, List<StartseiteTerminRecord> records)
        {
            if (records.Count == 0 || records.All(HasStartseiteTimeValues))
                return;

            var response = await client.From<TerminRecord>().Get();
            var lookup = response?.Models?
                .Where(x => x.Id > 0)
                .ToDictionary(x => (int)x.Id)
                ?? new Dictionary<int, TerminRecord>();

            foreach (var record in records)
            {
                if (HasStartseiteTimeValues(record) || !lookup.TryGetValue(record.Id, out var source))
                    continue;

                record.Beginn ??= FormatTimeValue(source.StartUhrzeit);
                record.Ende ??= FormatTimeValue(source.EndUhrzeit);
            }
        }

        private static bool HasStartseiteTimeValues(StartseiteTerminRecord record)
        {
            return !string.IsNullOrWhiteSpace(record.Beginn) || !string.IsNullOrWhiteSpace(record.Ende);
        }

        private static string? FormatTimeValue(TimeSpan? value)
        {
            return value?.ToString(@"hh\:mm");
        }

        private static string BuildTimeRange(string? begin, string? end)
        {
            begin = NormalizeTimeValue(begin);
            end = NormalizeTimeValue(end);

            if (string.IsNullOrWhiteSpace(begin) && string.IsNullOrWhiteSpace(end))
                return string.Empty;
            if (string.IsNullOrWhiteSpace(end))
                return begin ?? string.Empty;
            if (string.IsNullOrWhiteSpace(begin))
                return end ?? string.Empty;

            return $"{begin} – {end}";
        }

        private static string? NormalizeTimeValue(string? value)
        {
            if (string.IsNullOrWhiteSpace(value))
                return null;

            value = value.Trim();
            return TimeSpan.TryParse(value, out var time)
                ? time.ToString(@"hh\:mm")
                : value;
        }

        private static TimeSpan? ParseTimeValue(string? value)
        {
            return TimeSpan.TryParse(value, out var time) ? time : null;
        }

        private static string BuildCapacityText(int? angemeldetCount, int? freiePlaetze)
        {
            var parts = new List<string>();
            if (angemeldetCount.HasValue)
                parts.Add($"Angemeldet: {angemeldetCount.Value}");
            if (freiePlaetze.HasValue)
                parts.Add($"Freie Plätze: {freiePlaetze.Value}");

            return string.Join(" · ", parts);
        }

        private static string NormalizeHomeText(string? value)
        {
            if (string.IsNullOrWhiteSpace(value))
                return string.Empty;

            var normalized = value
                .Replace("<br>", Environment.NewLine, StringComparison.OrdinalIgnoreCase)
                .Replace("<br/>", Environment.NewLine, StringComparison.OrdinalIgnoreCase)
                .Replace("<br />", Environment.NewLine, StringComparison.OrdinalIgnoreCase)
                .Replace("</p>", Environment.NewLine + Environment.NewLine, StringComparison.OrdinalIgnoreCase);

            normalized = Regex.Replace(normalized, "<[^>]+>", string.Empty);
            normalized = normalized.Replace("&nbsp;", " ", StringComparison.OrdinalIgnoreCase);
            return normalized.Trim();
        }

        private static string FormatHours(decimal value)
        {
            return $"{value:0.##} h";
        }

        private static bool HasSignedFormularDokument(IEnumerable<DokumentRecord>? records, string formularDokumentTyp)
        {
            foreach (var record in records ?? Enumerable.Empty<DokumentRecord>())
            {
                if (record.ArchiviertAt.HasValue)
                    continue;

                var info = MapDocumentInfo(record);
                if (string.Equals(info.FormularDokumentTypKey, formularDokumentTyp, StringComparison.Ordinal)
                    && string.Equals(info.FormularDokumentStatusKey, FormularDokumentStatus.Signiert, StringComparison.Ordinal))
                {
                    return true;
                }
            }

            return false;
        }

        private static DocumentInfo MapDocumentInfo(DokumentRecord record)
        {
            var storagePath = CleanOptionalText(record.StoragePath) ?? string.Empty;
            var fallbackName = string.IsNullOrWhiteSpace(storagePath)
                ? string.Empty
                : Path.GetFileName(storagePath.Replace('\\', '/'));

            return new DocumentInfo
            {
                Id = record.Id,
                Title = FirstNonEmpty(record.Titel, record.Dateiname, fallbackName) ?? string.Empty,
                Name = FirstNonEmpty(record.Titel, record.Dateiname, fallbackName) ?? string.Empty,
                Bucket = CleanOptionalText(record.Bucket) ?? string.Empty,
                StoragePath = storagePath,
                Dateiname = FirstNonEmpty(record.Dateiname, fallbackName) ?? string.Empty,
                MimeType = CleanOptionalText(record.MimeType) ?? string.Empty,
                DriveFileId = CleanOptionalText(record.DriveFileId) ?? string.Empty,
                Size = record.SizeBytes,
                CreatedBy = record.CreatedBy,
                CreatedAt = record.CreatedAt,
                UpdatedAt = record.UpdatedAt
            };
        }

        private static StartseiteTerminRecord NormalizeStartseiteTerminRecord(StartseiteTerminRecord record)
        {
            return new StartseiteTerminRecord
            {
                Id = record.Id,
                Titel = record.Titel,
                Thema = record.Thema,
                Datum = NormalizeDateOnly(record.Datum),
                StartUhrzeit = record.StartUhrzeit,
                EndUhrzeit = record.EndUhrzeit,
                SichtbarAb = record.SichtbarAb,
                SichtbarBis = record.SichtbarBis,
                Beginn = record.Beginn,
                Ende = record.Ende,
                Ort = record.Ort,
                Beschreibung = record.Beschreibung,
                Inhalt = record.Inhalt
            };
        }

        private static StartseiteArbeitseinsatzRecord NormalizeStartseiteArbeitseinsatzRecord(StartseiteArbeitseinsatzRecord record)
        {
            return new StartseiteArbeitseinsatzRecord
            {
                Id = record.Id,
                Titel = record.Titel,
                Datum = NormalizeDateOnly(record.Datum),
                StartUhrzeit = record.StartUhrzeit,
                EndUhrzeit = record.EndUhrzeit,
                Treffpunkt = record.Treffpunkt,
                Beschreibung = record.Beschreibung,
                MaxTeilnehmer = record.MaxTeilnehmer,
                StundenWert = record.StundenWert,
                SichtbarAb = record.SichtbarAb,
                SichtbarBis = record.SichtbarBis,
                AnmeldungBis = record.AnmeldungBis,
                Aktiv = record.Aktiv,
                FreiePlaetze = record.FreiePlaetze,
                AngemeldetCount = record.AngemeldetCount,
                IstAngemeldet = record.IstAngemeldet
            };
        }

        private static bool TryParseStorageReference(string? storageReference, out string bucket, out string path)
        {
            bucket = string.Empty;
            path = string.Empty;

            if (string.IsNullOrWhiteSpace(storageReference))
                return false;

            var normalized = storageReference.Trim().Replace('\\', '/');
            var separatorIndex = normalized.IndexOf(':');
            if (separatorIndex <= 0 || separatorIndex >= normalized.Length - 1)
                return false;

            bucket = normalized[..separatorIndex].Trim();
            path = normalized[(separatorIndex + 1)..].Trim().TrimStart('/');
            return !string.IsNullOrWhiteSpace(bucket) && !string.IsNullOrWhiteSpace(path);
        }

        public Task<byte[]?> DownloadDokumentContentAsync(DocumentInfo document)
        {
            if (document == null)
                return Task.FromResult<byte[]?>(null);

            // Both Drive and Storage documents must be authorized by persisted ID
            // and the current caller session, never by client-supplied paths or signed URLs.
            return DownloadDokumentFromProxyAsync(document.Id);
        }

        private async Task<byte[]?> DownloadDokumentFromProxyAsync(long documentId, string action = "download")
        {
            if (documentId <= 0 || string.IsNullOrWhiteSpace(_supabaseUrl) || string.IsNullOrWhiteSpace(_publishableKey))
                return null;

            var token = await _authService.GetAccessTokenAsync();
            if (string.IsNullOrWhiteSpace(token))
                return null;

            var endpoint = new Uri(new Uri(_supabaseUrl.TrimEnd('/') + "/"), $"functions/v1/{DokumentUploadFunctionName}");
            using var message = new HttpRequestMessage(HttpMethod.Post, endpoint)
            {
                Content = new StringContent(
                    JsonSerializer.Serialize(new { action, document_id = documentId }),
                    Encoding.UTF8,
                    "application/json")
            };
            message.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
            message.Headers.Add("apikey", _publishableKey);

            using var response = await _documentUploadHttpClient.SendAsync(message, HttpCompletionOption.ResponseHeadersRead);
            if (!response.IsSuccessStatusCode)
            {
                var responseBody = await response.Content.ReadAsStringAsync();
                _logger?.LogWarning(
                    "Geschützter Dokument-Download abgelehnt. DokumentId={DokumentId}, Status={StatusCode}, Antwort={Antwort}",
                    documentId,
                    (int)response.StatusCode,
                    responseBody);
                return null;
            }

            return await response.Content.ReadAsByteArrayAsync();
        }

        private static DokumentUploadRequest BuildSignedVertragsdokumentUploadRequest(MitgliedRecord member, string dokumenttyp, byte[] fileContent)
        {
            return new DokumentUploadRequest
            {
                MitgliedId = member.Id,
                Titel = FormularDokumentDateiname.BuildTitel(dokumenttyp, FormularDokumentStatus.Signiert),
                FileName = FormularDokumentDateiname.BuildMitgliedDateiname(member, dokumenttyp, FormularDokumentStatus.Signiert, DateTime.Today),
                MimeType = "application/pdf",
                FileContent = fileContent
            };
        }

        private static string BuildGoogleDriveFileViewUrl(string driveFileId)
            => $"https://drive.google.com/file/d/{Uri.EscapeDataString(driveFileId)}/view";

        private static string BuildGoogleDriveFileDownloadUrl(string driveFileId)
            => $"https://drive.google.com/uc?export=download&id={Uri.EscapeDataString(driveFileId)}";

        private static string BuildExpectedDokumentStoragePrefix(DokumentUploadRequest request)
        {
            if (request.MitgliedId.HasValue && request.MitgliedId.Value > 0)
                return $"KGV-APP/Dokumente/Mitglieder/{request.MitgliedId.Value}/";

            return $"KGV-App/Dokumente/Parzellen/{request.ParzelleId.GetValueOrDefault()}/";
        }

        private static bool IsValidDokumentStorageContract(string? storagePath, string? dateiname, DokumentUploadRequest request)
        {
            var normalizedStoragePath = CleanOptionalText(storagePath)?.Replace('\\', '/').TrimStart('/') ?? string.Empty;
            var normalizedDateiname = CleanOptionalText(dateiname) ?? string.Empty;
            var expectedPrefix = BuildExpectedDokumentStoragePrefix(request);
            if (string.IsNullOrWhiteSpace(normalizedStoragePath)
                || string.IsNullOrWhiteSpace(normalizedDateiname)
                || !normalizedStoragePath.StartsWith(expectedPrefix, StringComparison.Ordinal))
            {
                return false;
            }

            var segments = normalizedStoragePath.Split('/', StringSplitOptions.RemoveEmptyEntries);
            return segments.Length == 5
                && string.Equals(segments[4], normalizedDateiname, StringComparison.Ordinal)
                && Regex.IsMatch(normalizedDateiname, @"^.+_\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}\.[^./\\]+$", RegexOptions.CultureInvariant);
        }

        private async Task<DokumentUploadResult> UploadDokumentToDriveAsync(DokumentUploadRequest request, string normalizedTitle)
        {
            var token = await _authService.GetAccessTokenAsync();
            if (string.IsNullOrWhiteSpace(token))
                return DokumentUploadResult.Fail("Die aktuelle Anmeldung ist abgelaufen. Bitte erneut anmelden.", "UPLOAD_AUTH_TOKEN_MISSING");

            if (string.IsNullOrWhiteSpace(_supabaseUrl) || string.IsNullOrWhiteSpace(_publishableKey))
                return DokumentUploadResult.Fail("Supabase-URL oder Publishable Key ist nicht konfiguriert.", "UPLOAD_CONFIG_MISSING");

            var ownerKind = request.MitgliedId.HasValue && request.MitgliedId.Value > 0 ? "mitglied" : "parzelle";
            var ownerId = request.MitgliedId.HasValue && request.MitgliedId.Value > 0
                ? request.MitgliedId.Value
                : request.ParzelleId.GetValueOrDefault();

            var endpoint = new Uri(new Uri(_supabaseUrl.TrimEnd('/') + "/"), $"functions/v1/{DokumentUploadFunctionName}");

            try
            {
                using var multipart = new MultipartFormDataContent();
                var fileName = string.IsNullOrWhiteSpace(request.FileName) ? "dokument.bin" : request.FileName.Trim();
                var contentType = string.IsNullOrWhiteSpace(request.MimeType) ? "application/octet-stream" : request.MimeType.Trim();
                var fileContent = new ByteArrayContent(request.FileContent);
                fileContent.Headers.ContentType = MediaTypeHeaderValue.Parse(contentType);

                multipart.Add(fileContent, "file", fileName);
                multipart.Add(new StringContent(ownerKind), "owner_kind");
                multipart.Add(new StringContent(ownerId.ToString()), "owner_id");
                multipart.Add(new StringContent(normalizedTitle), "titel");
                if (request.HistoricalContractType != null)
                {
                    multipart.Add(new StringContent(request.HistoricalContractType), "historical_contract_type");
                    multipart.Add(new StringContent(request.HistoricalOperationId!.Value.ToString()), "operation_id");
                }

                using var message = new HttpRequestMessage(HttpMethod.Post, endpoint)
                {
                    Content = multipart
                };
                message.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
                message.Headers.Add("apikey", _publishableKey);

                using var response = await _documentUploadHttpClient.SendAsync(message, HttpCompletionOption.ResponseHeadersRead);
                var rawBody = await response.Content.ReadAsStringAsync();
                var uploadResponse = DeserializeDokumentUploadResponse(rawBody);

                if (!response.IsSuccessStatusCode)
                {
                    _logger?.LogWarning(
                        "UploadDokumentToDriveAsync failed. StatusCode={StatusCode} DiagnosticCode={DiagnosticCode} RequestId={RequestId}",
                        (int)response.StatusCode,
                        uploadResponse?.ErrorCode,
                        uploadResponse?.RequestId);

                    return DokumentUploadResult.Fail(
                        uploadResponse?.Message ?? "Dokument-Upload wurde vom Server abgelehnt.",
                        uploadResponse?.ErrorCode ?? $"UPLOAD_HTTP_{(int)response.StatusCode}",
                        uploadResponse?.RequestId);
                }

                if (uploadResponse == null
                    || uploadResponse.DocumentId is not > 0
                    || string.IsNullOrWhiteSpace(uploadResponse.DriveFileId)
                    || string.IsNullOrWhiteSpace(uploadResponse.StoragePath)
                    || string.IsNullOrWhiteSpace(uploadResponse.Dateiname))
                {
                    _logger?.LogWarning("UploadDokumentToDriveAsync returned incomplete payload. RawBodyLength={RawBodyLength}", rawBody?.Length ?? 0);
                    return DokumentUploadResult.Fail("Dokument-Upload lieferte keine vollständigen Metadaten zurück.", "UPLOAD_RESPONSE_INVALID", uploadResponse?.RequestId);
                }

                if (!IsValidDokumentStorageContract(uploadResponse.StoragePath, uploadResponse.Dateiname, request))
                {
                    _logger?.LogWarning(
                        "UploadDokumentToDriveAsync returned unexpected storage contract. StoragePath={StoragePath} Dateiname={Dateiname}",
                        uploadResponse.StoragePath,
                        uploadResponse.Dateiname);
                    return DokumentUploadResult.Fail("Dokument-Upload lieferte einen ungültigen Pfadvertrag zurück.", "UPLOAD_RESPONSE_PATH_INVALID", uploadResponse.RequestId);
                }

                return DokumentUploadResult.Ok(
                    new DocumentInfo
                    {
                        Id = uploadResponse.DocumentId.Value,
                        Title = normalizedTitle,
                        Name = normalizedTitle,
                        StoragePath = uploadResponse.StoragePath.Trim(),
                        Dateiname = uploadResponse.Dateiname.Trim(),
                        MimeType = CleanOptionalText(uploadResponse.MimeType) ?? contentType,
                        Size = uploadResponse.SizeBytes,
                        DriveFileId = uploadResponse.DriveFileId.Trim()
                    },
                    uploadResponse.RequestId);
            }
            catch (Exception ex)
            {
                _logger?.LogError(ex, "UploadDokumentToDriveAsync transport failure.");
                return DokumentUploadResult.Fail("Dokument-Upload ist aktuell nicht erreichbar.", "UPLOAD_SEND_FAIL");
            }
        }

        private Guid? ResolveCurrentAuthUserId()
        {
            var userContext = _currentUserContextAccessor?.Invoke();
            if (userContext != null && userContext.UserId != Guid.Empty)
                return userContext.UserId;

            return Guid.TryParse(_authService.CurrentUserId, out var authUserId)
                ? authUserId
                : null;
        }

        private async Task<DocumentInfo?> ReloadInsertedDokumentAsync(Client client, DokumentInsertRecord insertRecord)
        {
            var response = await client.From<DokumentRecord>().Get();
            var models = response?.Models;
            if (models == null)
                return null;

            return models
                .Where(x => !insertRecord.MitgliedId.HasValue || x.MitgliedId == insertRecord.MitgliedId.Value)
                .Where(x => !insertRecord.ParzelleId.HasValue || x.ParzelleId == insertRecord.ParzelleId.Value)
                .Where(x => IsSameDokumentForReload(x, insertRecord))
                .OrderByDescending(x => x.Id)
                .Select(MapDocumentInfo)
                .FirstOrDefault();
        }

        private async Task<DokumentRecord?> LoadDokumentRecordByIdAsync(Client client, long dokumentId)
        {
            var response = await client
                .From<DokumentRecord>()
                .Where(x => x.Id == dokumentId)
                .Get();

            return response?.Models?.FirstOrDefault();
        }

        private static bool IsSameDokumentForReload(DokumentRecord existing, DokumentInsertRecord candidate)
        {
            return existing.MitgliedId == candidate.MitgliedId
                && existing.ParzelleId == candidate.ParzelleId
                && string.Equals(CleanOptionalText(existing.StoragePath), CleanOptionalText(candidate.StoragePath), StringComparison.CurrentCulture)
                && string.Equals(CleanOptionalText(existing.Titel), CleanOptionalText(candidate.Titel), StringComparison.CurrentCulture)
                && string.Equals(CleanOptionalText(existing.Dateiname), CleanOptionalText(candidate.Dateiname), StringComparison.CurrentCulture)
                && string.Equals(CleanOptionalText(existing.MimeType), CleanOptionalText(candidate.MimeType), StringComparison.CurrentCulture)
                && existing.SizeBytes == candidate.SizeBytes
                && string.Equals(CleanOptionalText(existing.DriveFileId), CleanOptionalText(candidate.DriveFileId), StringComparison.CurrentCulture)
                && existing.CreatedBy == candidate.CreatedBy;
        }

        private static DokumentUploadFunctionResponse? DeserializeDokumentUploadResponse(string? rawBody)
        {
            if (string.IsNullOrWhiteSpace(rawBody))
                return null;

            try
            {
                return JsonSerializer.Deserialize<DokumentUploadFunctionResponse>(rawBody);
            }
            catch
            {
                return null;
            }
        }

        private static HistorischeVertragsnummerResponse? DeserializeHistorischeVertragsnummerResponse(string? rawBody)
        {
            if (string.IsNullOrWhiteSpace(rawBody)) return null;
            try { return JsonSerializer.Deserialize<HistorischeVertragsnummerResponse>(rawBody); }
            catch { return null; }
        }

        private static MitgliedRegelwerkeVersandFunctionResponse? DeserializeMitgliedRegelwerkeVersandResponse(string? rawBody)
        {
            if (string.IsNullOrWhiteSpace(rawBody))
                return null;

            try
            {
                return JsonSerializer.Deserialize<MitgliedRegelwerkeVersandFunctionResponse>(rawBody);
            }
            catch
            {
                return null;
            }
        }

        private sealed class MitgliedRegelwerkeVersandFunctionResponse
        {
            [JsonPropertyName("success")]
            public bool Success { get; set; }

            [JsonPropertyName("message")]
            public string? Message { get; set; }

            [JsonPropertyName("diagnostic_code")]
            public string? DiagnosticCode { get; set; }

            [JsonPropertyName("versandt_am")]
            public DateTime? VersandtAm { get; set; }
        }

        private sealed class DokumentUploadFunctionResponse
        {
            [JsonPropertyName("success")]
            public bool Success { get; set; }

            [JsonPropertyName("message")]
            public string? Message { get; set; }

            [JsonPropertyName("request_id")]
            public string? RequestId { get; set; }

            [JsonPropertyName("error_code")]
            public string? ErrorCode { get; set; }

            [JsonPropertyName("drive_file_id")]
            public string? DriveFileId { get; set; }

            [JsonPropertyName("document_id")]
            public long? DocumentId { get; set; }

            [JsonPropertyName("fileId")]
            public string? DriveFileIdAlias
            {
                get => DriveFileId;
                set => DriveFileId ??= value;
            }

            [JsonPropertyName("storage_path")]
            public string? StoragePath { get; set; }

            [JsonPropertyName("relativePath")]
            public string? StoragePathAlias
            {
                get => StoragePath;
                set => StoragePath ??= value;
            }

            [JsonPropertyName("dateiname")]
            public string? Dateiname { get; set; }

            [JsonPropertyName("fileName")]
            public string? DateinameAlias
            {
                get => Dateiname;
                set => Dateiname ??= value;
            }

            [JsonPropertyName("mime_type")]
            public string? MimeType { get; set; }

            [JsonPropertyName("mimeType")]
            public string? MimeTypeAlias
            {
                get => MimeType;
                set => MimeType ??= value;
            }

            [JsonPropertyName("size_bytes")]
            public long? SizeBytes { get; set; }

            [JsonPropertyName("sizeBytes")]
            public long? SizeBytesAlias
            {
                get => SizeBytes;
                set => SizeBytes ??= value;
            }
        }

        private sealed class HistorischeVertragsnummerResponse
        {
            [JsonPropertyName("nummer")] public int? Nummer { get; set; }
            [JsonPropertyName("titel")] public string? Titel { get; set; }
            [JsonPropertyName("pdf_gestempelt")] public bool PdfGestempelt { get; set; }
            [JsonPropertyName("message")] public string? Message { get; set; }
        }

        private static string? FirstNonEmpty(params string?[] values)
        {
            foreach (var value in values)
            {
                if (!string.IsNullOrWhiteSpace(value))
                    return value.Trim();
            }

            return null;
        }

        private async Task<ParzelleRecord?> GetParzelleByIdInternalAsync(Client client, int parzelleId)
        {
            var response = await client
                .From<ParzelleRecord>()
                .Where(x => x.Id == parzelleId)
                .Get();

            return response?.Models?.FirstOrDefault();
        }

        private async Task<RfidAssignmentCheckResult> CheckParzelleRfidAssignmentInternalAsync(Client client, int parzelleId, string medium, string uid)
        {
            var normalizedMedium = NormalizeRfidMedium(medium);
            if (parzelleId <= 0)
            {
                return new RfidAssignmentCheckResult
                {
                    IsValid = false,
                    Message = "Bitte zuerst eine Parzelle auswählen."
                };
            }

            if (normalizedMedium == null)
            {
                return new RfidAssignmentCheckResult
                {
                    IsValid = false,
                    Message = "Bitte ein gültiges Medium auswählen."
                };
            }

            var normalizedUid = NormalizeRfidTagUid(uid);
            if (normalizedUid == null)
            {
                return new RfidAssignmentCheckResult
                {
                    IsValid = false,
                    Message = "Bitte eine RFID-UID eingeben.",
                    NormalizedUid = string.Empty
                };
            }

            var parzelle = await GetParzelleByIdInternalAsync(client, parzelleId);
            if (parzelle == null)
            {
                return new RfidAssignmentCheckResult
                {
                    IsValid = false,
                    Message = "Die gewählte Parzelle konnte nicht geladen werden.",
                    NormalizedUid = normalizedUid
                };
            }

            var availableMediums = await GetAvailableRfidMediumOptionsInternalAsync(parzelle);
            if (availableMediums.All(x => !string.Equals(x.Key, normalizedMedium, StringComparison.OrdinalIgnoreCase)))
            {
                return new RfidAssignmentCheckResult
                {
                    IsValid = false,
                    Message = "Das gewählte Medium ist für diese Parzelle aktuell nicht auswählbar.",
                    NormalizedUid = normalizedUid
                };
            }

            var currentTargetRfid = normalizedMedium == "strom"
                ? NormalizeRfidTagUid(parzelle.RfidStrom)
                : NormalizeRfidTagUid(parzelle.RfidWasser);

            var scanContextResponse = await client.From<RfidScanContextRecord>().Get();
            var scanContexts = scanContextResponse?.Models ?? new List<RfidScanContextRecord>();

            var conflictingAssignment = scanContexts
                .FirstOrDefault(x => NormalizeRfidTagUid(x.RfidTagUid) == normalizedUid
                    && (x.ParzelleId != parzelleId || !string.Equals(NormalizeRfidMedium(x.Medium), normalizedMedium, StringComparison.OrdinalIgnoreCase)));

            if (conflictingAssignment != null)
            {
                return new RfidAssignmentCheckResult
                {
                    IsValid = false,
                    Message = $"Die UID {normalizedUid} ist bereits bei {conflictingAssignment.ParzelleDisplayName} für {MediumDisplayName(conflictingAssignment.Medium)} hinterlegt.",
                    NormalizedUid = normalizedUid,
                    ConflictParzelleId = conflictingAssignment.ParzelleId,
                    ConflictGartenNr = conflictingAssignment.GartenNr ?? string.Empty,
                    ConflictAnlage = conflictingAssignment.Anlage ?? string.Empty,
                    ConflictMedium = NormalizeRfidMedium(conflictingAssignment.Medium) ?? string.Empty
                };
            }

            if (string.Equals(currentTargetRfid, normalizedUid, StringComparison.OrdinalIgnoreCase))
            {
                return new RfidAssignmentCheckResult
                {
                    IsValid = true,
                    AlreadyAssignedToTarget = true,
                    Message = $"Die UID {normalizedUid} ist für {MediumDisplayName(normalizedMedium)} bei {parzelle.DisplayName} bereits hinterlegt.",
                    NormalizedUid = normalizedUid,
                    CurrentTargetRfid = currentTargetRfid ?? string.Empty
                };
            }

            if (!string.IsNullOrWhiteSpace(currentTargetRfid))
            {
                return new RfidAssignmentCheckResult
                {
                    IsValid = true,
                    RequiresOverwriteConfirmation = true,
                    Message = $"Für {MediumDisplayName(normalizedMedium)} ist bei {parzelle.DisplayName} bereits die RFID {currentTargetRfid} hinterlegt. Bitte das Überschreiben ausdrücklich bestätigen.",
                    NormalizedUid = normalizedUid,
                    CurrentTargetRfid = currentTargetRfid ?? string.Empty
                };
            }

            return new RfidAssignmentCheckResult
            {
                IsValid = true,
                Message = $"Prüfung erfolgreich. Die UID {normalizedUid} kann für {MediumDisplayName(normalizedMedium)} bei {parzelle.DisplayName} gespeichert werden.",
                NormalizedUid = normalizedUid,
                CurrentTargetRfid = string.Empty
            };
        }

        private async Task<List<RfidMediumOption>> GetAvailableRfidMediumOptionsInternalAsync(ParzelleRecord parzelle)
        {
            var options = new List<RfidMediumOption>();
            if (parzelle == null || parzelle.Id <= 0)
                return options;

            var today = DateTime.Today;
            var hasStromContext = parzelle.HatStrom
                || !string.IsNullOrWhiteSpace(NormalizeRfidTagUid(parzelle.RfidStrom))
                || await GetActiveStromzaehlerAsync(parzelle.Id, today) != null;

            var hasWasserContext = parzelle.HatWasser
                || !string.IsNullOrWhiteSpace(NormalizeRfidTagUid(parzelle.RfidWasser))
                || await GetActiveWasserzaehlerAsync(parzelle.Id, today) != null;

            if (hasStromContext)
                options.Add(new RfidMediumOption("strom", "Strom"));

            if (hasWasserContext)
                options.Add(new RfidMediumOption("wasser", "Wasser"));

            if (options.Count == 0)
            {
                options.Add(new RfidMediumOption("strom", "Strom"));
                options.Add(new RfidMediumOption("wasser", "Wasser"));
            }

            return options;
        }

        private static string? NormalizeRfidTagUid(string? uid)
        {
            if (string.IsNullOrWhiteSpace(uid))
                return null;

            return uid.Trim().ToUpperInvariant();
        }

        private static string? NormalizeRfidMedium(string? medium)
        {
            if (string.IsNullOrWhiteSpace(medium))
                return null;

            var normalized = medium.Trim().ToLowerInvariant();
            return normalized is "strom" or "wasser" ? normalized : null;
        }

        private static string MediumDisplayName(string? medium)
        {
            return NormalizeRfidMedium(medium) == "wasser" ? "Wasser" : "Strom";
        }

        private InvalidOperationException CreateUnavailableException()
        {
            return new InvalidOperationException("SupabaseService ist aktuell nicht initialisiert.");
        }
    }
}
