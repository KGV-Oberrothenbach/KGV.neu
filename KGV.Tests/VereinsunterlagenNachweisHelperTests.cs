using Newtonsoft.Json;
using KGV.Core.Models;
using KGV.Core.Services;

namespace KGV.Tests;

public sealed class VereinsunterlagenNachweisHelperTests
{
    [Fact]
    public void Required_sets_are_contract_specific()
    {
        Assert.Equal(new[] { "satzung" }, VereinsunterlagenNachweisHelper.RequiredFor(PreparedContractConstants.MembershipApplication));
        Assert.Equal(new[] { "kleingartenordnung", "beitragsordnung", "arbeitsordnung" }, VereinsunterlagenNachweisHelper.RequiredFor(PreparedContractConstants.LeaseContract));
    }

    [Fact]
    public void Paper_without_version_is_valid_but_digital_requires_frozen_version()
    {
        var paper = new VereinsunterlagenNachweisSnapshotItem { Dokumenttyp = "satzung", Bereitstellungsart = "papier", BereitgestelltAm = DateTime.UtcNow };
        var incompleteDigital = paper with { Bereitstellungsart = "digital" };
        Assert.True(VereinsunterlagenNachweisHelper.IsComplete(new[] { paper }, PreparedContractConstants.MembershipApplication));
        Assert.False(VereinsunterlagenNachweisHelper.IsComplete(new[] { incompleteDigital }, PreparedContractConstants.MembershipApplication));
    }

    [Fact]
    public void Rpc_json_maps_document_codes_and_all_bound_snapshot_fields()
    {
        var json = """
            [
              {"dokumenttyp_code":"satzung","bezeichnung":"Satzung","pflicht":true,"vereinsdokument_fassung_id":123,"fassung":"2026","gueltig_ab":"2026-01-01","gueltig_bis":null,"storage_path":"test/satzung.pdf","dateiname":"satzung.pdf","bereitstellung_id":456,"bereitstellungsart":"papier","bereitgestellt_am":"2026-11-30T12:00:00Z","bereitgestellt_von":"00000000-0000-0000-0000-000000000001","status":"bereitgestellt"},
              {"dokumenttyp_code":"kleingartenordnung","pflicht":true,"status":"fehlt"},
              {"dokumenttyp_code":"beitragsordnung","pflicht":true,"status":"fehlt"},
              {"dokumenttyp_code":"arbeitsordnung","pflicht":true,"status":"keine_aktuelle_fassung"}
            ]
            """;
        var rows = JsonConvert.DeserializeObject<List<MitgliedVereinsdokumentStatusRecord>>(json)!;
        Assert.Equal(4, rows.Select(row => row.DokumenttypCode).Distinct(StringComparer.OrdinalIgnoreCase).Count());
        Assert.Equal(new[] { "satzung", "kleingartenordnung", "beitragsordnung", "arbeitsordnung" }, rows.Select(row => row.DokumenttypCode));
        Assert.Equal("test/satzung.pdf", rows[0].StoragePath);
        Assert.Equal("satzung.pdf", rows[0].Dateiname);
        Assert.Equal(new Guid("00000000-0000-0000-0000-000000000001"), rows[0].BereitgestelltVon);
        Assert.Equal("Satzung", rows[0].Bezeichnung);
        Assert.True(rows[0].Pflicht);
        var status = new MitgliedVereinsdokumentStatus { Dokumente = rows };
        VereinsunterlagenNachweisHelper.ValidateStatus(status);
        var snapshot = Assert.Single(VereinsunterlagenNachweisHelper.CreateSnapshot(status, PreparedContractConstants.MembershipApplication));
        Assert.Equal("satzung", snapshot.Dokumenttyp);
        Assert.Equal(123L, snapshot.VereinsdokumentFassungId);
        Assert.Equal(456L, snapshot.BereitstellungId);
        Assert.Equal("2026", snapshot.Fassung);
        Assert.Equal(new DateTime(2026, 1, 1), snapshot.GueltigAb);
        Assert.Null(snapshot.GueltigBis);
        Assert.Equal("papier", snapshot.Bereitstellungsart);
        Assert.Equal(new DateTime(2026, 11, 30, 12, 0, 0, DateTimeKind.Utc), snapshot.BereitgestelltAm.ToUniversalTime());
    }

    [Fact]
    public void Rpc_history_maps_ids_dates_and_document_type()
    {
        var json = """
            [{"bereitstellung_id":456,"mitglied_id":789,"vereinsdokument_fassung_id":123,"dokumenttyp_code":"satzung","bezeichnung":"Satzung","fassung":"2026","bereitstellungsart":"papier","bereitgestellt_am":"2026-11-30T12:00:00Z","bereitgestellt_von":"00000000-0000-0000-0000-000000000001","storniert_am":"2026-12-01T12:00:00Z","storniert_von":"00000000-0000-0000-0000-000000000002","storno_grund":"Test"}]
            """;
        var row = Assert.Single(JsonConvert.DeserializeObject<List<MitgliedVereinsdokumentBereitstellungHistorieRecord>>(json)!);
        Assert.Equal(456L, row.BereitstellungId);
        Assert.Equal(789L, row.MitgliedId);
        Assert.Equal(123L, row.VereinsdokumentFassungId);
        Assert.Equal("satzung", row.DokumenttypCode);
        Assert.Equal("papier", row.Bereitstellungsart);
        Assert.Equal(new Guid("00000000-0000-0000-0000-000000000002"), row.StorniertVon);
        Assert.NotNull(row.StorniertAm);
        Assert.Equal("Test", row.StornoGrund);
    }

    [Theory]
    [InlineData("", "fehlt")]
    [InlineData("SATZUNG", "fehlt")]
    [InlineData("arbeitsordnung", "")]
    public void Invalid_rpc_status_stops_with_controlled_German_error(string code, string rowStatus)
    {
        var status = new MitgliedVereinsdokumentStatus { Dokumente = new[] {
            new MitgliedVereinsdokumentStatusRecord { DokumenttypCode = "satzung", Status = "fehlt" },
            new MitgliedVereinsdokumentStatusRecord { DokumenttypCode = code, Status = rowStatus }
        }};
        var ex = Assert.Throws<VereinsunterlagenStatusException>(() => VereinsunterlagenNachweisHelper.CreateSnapshot(status, PreparedContractConstants.MembershipApplication));
        Assert.Equal(VereinsunterlagenStatusException.UserMessage, ex.Message);
        Assert.Contains("Die Vorschau bleibt gesperrt", ex.Message);
    }
}
