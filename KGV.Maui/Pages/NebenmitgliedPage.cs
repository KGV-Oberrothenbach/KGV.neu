using KGV.Core.Interfaces;
using KGV.Core.Models;
using KGV.Maui.State;
using KGV.Maui.Services.Diagnostics;
using Microsoft.Maui;
using Microsoft.Maui.Controls;
using Microsoft.Maui.Graphics;
using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;
using System.Threading.Tasks;

namespace KGV.Maui.Pages;

public sealed class NebenmitgliedPage : ContentPage, IQueryAttributable
{
    private static readonly Regex PlzRegex = new("^\\d{5}$", RegexOptions.Compiled);
    private static readonly Regex EmailRegex = new(@"^[^@\s]+@[^@\s]+\.[^@\s]+$", RegexOptions.Compiled | RegexOptions.IgnoreCase);

    private readonly ISupabaseService _supabaseService;
    private readonly UserContextState _state;
    private readonly MemberContextState _memberContextState;
    private readonly MemberSearchRefreshState _memberSearchRefreshState;

    private MitgliedRecord? _hauptmitglied;
    private MitgliedRecord? _neben;
    private bool _isLoading;
    private bool _isCreateMode;

    private readonly Label _nameLabel;
    private readonly Label _hintLabel;
    private readonly Entry _vornameEntry;
    private readonly Entry _nachnameEntry;
    private readonly CheckBox _adresseUebernehmenCheckBox;
    private readonly VerticalStackLayout _createSection;
    private readonly Entry _telefonEntry;
    private readonly Entry _handyEntry;
    private readonly Entry _adresseEntry;
    private readonly Entry _plzEntry;
    private readonly Entry _ortEntry;
    private readonly Entry _emailEntry;
    private readonly CheckBox _geburtsdatumCheckBox;
    private readonly DatePicker _geburtsdatumPicker;
    private readonly DatePicker _mitgliedSeitPicker;
    private readonly Label _mitgliedSeitLabel;
    private readonly Switch _whatsappSwitch;
    private readonly Button _newButton;
    private readonly Button _saveButton;

    public NebenmitgliedPage(ISupabaseService supabaseService, UserContextState state, MemberContextState memberContextState, MemberSearchRefreshState memberSearchRefreshState)
    {
        _supabaseService = supabaseService;
        _state = state;
        _memberContextState = memberContextState;
        _memberSearchRefreshState = memberSearchRefreshState;

        Title = "Nebenmitglied";

        _nameLabel = new Label { FontSize = 22, FontAttributes = FontAttributes.Bold };
        _hintLabel = new Label { TextColor = Colors.Gray, LineBreakMode = LineBreakMode.WordWrap };

        _vornameEntry = new Entry { Placeholder = "Vorname" };
        _nachnameEntry = new Entry { Placeholder = "Nachname" };

        _adresseUebernehmenCheckBox = new CheckBox { IsChecked = true };

        _telefonEntry = new Entry { Placeholder = "Telefon" };
        _handyEntry = new Entry { Placeholder = "Handy" };
        _adresseEntry = new Entry { Placeholder = "Adresse (Pflicht)" };
        _plzEntry = new Entry { Placeholder = "PLZ (Pflicht)", Keyboard = Keyboard.Numeric };
        _ortEntry = new Entry { Placeholder = "Ort (Pflicht)" };
        _emailEntry = new Entry { Placeholder = "E-Mail-Adresse", Keyboard = Keyboard.Email };
        _geburtsdatumCheckBox = new CheckBox();
        _geburtsdatumPicker = new DatePicker { IsVisible = false, MaximumDate = DateTime.Today };
        _geburtsdatumCheckBox.CheckedChanged += (_, args) => _geburtsdatumPicker.IsVisible = args.Value;
        _mitgliedSeitPicker = new DatePicker { MaximumDate = DateTime.Today };
        _mitgliedSeitLabel = new Label { Text = "Beginn" };
        _whatsappSwitch = new Switch();

        _createSection = new VerticalStackLayout
        {
            Spacing = 8,
            IsVisible = false,
            Children =
            {
                new Label { Text = "Neues Nebenmitglied", FontAttributes = FontAttributes.Bold },
                _vornameEntry,
                _nachnameEntry,
                new HorizontalStackLayout
                {
                    Spacing = 8,
                    Children =
                    {
                        _adresseUebernehmenCheckBox,
                        new Label { Text = "Adresse des Hauptmitglieds übernehmen", VerticalTextAlignment = TextAlignment.Center }
                    }
                }
            }
        };

        _adresseUebernehmenCheckBox.CheckedChanged += (_, args) =>
        {
            if (!args.Value || _hauptmitglied == null)
                return;

            _adresseEntry.Text = _hauptmitglied.Adresse ?? string.Empty;
            _plzEntry.Text = _hauptmitglied.Plz ?? string.Empty;
            _ortEntry.Text = _hauptmitglied.Ort ?? string.Empty;
        };

        _newButton = new Button { Text = "Neu", IsVisible = false };
        _newButton.Clicked += (_, _) => EnterCreateMode();

        _saveButton = new Button { Text = "Speichern" };
        _saveButton.Clicked += OnSaveClicked;

        Content = new ScrollView
        {
            Content = new VerticalStackLayout
            {
                Padding = 24,
                Spacing = 12,
                Children =
                {
                    _nameLabel,
                    _hintLabel,
                    _newButton,
                    _createSection,
                    new Label { Text = "Kontakt/Adresse (nur diese Felder sind editierbar)", FontAttributes = FontAttributes.Italic },
                    _telefonEntry,
                    _handyEntry,
                    _adresseEntry,
                    _plzEntry,
                    _ortEntry,
                    _emailEntry,
                    new HorizontalStackLayout
                    {
                        Spacing = 8,
                        Children =
                        {
                            _geburtsdatumCheckBox,
                            new Label { Text = "Geburtsdatum erfassen", VerticalTextAlignment = TextAlignment.Center }
                        }
                    },
                    _geburtsdatumPicker,
                    _mitgliedSeitLabel,
                    _mitgliedSeitPicker,
                    new HorizontalStackLayout
                    {
                        Spacing = 8,
                        Children =
                        {
                            _whatsappSwitch,
                            new Label { Text = "WhatsApp", VerticalTextAlignment = TextAlignment.Center }
                        }
                    },
                    _saveButton
                }
            }
        };

        Appearing += OnAppearing;
    }

    public void ApplyQueryAttributes(IDictionary<string, object> query)
    {
        _isCreateMode = query.TryGetValue("mode", out var mode)
            && string.Equals(mode?.ToString(), "create", StringComparison.OrdinalIgnoreCase);
    }

    private async void OnAppearing(object? sender, EventArgs e)
    {
        if (_isLoading) return;
        await LoadAsync();
    }

    private async Task LoadAsync()
    {
        if (_isLoading)
            return;

        _isLoading = true;
        try
        {
            var selectedMember = _memberContextState.SelectedMember;
            if (selectedMember != null && !selectedMember.IstHauptmitglied)
            {
                await DisplayAlertAsync("Hinweis", "Das ausgewählte Mitglied ist einem Hauptmitglied zugeordnet. Ein eigener Nebenmitgliedspfad ist hier nicht verfügbar.", "OK");
                _state.CurrentNebenMitgliedId = null;
                return;
            }

            int? mainId = null;
            if (selectedMember?.Id is > 0)
                mainId = selectedMember.Id;
            else if (_state.CurrentMitgliedId is > 0 and <= int.MaxValue)
                mainId = (int)_state.CurrentMitgliedId.Value;

            if (!mainId.HasValue)
            {
                await DisplayAlertAsync("Fehler", "Hauptmitglied nicht gesetzt.", "OK");
                return;
            }

            _hauptmitglied = await _supabaseService.GetMitgliedByIdAsync(mainId.Value);
            if (_hauptmitglied == null)
            {
                await DisplayAlertAsync("Fehler", "Hauptmitglied konnte nicht geladen werden.", "OK");
                return;
            }

            var rec = await _supabaseService.GetNebenmitgliedByHauptmitgliedIdAsync(mainId.Value);
            if (rec == null)
            {
                if (_isCreateMode)
                {
                    ConfigureCreateMode(_hauptmitglied);
                    _state.CurrentNebenMitgliedId = null;
                    _neben = null;
                    return;
                }

                _state.CurrentNebenMitgliedId = null;
                _neben = null;
                _nameLabel.Text = "Kein Nebenmitglied vorhanden";
                _hintLabel.Text = "Für dieses Hauptmitglied besteht aktuell noch kein Nebenmitglied. Über `Neu` kann jetzt direkt eines angelegt werden.";
                _newButton.IsVisible = true;
                _saveButton.IsEnabled = false;
                _telefonEntry.Text = string.Empty;
                _handyEntry.Text = string.Empty;
                _adresseEntry.Text = string.Empty;
                _plzEntry.Text = string.Empty;
                _ortEntry.Text = string.Empty;
                _emailEntry.Text = string.Empty;
                _geburtsdatumCheckBox.IsChecked = false;
                _geburtsdatumPicker.IsVisible = false;
                _mitgliedSeitPicker.Date = DateTime.Today;
                _whatsappSwitch.IsToggled = false;
                _createSection.IsVisible = false;
                return;
            }

            _neben = rec;
            _state.CurrentNebenMitgliedId = rec.Id;
            _createSection.IsVisible = false;
            _newButton.IsVisible = false;
            _saveButton.IsEnabled = true;
            _saveButton.Text = "Speichern";

            _nameLabel.Text = $"{rec.Vorname} {rec.Name}".Trim();
            _hintLabel.Text = rec.AufnahmeStatus == "aufgenommen" ? "Kontakt/Adresse des bestehenden Nebenmitglieds." : "Aufnahmeantrag: eigenen Mitgliedsantrag in den Stammdaten des Nebenmitglieds erstellen. Das Aufnahmedatum setzt der Vorstand.";
            _mitgliedSeitLabel.IsVisible = _mitgliedSeitPicker.IsVisible = rec.AufnahmeStatus == "aufgenommen";

            _telefonEntry.Text = rec.Telefon ?? string.Empty;
            _handyEntry.Text = rec.Handy ?? string.Empty;
            _adresseEntry.Text = rec.Adresse ?? string.Empty;
            _plzEntry.Text = rec.Plz ?? string.Empty;
            _ortEntry.Text = rec.Ort ?? string.Empty;
            _emailEntry.Text = rec.Email ?? string.Empty;
            _geburtsdatumCheckBox.IsChecked = rec.Geburtsdatum.HasValue;
            _geburtsdatumPicker.IsVisible = rec.Geburtsdatum.HasValue;
            _geburtsdatumPicker.Date = rec.Geburtsdatum?.Date ?? DateTime.Today;
            _mitgliedSeitPicker.Date = rec.MitgliedSeit?.Date ?? DateTime.Today;
            _whatsappSwitch.IsToggled = rec.WhatsappEinwilligung;
        }
        finally
        {
            _isLoading = false;
        }
    }

    private async void OnSaveClicked(object? sender, EventArgs e)
    {
        if (_isCreateMode && _neben == null)
        {
            await CreateNebenmitgliedAsync();
            return;
        }

        if (_neben == null)
        {
            await DisplayAlertAsync("Fehler", "Nebenmitglied ist nicht geladen.", "OK");
            return;
        }

        var telefon = (_telefonEntry.Text ?? string.Empty).Trim();
        var handy = (_handyEntry.Text ?? string.Empty).Trim();
        var adresse = (_adresseEntry.Text ?? string.Empty).Trim();
        var plz = (_plzEntry.Text ?? string.Empty).Trim();
        var ort = (_ortEntry.Text ?? string.Empty).Trim();
        var email = (_emailEntry.Text ?? string.Empty).Trim();
        DateTime? geburtsdatum = _geburtsdatumCheckBox.IsChecked ? _geburtsdatumPicker.Date : null;
        DateTime? mitgliedSeit = _neben.AufnahmeStatus == "aufgenommen" ? _mitgliedSeitPicker.Date : _neben.MitgliedSeit;
        var whatsappEinwilligung = _whatsappSwitch.IsToggled;

        var error = Validate(adresse, plz, ort, telefon, handy, email, mitgliedSeit, geburtsdatum);
        if (!string.IsNullOrEmpty(error))
        {
            await DisplayAlertAsync("Ungültige Eingabe", error, "OK");
            return;
        }

        _saveButton.IsEnabled = false;
        try
        {
            var ok = await _supabaseService.UpdateOwnContactAsync(_neben.Id, EmptyToNull(telefon), EmptyToNull(handy), adresse, plz, ort, EmptyToNull(email), geburtsdatum, mitgliedSeit, whatsappEinwilligung);
            if (!ok)
            {
                await DisplayAlertAsync("Fehler", "Speichern fehlgeschlagen.", "OK");
                return;
            }

            await DisplayAlertAsync("OK", "Gespeichert.", "OK");
            await LoadAsync();
        }
        catch (Exception ex)
        {
            AppFileLog.Error(nameof(NebenmitgliedPage), $"NM-01: Speichern fehlgeschlagen ({ex.GetType().Name}; {ex.TargetSite?.Name}).");
            await DisplayAlertAsync("Fehler", "Das Nebenmitglied konnte nicht vollständig gespeichert werden. Bitte prüfen Sie vor einem erneuten Versuch den aktuellen Stand (NM-01).", "OK");
        }
        finally
        {
            _saveButton.IsEnabled = true;
        }
    }

    private void ConfigureCreateMode(MitgliedRecord hauptmitglied)
    {
        _createSection.IsVisible = true;
        _newButton.IsVisible = false;
        _saveButton.IsEnabled = true;
        _saveButton.Text = "Nebenmitglied als Antragsteller anlegen";
        _mitgliedSeitLabel.IsVisible = _mitgliedSeitPicker.IsVisible = false;
        _nameLabel.Text = $"Nebenmitglied für {BuildMemberDisplayName(hauptmitglied)}";
        _hintLabel.Text = "Das Nebenmitglied wird als Antragsteller angelegt. Das Aufnahmedatum setzt der Vorstand. Die Adresse des Hauptmitglieds kann übernommen werden.";
        _vornameEntry.Text = string.Empty;
        _nachnameEntry.Text = hauptmitglied.Name ?? string.Empty;
        _adresseUebernehmenCheckBox.IsChecked = true;
        _telefonEntry.Text = string.Empty;
        _handyEntry.Text = string.Empty;
        _adresseEntry.Text = hauptmitglied.Adresse ?? string.Empty;
        _plzEntry.Text = hauptmitglied.Plz ?? string.Empty;
        _ortEntry.Text = hauptmitglied.Ort ?? string.Empty;
        _emailEntry.Text = string.Empty;
        _geburtsdatumCheckBox.IsChecked = false;
        _geburtsdatumPicker.IsVisible = false;
        _geburtsdatumPicker.Date = DateTime.Today;
        _mitgliedSeitPicker.Date = DateTime.Today;
        _whatsappSwitch.IsToggled = false;
    }

    private async Task CreateNebenmitgliedAsync()
    {
        if (_hauptmitglied == null)
        {
            await DisplayAlertAsync("Fehler", "Hauptmitglied ist nicht geladen.", "OK");
            return;
        }

        var vorname = (_vornameEntry.Text ?? string.Empty).Trim();
        var nachname = (_nachnameEntry.Text ?? string.Empty).Trim();
        if (string.IsNullOrWhiteSpace(vorname) || string.IsNullOrWhiteSpace(nachname))
        {
            await DisplayAlertAsync("Ungültige Eingabe", "Bitte Vorname und Nachname angeben.", "OK");
            return;
        }

        var telefon = (_telefonEntry.Text ?? string.Empty).Trim();
        var handy = (_handyEntry.Text ?? string.Empty).Trim();
        var adresse = (_adresseEntry.Text ?? string.Empty).Trim();
        var plz = (_plzEntry.Text ?? string.Empty).Trim();
        var ort = (_ortEntry.Text ?? string.Empty).Trim();
        var email = (_emailEntry.Text ?? string.Empty).Trim();
        var error = Validate(adresse, plz, ort, telefon, handy, email, null, _geburtsdatumCheckBox.IsChecked ? (DateTime?)_geburtsdatumPicker.Date : null);
        if (!string.IsNullOrEmpty(error))
        {
            await DisplayAlertAsync("Ungültige Eingabe", error, "OK");
            return;
        }

        _saveButton.IsEnabled = false;
        try
        {
            var created = await _supabaseService.CreateNebenmitgliedAsync(new NebenmitgliedCreateDTO
            {
                HauptmitgliedId = _hauptmitglied.Id,
                Vorname = vorname,
                Nachname = nachname,
                AdresseUebernehmen = _adresseUebernehmenCheckBox.IsChecked,
                Telefon = EmptyToNull(telefon),
                Handy = EmptyToNull(handy),
                Adresse = adresse,
                Plz = plz,
                Ort = ort,
                Email = EmptyToNull(email),
                Geburtsdatum = _geburtsdatumCheckBox.IsChecked ? _geburtsdatumPicker.Date : null,
                MitgliedSeit = null,
                AlsAntragsteller = true,
                WhatsappEinwilligung = _whatsappSwitch.IsToggled
            });

            if (created == null)
            {
                await DisplayAlertAsync("Fehler", "Nebenmitglied konnte nicht angelegt werden.", "OK");
                return;
            }

            _isCreateMode = false;
            _neben = created;
            _state.CurrentNebenMitgliedId = created.Id;
            _memberSearchRefreshState.RequestReload();
            await DisplayAlertAsync("OK", "Nebenmitglied als Antragsteller angelegt. Bitte eigenen Mitgliedsantrag erstellen.", "OK");
            await LoadAsync();
        }
        catch (Exception ex)
        {
            AppFileLog.Error(nameof(NebenmitgliedPage), $"NM-01: Speichern fehlgeschlagen ({ex.GetType().Name}; {ex.TargetSite?.Name}).");
            await DisplayAlertAsync("Fehler", "Das Nebenmitglied konnte nicht vollständig gespeichert werden. Bitte prüfen Sie vor einem erneuten Versuch den aktuellen Stand (NM-01).", "OK");
        }
        finally
        {
            _saveButton.IsEnabled = true;
        }
    }

    private static string BuildMemberDisplayName(MitgliedRecord member)
    {
        var displayName = $"{member.Vorname} {member.Name}".Trim();
        if (member.Mitgliedsnummer > 0)
            return string.IsNullOrWhiteSpace(displayName)
                ? $"Mgl.-Nr. {member.Mitgliedsnummer}"
                : $"{displayName} · Mgl.-Nr. {member.Mitgliedsnummer}";

        return string.IsNullOrWhiteSpace(displayName) ? "Mitglied" : displayName;
    }

    private void EnterCreateMode()
    {
        if (_hauptmitglied == null || _neben != null)
            return;

        _isCreateMode = true;
        ConfigureCreateMode(_hauptmitglied);
    }

    private static string? Validate(string adresse, string plz, string ort, string telefon, string handy, string email = "", DateTime? mitgliedSeit = null, DateTime? geburtsdatum = null)
    {
        if (string.IsNullOrWhiteSpace(adresse)) return "Adresse ist Pflicht.";
        if (string.IsNullOrWhiteSpace(plz)) return "PLZ ist Pflicht.";
        if (!PlzRegex.IsMatch(plz)) return "PLZ muss 5-stellig sein (Regex ^\\d{5}$).";
        if (string.IsNullOrWhiteSpace(ort)) return "Ort ist Pflicht.";
        if (!string.IsNullOrWhiteSpace(email) && !EmailRegex.IsMatch(email)) return "E-Mail-Adresse ist nicht plausibel.";
        if (mitgliedSeit.HasValue && mitgliedSeit.Value == default) return "Beginn ist Pflicht.";
        if (mitgliedSeit.HasValue && mitgliedSeit.Value.Date > DateTime.Today) return "Beginn darf nicht in der Zukunft liegen.";
        if (geburtsdatum.HasValue && geburtsdatum.Value.Date > DateTime.Today) return "Geburtsdatum darf nicht in der Zukunft liegen.";
        if (geburtsdatum.HasValue && mitgliedSeit.HasValue && geburtsdatum.Value.Date > mitgliedSeit.Value.Date) return "Beginn darf nicht vor dem Geburtsdatum liegen.";

        if (!IsValidPhone(telefon)) return "Telefon ist nicht plausibel.";
        if (!IsValidPhone(handy)) return "Handy ist nicht plausibel.";

        return null;
    }

    private static bool IsValidPhone(string value)
    {
        value = (value ?? string.Empty).Trim();
        if (string.IsNullOrEmpty(value)) return true;

        foreach (var ch in value)
        {
            if (char.IsDigit(ch)) continue;
            if (ch is ' ' or '+' or '/' or '-' or '(' or ')') continue;
            return false;
        }

        var digits = new string(value.Where(char.IsDigit).ToArray());
        return digits.Length >= 6;
    }

    private static string? EmptyToNull(string s) => string.IsNullOrWhiteSpace(s) ? null : s;
}
