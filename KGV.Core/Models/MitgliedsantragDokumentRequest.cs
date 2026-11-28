using System;

namespace KGV.Core.Models
{
    public sealed class MitgliedsantragDokumentRequest
    {
        public int MitgliedId { get; set; }
        /// <summary>Der konkrete Signaturvorgang, dessen bereits reservierte Antragsnummer im PDF erscheint.</summary>
        public long KommunikationsvorgangId { get; set; }
        public int? Antragsnummer { get; set; }
        public DateTime BeginnDatum { get; set; }
        public decimal Mitgliedsbeitrag { get; set; }
        public decimal? Aufnahmegebuehr { get; set; }
        public string? Status { get; set; }
        public bool IstMinderjaehrig { get; set; }
        public string? Antragsart { get; set; }
        public bool NebenmitgliedEinbeziehen { get; set; }
        public int? NebenmitgliedId { get; set; }
        public bool GesetzlicherVertreterAusBestehendemMitglied { get; set; }
        public bool GesetzlicherVertreterAdresseAbweichend { get; set; }
        public int? GesetzlicherVertreterMitgliedId { get; set; }
        public MitgliedsantragVertreterSnapshot? GesetzlicherVertreterSnapshot { get; set; }
        public VereinskonfigurationSnapshot? VereinskonfigurationSnapshot { get; set; }
        /// <summary>Snapshot des bei der Antragstellung ausgehändigten Vereinsunterlagen-Nachweises. Bis zur zentralen Historie optional.</summary>
        public string? VereinsunterlagenNachweis { get; set; }
        public IReadOnlyList<VereinsunterlagenNachweisSnapshotItem>? VereinsunterlagenSnapshot { get; set; }

        [Obsolete("Use VereinskonfigurationSnapshot.")]
        public MitgliedsantragBankverbindungSnapshot? BankverbindungSnapshot
        {
            get => VereinskonfigurationSnapshot as MitgliedsantragBankverbindungSnapshot;
            set => VereinskonfigurationSnapshot = value;
        }
    }
}
