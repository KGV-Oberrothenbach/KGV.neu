using Newtonsoft.Json;
using Supabase.Postgrest.Attributes;
using Supabase.Postgrest.Models;

namespace KGV.Core.Models;

[Table("mitgliedsaufnahme_vorstand_liste")]
public sealed class MembershipBoardReviewRecord : BaseModel
{
    [PrimaryKey("bearbeitung_id", false)] [JsonProperty("bearbeitung_id")] [Column("bearbeitung_id")] public long BearbeitungId { get; set; }
    [JsonProperty("kommunikationsvorgang_id")] [Column("kommunikationsvorgang_id")] public long KommunikationsvorgangId { get; set; }
    [JsonProperty("mitglied_id")] [Column("mitglied_id")] public long MitgliedId { get; set; }
    [JsonProperty("final_dokument_id")] [Column("final_dokument_id")] public long? FinalDokumentId { get; set; }
    [JsonProperty("antragsteller")] [Column("antragsteller")] public string Antragsteller { get; set; } = string.Empty;
    [JsonProperty("gestartet_am")] [Column("gestartet_am")] public DateTime GestartetAm { get; set; }
    [JsonProperty("entscheidung")] [Column("entscheidung")] public string Entscheidung { get; set; } = string.Empty;
    [JsonProperty("snapshot_personen")] [Column("snapshot_personen")] public int SnapshotPersonen { get; set; }
    [JsonProperty("abgegebene_stimmen")] [Column("abgegebene_stimmen")] public int AbgegebeneStimmen { get; set; }
    [JsonProperty("ja_stimmen")] [Column("ja_stimmen")] public int JaStimmen { get; set; }
    [JsonProperty("nein_stimmen")] [Column("nein_stimmen")] public int NeinStimmen { get; set; }
    [JsonProperty("einstimmig_ja")] [Column("einstimmig_ja")] public bool EinstimmigJa { get; set; }
    [JsonProperty("konflikt")] [Column("konflikt")] public bool Konflikt { get; set; }
    [JsonProperty("aufnahmebestaetigung_vorgang_id")] [Column("aufnahmebestaetigung_vorgang_id")] public long? DecisionDocumentProcessId { get; set; }
    [JsonProperty("aufnahmebestaetigung_dokument_id")] [Column("aufnahmebestaetigung_dokument_id")] public long? DecisionDocumentId { get; set; }
}

[Table("mitgliedsaufnahme_abstimmung_snapshot_person")]
public sealed class MembershipBoardSnapshotPersonRecord : BaseModel
{
    [PrimaryKey("id", false)] [Column("id")] public long Id { get; set; }
    [Column("vorstandsbearbeitung_id")] public long VorstandsbearbeitungId { get; set; }
    [Column("mitglied_id")] public long MitgliedId { get; set; }
    [Column("name_snapshot")] public string NameSnapshot { get; set; } = string.Empty;
}

[Table("mitgliedsaufnahme_abstimmung_snapshot_berechtigung")]
public sealed class MembershipBoardAuthorizationSourceRecord : BaseModel
{
    [PrimaryKey("id", false)] [Column("id")] public long Id { get; set; }
    [Column("snapshot_person_id")] public long SnapshotPersonId { get; set; }
    [Column("berechtigungsart")] public string Berechtigungsart { get; set; } = string.Empty;
    [Column("funktionsbezeichnung_snapshot")] public string FunktionsbezeichnungSnapshot { get; set; } = string.Empty;
    [Column("vertretene_funktionsbezeichnung_snapshot")] public string? VertreteneFunktionsbezeichnungSnapshot { get; set; }
}

[Table("mitgliedsaufnahme_abstimmung_stimme")]
public sealed class MembershipBoardVoteRecord : BaseModel
{
    [PrimaryKey("id", false)] [Column("id")] public long Id { get; set; }
    [Column("snapshot_person_id")] public long SnapshotPersonId { get; set; }
    [Column("version")] public int Version { get; set; }
    [Column("stimme")] public string Stimme { get; set; } = string.Empty;
    [Column("nein_begruendung")] public string? NeinBegruendung { get; set; }
    [Column("abgegeben_am")] public DateTime AbgegebenAm { get; set; }
}

public sealed record MembershipBoardVote(long PersonId, long MitgliedId, string Name, string? Stimme, string? NeinBegruendung, DateTime? AbgegebenAm, IReadOnlyList<string> Berechtigungsquellen);
public sealed record MembershipBoardReviewDetail(MembershipBoardReviewRecord Review, IReadOnlyList<MembershipBoardVote> Stimmen);
