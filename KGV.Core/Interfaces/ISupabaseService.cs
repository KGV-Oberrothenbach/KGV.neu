// File: Core/Interfaces/ISupabaseService.cs
using Supabase;
using KGV.Core.Models;
using KGV.Core.Security;
using System;
using System.Collections.Generic;
using System.Threading.Tasks;

namespace KGV.Core.Interfaces
{
    public interface ISupabaseService : IFinalDocumentLoader
    {
        Client Client { get; }
        Task InitializeAsync();

        Task<List<string>> GetSeasonsAsync();
        Task<List<MitgliedRecord>> GetMitgliederAsync();
        Task<List<MitgliedRecord>> GetMitgliederForSearchAsync();
        Task<ImpressumInfo> GetImpressumInfoAsync();
        Task<List<VereinsfunktionRecord>> GetVereinsfunktionenAsync();
        Task<List<VereinsfunktionBesetzungRecord>> GetVereinsfunktionBesetzungenAsync();
        Task<List<VereinsfunktionVertretungRecord>> GetVereinsfunktionVertretungenAsync();
        Task<List<VereinsfunktionVerwendungRecord>> GetVereinsfunktionVerwendungenAsync();
        Task<VereinsfunktionRecord?> SaveVereinsfunktionAsync(VereinsfunktionRecord record);
        Task<VereinsfunktionBesetzungRecord?> SaveVereinsfunktionBesetzungAsync(VereinsfunktionBesetzungRecord record);
        Task<VereinsfunktionVertretungRecord?> SaveVereinsfunktionVertretungAsync(VereinsfunktionVertretungRecord record);
        Task<VereinsfunktionVerwendungRecord?> SaveVereinsfunktionVerwendungAsync(VereinsfunktionVerwendungRecord record);
        Task<bool> DeleteVereinsfunktionVerwendungAsync(long id);

        // ✅ Vollständige Stammdaten
        Task<MitgliedRecord?> GetMitgliedByIdAsync(int mitgliedId);
        Task<MitgliedRecord?> CreateMitgliedAsync(MemberDTO dto);
        /// <summary>
        /// Veraltet: der frühere Edge-Endpunkt existiert nicht mehr. Für
        /// Vereinsunterlagen ist SendMitgliedVereinsunterlagenDigitalAsync zu verwenden.
        /// </summary>
        [Obsolete("Der frühere Versand-Endpunkt wurde stillgelegt; SendMitgliedVereinsunterlagenDigitalAsync verwenden.")]
        Task<MitgliedRegelwerkeVersandResult> SendMitgliedRegelwerkeAsync(int mitgliedId);
        Task<bool> UpdateMitgliedAsync(MemberDTO dto, string userId);
        Task<MembershipEndResult> EndMembershipAsync(int mainMemberId, MembershipEndDecision? secondaryDecision, string reason);

        Task<ParzelleRecord?> GetParzelleByNumberAsync(string gartenNr);
        Task<List<ParzelleRecord>> GetAllParzellenAsync();
        Task<ParzelleDetailDTO?> GetParzelleDetailAsync(int parzelleId);
        Task<bool> UpdateParzelleStammdatenAsync(ParzelleRecord record);
        Task<List<RfidMediumOption>> GetAvailableRfidMediumOptionsForParzelleAsync(int parzelleId);
        Task<RfidAssignmentCheckResult> CheckParzelleRfidAssignmentAsync(int parzelleId, string medium, string uid);
        Task<RfidAssignmentResult> AssignParzelleRfidAsync(int parzelleId, string medium, string uid, bool overwriteExisting = false);
        Task<List<ZaehlerEichstatusRecord>> GetZaehlerEichstatusAsync();
        Task<RfidScanContextResult> ResolveRfidScanContextAsync(string uid);

        Task<ParzellenBelegungRecord?> GetCurrentBelegungForParzelleAsync(int parzelleId);
        Task<ParzellenProtokollSaveResult> CreateParzellenProtokollAsync(ParzellenProtokollCreateRequest request);
        Task<bool> CompleteParzellenProtokollAsync(long protokollId, long dokumentId);

        // ✅ Belegungen für Parzellen-Zuweisung
        Task<List<ParzellenBelegungRecord>> GetBelegungenForMitgliedAsync(int mitgliedId);
        Task<List<ParzellenBelegungRecord>> GetAllParzellenBelegungenAsync();
        Task<bool> AssignParzelleToMitgliedAsync(int mitgliedId, int parzelleId, DateTime startDatum);
        Task<bool> EndParzellenBelegungAsync(int belegungId, DateTime bisDatum, string? beendigungsgrund = null);

        Task<List<ZaehlerAblesungDTO>> GetStromAblesungenAsync(int parzelleId);
        Task<List<ZaehlerAblesungDTO>> GetWasserAblesungenAsync(int parzelleId);

        Task<StromzaehlerRecord?> GetActiveStromzaehlerAsync(int parzelleId, DateTime onDate);
        Task<WasserzaehlerRecord?> GetActiveWasserzaehlerAsync(int parzelleId, DateTime onDate);
        Task<List<ActiveMeterCandidate>> GetActiveMeterCandidatesAsync(int parzelleId, string medium, DateTime onDate);
        Task<List<SelectableActiveMeter>> GetSelectableActiveMetersAsync(SelectableActiveMeterQuery query);
        Task<List<HauptzaehlerMessstelleRecord>> GetHauptzaehlerMessstellenAsync();
        Task<HauptzaehlerMessstelleRecord?> GetHauptzaehlerMessstelleByRfidAsync(string rfidTagUid);
        Task<SelectableActiveMeter?> GetActiveHauptzaehlerForMessstelleAsync(string medium, string anlagenbereich, DateTime onDate);

        Task<bool> AddStromzaehlerAsync(StromzaehlerInsertRecord request);
        Task<bool> AddWasserzaehlerAsync(WasserzaehlerInsertRecord request);

        Task<ZaehlerInsertResult> TryAddStromzaehlerAsync(StromzaehlerInsertRecord request);
        Task<ZaehlerInsertResult> TryAddWasserzaehlerAsync(WasserzaehlerInsertRecord request);

        Task<bool> SetStromzaehlerAusgebautAmAsync(long stromzaehlerId, DateTime ausgebautAm);
        Task<bool> SetWasserzaehlerAusgebautAmAsync(long wasserzaehlerId, DateTime ausgebautAm);
        Task<bool> SetZaehlerDefektAsync(long zaehlerId, bool defekt);
        Task<bool> ExecuteMeterChangeAsync(MeterChangeExecutionRequest request);
        Task<bool> SubmitOwnMeterChangeRequestAsync(MeterChangeExecutionRequest request);
        Task<List<MeterChangeRequestRecord>> GetOpenMeterChangeRequestsAsync();
        Task<bool> CorrectMeterChangeRequestAsync(MeterChangeRequestRecord request, string? comment);
        Task<bool> ReviewMeterChangeRequestAsync(long requestId, string action, string? comment);

        Task<bool> AddAblesungAsync(AblesungInsertRecord request);
        Task<bool> CaptureMeterReadingAsync(AblesungInsertRecord request, bool ownSubmission);
        Task<long?> CaptureMeterReadingWithIdAsync(AblesungInsertRecord request, bool ownSubmission);
        Task<bool> UpdateAblesungAsync(long ablesungId, DateTime ablesedatum, decimal stand, string? fotoPfad);
        Task<List<AblesungReviewItem>> GetOffeneAblesungenZurFreigabeAsync();
        Task<bool> UpdateAblesungPruefstatusAsync(long ablesungId, string pruefstatus, string? pruefkommentar, int? geprueftVon, DateTime? geprueftAm = null);
        Task<bool> CorrectAblesungImPruefprozessAsync(long ablesungId, DateTime ablesedatum, decimal stand, string korrekturkommentar, int geprueftVon, DateTime? geprueftAm = null);
        Task<bool> RemoveAblesungImPruefprozessAsync(long ablesungId, string begruendung, int geprueftVon, DateTime? geprueftAm = null);
        Task<bool> GetAllowUserMeterReadingSubmissionsAsync();
        Task<bool> SetAllowUserMeterReadingSubmissionsAsync(bool allowed);
        Task<bool> GetMeterReadingPhotoRequiredAsync();
        Task<UserPermissionSettings?> GetUserPermissionSettingsAsync(int mitgliedId);
        Task<bool> SetAppUserRoleAsync(int mitgliedId, string role);
        Task<bool> SetUserPermissionSettingsAsync(int mitgliedId, string role, long grantedPermissions, long revokedPermissions);

        // =========================
        // Nebenmitglied
        // =========================
        Task<MitgliedRecord?> GetNebenmitgliedByHauptmitgliedIdAsync(int hauptmitgliedId);
        Task<MitgliedRecord?> CreateNebenmitgliedAsync(NebenmitgliedCreateDTO request);
        Task<MitgliedRecord?> PromoteNebenmitgliedToHauptmitgliedAsync(int mitgliedId);
        Task<MitgliedGesetzlicherVertreterRecord?> GetAktivenGesetzlichenVertreterAsync(int minderjaehrigesMitgliedId, DateTime? stichtag = null);
        Task<MitgliedGesetzlicherVertreterRecord?> SaveGesetzlichenVertreterAsync(GesetzlicherVertreterSaveRequest request);
        Task<GesetzlicherVertreterAufloesung> ResolveGesetzlicherVertreterAsync(int mitgliedId, DateTime? stichtag = null);
        Task<VereinskonfigurationRecord?> GetAktiveVereinskonfigurationAsync();
        Task<VereinskonfigurationRecord?> SaveAktiveVereinskonfigurationAsync(VereinskonfigurationRecord vereinskonfiguration);

        // =========================
        // Arbeitsstunden
        // =========================
        Task<List<SaisonRecord>> GetSaisonRecordsAsync();
        Task<List<VereinsdokumentTypRecord>> GetVereinsdokumentTypenAsync();
        Task<List<VereinsdokumentFassungRecord>> GetVereinsdokumentFassungenAsync(string dokumenttypCode);
        Task<VereinsdokumentFassungRecord?> GetGueltigeVereinsdokumentFassungAsync(string dokumenttypCode, DateOnly stichtag);
        Task<VereinsdokumentFassungRecord> CreateVereinsdokumentFassungAsync(VereinsdokumentFassungCreateRequest request);
        Task<MitgliedVereinsdokumentStatus> GetMitgliedVereinsdokumentStatusAsync(long mitgliedId, DateOnly stichtag);
        Task<List<MitgliedVereinsdokumentBereitstellungHistorieRecord>> GetMitgliedVereinsdokumentBereitstellungHistorieAsync(long mitgliedId);
        Task<MitgliedVereinsunterlagenBereitstellungResult> SendMitgliedVereinsunterlagenDigitalAsync(long mitgliedId, IReadOnlyList<long> vereinsdokumentFassungIds);
        Task<List<MitgliedVereinsdokumentBereitstellungHistorieRecord>> RecordMitgliedVereinsunterlagenPapierAsync(MitgliedVereinsunterlagenBereitstellungRequest request);
        Task<SaisonRecord?> SaveSaisonAsync(SaisonRecord saison);
        Task<JahresabschlussRecord?> GetJahresabschlussBySaisonAsync(int saisonId);
        Task<JahresabschlussRecord?> SaveJahresabschlussAsync(JahresabschlussRecord jahresabschluss);
        Task<List<JahresabschlussPositionRecord>> GetJahresabschlussPositionenAsync(long jahresabschlussId);
        Task<bool> ReplaceJahresabschlussPositionenAsync(long jahresabschlussId, IReadOnlyList<JahresabschlussPositionRecord> positionen);
        Task<JahresabschlussRecord?> FinalizeJahresabschlussAsync(long jahresabschlussId, long abgeschlossenVon);
        Task<List<JahresabschlussRechnungRecord>> GetJahresabschlussRechnungenAsync(int saisonId);
        Task<List<JahresabschlussRechnungZuordnungRecord>> GetJahresabschlussRechnungZuordnungenAsync(long rechnungId);
        Task<List<KostenartRecord>> GetKostenartenAsync(bool includeInactive = false);
        Task<List<UmlageartRecord>> GetUmlageartenAsync(bool includeInactive = false);
        Task<KostenartRecord?> SaveKostenartAsync(KostenartRecord kostenart);
        Task<UmlageartRecord?> SaveUmlageartAsync(UmlageartRecord umlageart);
        Task<JahresabschlussRechnungRecord?> SaveJahresabschlussRechnungAsync(JahresabschlussRechnungRecord rechnung);
        Task<JahresabschlussRechnungZuordnungRecord?> SaveJahresabschlussRechnungZuordnungAsync(JahresabschlussRechnungZuordnungRecord zuordnung);
        Task<bool> DeleteJahresabschlussRechnungZuordnungAsync(long zuordnungId);
        Task<MitgliedRecord?> GetMitgliedByAuthUserIdAsync(Guid authUserId);
        Task<MitgliedRecord?> GetMitgliedByAuthUserIdAsync(string authUserId);

        Task<bool> UpdateOwnContactAsync(int mitgliedId, string? telefon, string? handy, string? adresse, string? plz, string? ort);
        Task<bool> UpdateOwnContactAsync(int mitgliedId, string? telefon, string? handy, string? adresse, string? plz, string? ort, string? email, DateTime? geburtsdatum, DateTime? mitgliedSeit, bool whatsappEinwilligung);
        Task<List<ArbeitsstundeDTO>> GetArbeitsstundenAsync(params int[] mitgliedIds);
        Task<List<ArbeitsstundeDTO>> GetOffeneArbeitsstundenZurFreigabeAsync();
        Task<List<ArbeitsstundenPruefverlaufItem>> GetArbeitsstundenPruefverlaufAsync(int arbeitsstundeId);
        Task<bool> AddArbeitsstundeAsync(ArbeitsstundeInsertRecord request);
        Task<bool> UpdateArbeitsstundeAsync(ArbeitsstundeRecord record);
        Task<bool> SaveDutyDecisionAsync(int id, int year, string action, string date, string reason, decimal? sollstunden = null);
        Task<bool> ReviewArbeitsstundeAsync(int arbeitsstundeId, string aktion, string begruendung, DateTime? datum = null, decimal? stunden = null, string? artDerArbeit = null);
        Task<List<(int MitgliedId, string Vorname, string Nachname, int Count)>> GetUnapprovedArbeitsstundenByMitgliedAsync();
        Task<ArbeitsstundenReviewLockResult> TryAcquireArbeitsstundenReviewLockAsync(string userId, int timeoutMinutes = 10);
        Task<bool> RefreshArbeitsstundenReviewLockAsync(string userId, int timeoutMinutes = 10);
        Task<bool> ReleaseArbeitsstundenReviewLockAsync(string userId, bool force = false);

        Task<bool> TryLockMitgliedAsync(int mitgliedId, string userId, int timeoutMinutes = 10);
        Task<bool> ReleaseLockMitgliedAsync(int mitgliedId, string userId, bool force = false);

        Task<bool> TryLockArbeitsstundeAsync(int arbeitsstundeId, string userId, int timeoutMinutes = 10);
        Task<bool> ReleaseLockArbeitsstundeAsync(int arbeitsstundeId, string userId, bool force = false);

        // =========================
        // Dokumente (Google Drive / Storage-kompatibler Fallback)
        // =========================
        Task<List<DocumentInfo>> GetMitgliedDokumenteAsync(int mitgliedId);
        Task<List<DocumentInfo>> GetParzelleDokumenteAsync(int parzelleId);
        Task<DocumentInfo?> GetDokumentByIdAsync(long dokumentId);
        Task<List<DokumenttypItem>> GetAktiveDokumenttypenAsync();
        Task<List<HistorischePachtbeziehung>> GetPachtbeziehungenForMitgliedAsync(int mitgliedId);
        Task<List<HistoricalContractLookupMember>> GetHistoricalContractMembersAsync();
        Task<List<HistorischePachtbeziehung>> GetHistoricalContractLeaseRelationshipsAsync(int mitgliedId);
        Task<List<HistoricalContractLegacyOccupancy>> GetHistoricalContractLegacyOccupanciesAsync(int mitgliedId);
        Task<List<HistoricalContractDocumentLink>> GetHistoricalContractDocumentsAsync(int mitgliedId);
        Task<LoadedDocument> LoadHistoricalContractDocumentAsync(long documentId);
        Task<List<HistoricalContractHistoryEntry>> GetHistoricalContractHistoryAsync(IReadOnlyList<long> pachtverhaeltnisIds, DateOnly vertragsdatum);
        Task<List<HistorischeWartungsvertragZuordnung>> GetHistorischeWartungsvertragZuordnungenForMitgliedAsync(int mitgliedId);
        Task<HistorischesDokumentRegistrierungResult> RegisterHistorischesDokumentAsync(HistorischesDokumentRegistrierungRequest request);
        Task<HistoricalContractOperationState?> GetHistoricalContractOperationAsync(Guid operationId);
        Task<List<HistoricalContractRegistrationResult>> RegisterHistoricalContractAsync(HistoricalContractRegistrationRequest request);
        Task<HistorischeVertragsnummerResult> ReserveHistorischeVertragsnummerAsync(long dokumentId);
        Task<DokumentNachweisstatus?> GetMitgliedsantragNachweisstatusAsync(int mitgliedId);
        Task<DokumentNachweisstatus?> GetPachtvertragNachweisstatusAsync(long pachtverhaeltnisId);
        Task PreparePachtvertragErsatzAsync(long vorgaengerFassungId, Guid assignedTo);
        Task<DokumentNachweisstatus?> GetWartungsvertragNachweisstatusAsync(long wartungsvertragZuordnungId);
        Task<List<MembershipBoardReviewRecord>> GetMembershipBoardReviewsAsync();
        Task<MembershipBoardReviewDetail?> GetMembershipBoardReviewDetailAsync(long reviewId);
        Task VoteMembershipBoardReviewAsync(long reviewId, string vote, string? noReason);
        Task<bool> CanDecideMembershipBoardReviewAsync();
        Task DecideMembershipBoardReviewAsync(long reviewId, string result, string path, DateOnly? meetingDate, string? reason, DateOnly? admissionDate);
        Task GenerateMembershipDecisionDocumentAsync(long memberId, long processId);
        Task SendMembershipDecisionDocumentAsync(long processId);
        /// <summary>
        /// Prüft, ob für die angegebene Parzelle bereits eine signierte Pachtvertragsfassung vorliegt.
        /// </summary>
        Task<bool> HasSignedPachtvertragAsync(int parzelleId);
        Task<AktivesPachtverhaeltnisStatus> GetAktivesPachtverhaeltnisStatusAsync(int parzelleId);
        /// <summary>
        /// Prüft, ob für das Mitglied ein signierter Mitgliedsantrag vorliegt.
        /// Ein Pachtvertrag darf erst danach erstellt oder signiert werden.
        /// </summary>
        Task<bool> HasSignedMitgliedsantragAsync(int mitgliedId);
        Task<DokumentUploadResult> CreateMitgliedsantragDokumentAsync(int mitgliedId, string status = FormularDokumentStatus.Unsigniert);
        Task<DokumentUploadResult> CreateMitgliedsantragDokumentAsync(MitgliedsantragDokumentRequest request);
        Task<DokumentUploadRequest?> BuildMitgliedsantragPreviewAsync(MitgliedsantragDokumentRequest request);
        Task<DokumentUploadResult> CreateSignedMitgliedsantragDokumentAsync(
            MitgliedsantragDokumentRequest request,
            DigitalSignatureCapture antragSignatureCapture,
            DigitalSignatureCapture datenschutzSignatureCapture,
            DigitalSignatureCapture vereinSignatureCapture,
            DigitalSignatureCapture? zweitePrivateParteiAntragSignatureCapture = null,
            DigitalSignatureCapture? zweitePrivateParteiDatenschutzSignatureCapture = null);
        Task<DokumentUploadResult> CreateMitgliedsvertragDokumentAsync(int mitgliedId, string status = FormularDokumentStatus.Unsigniert);
        Task<DokumentUploadResult> CreatePachtvertragDokumentAsync(int mitgliedId, int parzelleId, DateTime vertragsbeginn, string status = FormularDokumentStatus.Unsigniert);
        Task<DokumentUploadRequest?> BuildPachtvertragPreviewAsync(int mitgliedId, int parzelleId, DateTime vertragsbeginn);
        Task<DokumentUploadRequest?> BuildPachtvertragPreviewAsync(PachtvertragDokumentRequest request);
        Task<DokumentUploadResult> CreatePachtvertragDokumentAsync(PachtvertragDokumentRequest request);
        Task<DokumentUploadResult> CreateSignedPachtvertragDokumentAsync(int mitgliedId, int parzelleId, DateTime vertragsbeginn, DigitalSignatureCapture paechterSignatureCapture, DigitalSignatureCapture vorstandSignatureCapture, DigitalSignatureCapture? paechter2SignatureCapture = null);
        Task<DokumentUploadResult> CreateSignedPachtvertragDokumentAsync(PachtvertragDokumentRequest request, DigitalSignatureCapture paechterSignatureCapture, DigitalSignatureCapture vorstandSignatureCapture, DigitalSignatureCapture? zweiteParteiSignatureCapture = null);
        Task<DokumentUploadResult> CreateSignedVertragsdokumentAsync(int mitgliedId, DocumentInfo sourceDocument, DigitalSignatureCapture signatureCapture);
        Task<DokumentUploadResult> UploadSignedVertragsdokumentAsync(int mitgliedId, DocumentInfo sourceDocument, byte[] fileContent, string originalFileName, string mimeType = "application/pdf");
        Task<DokumentUploadResult> CreateDokumentAsync(DokumentUploadRequest request);
        Task<DokumentDeleteResult> DeleteDokumentAsync(DocumentInfo? document);
        Task<DokumentDeleteResult> ArchiveDokumentAsync(DocumentInfo? document, string? archivePassword, string? reason);
        /// <summary>
        /// Lädt ein Dokument über den geschützten KGV-Drive-Proxy. Die Edge Function
        /// erzwingt dabei dieselben Dokumentrechte wie die Datenbank.
        /// </summary>
        Task<byte[]?> DownloadDokumentContentAsync(DocumentInfo document);
        Task<string?> CreateDokumentSignedUrlAsync(string storagePath, int expiresInSeconds = 3600);
        Task<string?> ResolveDokumentOpenUrlAsync(DocumentInfo? document, int expiresInSeconds = 3600);
        Task<string?> ResolveAblesungFotoOpenUrlAsync(string? fotoPfad, string? fotoDriveFileId, int expiresInSeconds = 3600);
        Task<PflichtstundenUebersichtRecord?> GetPflichtstundenUebersichtForMitgliedAsync(int mitgliedId);
        Task<WartungsvertragRecord?> GetWartungsvertragByIdAsync(long wartungsvertragId);
        Task<int?> GetWartungsvertragFachnummerAsync(long wartungsvertragId);
        Task<List<WartungsvertragOverviewItem>> GetWartungsvertraegeOverviewAsync();
        Task<WartungsvertragDetailItem?> GetWartungsvertragDetailAsync(long wartungsvertragId);
        Task<List<MemberWartungsvertragItem>> GetWartungsvertraegeForMitgliedAsync(int mitgliedId);
        Task<List<WartungsvertragOverviewItem>> GetAssignableWartungsvertraegeForMitgliedAsync(int mitgliedId);
        Task<WartungsvertragRecord?> CreateWartungsvertragAsync(WartungsvertragInsertRecord request);
        Task<bool> UpdateWartungsvertragAsync(WartungsvertragRecord record);
        Task<WartungsvertragAssignmentSaveResult> AssignMitgliederToWartungsvertragAsync(long wartungsvertragId, DateTime gueltigAb, IReadOnlyCollection<int> mitgliedIds);
        Task<WartungsvertragAssignmentSaveResult> AssignWartungsvertraegeToMitgliedAsync(int mitgliedId, DateTime gueltigAb, IReadOnlyCollection<long> wartungsvertragIds);
        Task<bool> EndWartungsvertragZuordnungAsync(long wartungsvertragZuordnungId, DateTime gueltigBis);
        Task<WartungsvertragDokumentWorkflowRecord?> GetWartungsvertragDokumentWorkflowAsync(long wartungsvertragZuordnungId);
        Task<WartungsvertragDokumentWorkflowRecord> EnsureWartungsvertragDokumentWorkflowAsync(long wartungsvertragZuordnungId);
        Task<List<WartungsvertragFortfuehrungDetail>> GetAuslaufendeWartungsvertragZuordnungenAsync();
        Task<WartungsvertragFortfuehrungDetail?> GetWartungsvertragFortfuehrungDetailAsync(long vorgaengerZuordnungId);
        Task<WartungsvertragVerlaengerungResult> VerlaengereWartungsvertragAsync(long vorgaengerZuordnungId, DateTime neuesGueltigBis, DateTime vorstandsbeschlussdatum, string? bemerkung);
        Task<WartungsvertragGrundlegendeAenderungResult> StarteWartungsvertragGrundlegendeAenderungAsync(WartungsvertragGrundlegendeAenderungRequest request);
        Task NichtverlaengerungEntscheidenAsync(long vorgaengerZuordnungId, string initiator, DateTime entscheidungsdatum, DateTime? vorstandsbeschlussdatum, string? begruendung);
        Task NichtverlaengerungZuruecknehmenAsync(long folgeentscheidungId, string? ruecknahmebegruendung);
        Task DokumenterzeugungWartungsvertragVerlaengerungWiederholenAsync(long hauptmitgliedId, long kommunikationsvorgangId);

        Task<HomeOverviewDTO> GetHomeOverviewAsync(KGV.Core.Security.UserRole role, int? mitgliedId);

        // =========================
        // Export definitions & execution
        // =========================
        Task<List<AppExportDefinitionRecord>> GetExportDefinitionsAsync();
        Task<List<AppExportFilterDefinitionRecord>> GetExportFilterDefinitionsAsync(string exportKey);
        Task<List<AppExportColumnDefinitionRecord>> GetExportColumnDefinitionsAsync(string exportKey);
        Task<List<System.Collections.Generic.Dictionary<string, string>>> RunExportRpcAsync(string rpcName, object? parameters = null);
        Task<List<System.Collections.Generic.Dictionary<string, string>>> RunProtectedExportRpcAsync(string sourceName, object? parameters = null);
        /// <summary>
        /// Erzeugt einen zentralen PDF-Export über die geschützte Supabase Edge Function.
        /// Der Client übergibt Export-Schlüssel, Format, Filterwerte, Spalten und Orientierung; die Daten- und
        /// PDF-Aufbereitung findet serverseitig statt.
        /// </summary>
        Task<CentralExportPdfResult> GenerateExportPdfAsync(CentralExportRequest request);
        Task<List<HomeWorkAssignmentItem>> GetStartseiteArbeitseinsaetzeAsync();
        Task<HomeWorkAssignmentItem?> GetStartseiteArbeitseinsatzByIdAsync(int arbeitseinsatzId);
        Task<List<WorkAssignmentParticipantItem>> GetArbeitseinsatzParticipantsAsync(int arbeitseinsatzId);
        Task<List<WorkAssignmentManagementParticipantItem>> GetArbeitseinsatzManagementParticipantsAsync(int arbeitseinsatzId);
        Task<WorkAssignmentRegistrationResult> SignUpForArbeitseinsatzAsync(int arbeitseinsatzId, int mitgliedId);
        Task<WorkAssignmentRegistrationResult> SignOffFromArbeitseinsatzAsync(int arbeitseinsatzId, int mitgliedId);
        Task<WorkAssignmentRegistrationResult> ManageArbeitseinsatzParticipantAsync(int arbeitseinsatzId, int mitgliedId, string action);
        Task<ArbeitseinsatzAnmeldungRecord?> GetOwnArbeitseinsatzRegistrationAsync(int arbeitseinsatzId, int mitgliedId);
        Task<ArbeitseinsatzRecord?> GetArbeitseinsatzForMemberAsync(int arbeitseinsatzId);
        Task<WorkAssignmentWorkHourResult> SubmitArbeitseinsatzWorkHoursAsync(long registrationId, decimal hours, string? workType);
        Task<WorkAssignmentWorkHourResult> ConfirmArbeitseinsatzWorkHoursAsync(long registrationId, decimal hours, string? workType);
        Task<ArbeitsstundeRecord?> GetLinkedArbeitseinsatzWorkHourAsync(long registrationId);
        Task<List<HomeAppointmentItem>> GetStartseiteTermineAsync();
        Task<List<HomeAnnouncementItem>> GetStartseiteBekanntmachungenAsync();

        // RFID
        Task<List<RfidScanContextRecord>> GetRfidScanContextRecordsAsync();
        Task<List<ArbeitseinsatzRecord>> GetArbeitseinsaetzeVerwaltungAsync();
        Task<BrowserEditLockResult> AcquireBrowserEditLockAsync(string entityType, long entityId, Guid clientInstanceId, int timeoutSeconds = 600);
        Task ReleaseBrowserEditLockAsync(string entityType, long entityId, Guid clientInstanceId);
        Task ReleaseAllBrowserEditLocksAsync(Guid clientInstanceId);
        Task<ArbeitseinsatzRecord?> CreateArbeitseinsatzAsync(ArbeitseinsatzInsertRecord request);
        Task<bool> UpdateArbeitseinsatzAsync(ArbeitseinsatzRecord record);
        Task<bool> DeleteArbeitseinsatzAsync(long id);
        Task<List<TerminRecord>> GetTermineVerwaltungAsync();
        Task<TerminRecord?> CreateTerminAsync(TerminInsertRecord request);
        Task<bool> UpdateTerminAsync(TerminRecord record);
        Task<bool> DeleteTerminAsync(long id);
        Task<List<BekanntmachungRecord>> GetBekanntmachungenVerwaltungAsync();
        Task<BekanntmachungRecord?> CreateBekanntmachungAsync(BekanntmachungInsertRecord request);
        Task<bool> UpdateBekanntmachungAsync(BekanntmachungRecord record);
        Task<bool> DeleteBekanntmachungAsync(long id);
    }
}
