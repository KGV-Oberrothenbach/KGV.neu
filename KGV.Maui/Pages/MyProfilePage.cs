using KGV.Core.Interfaces;
using KGV.Core.Models;
using KGV.Maui.State;
using KGV.Maui.Services.PendingPhotos;
using Microsoft.Maui;
using Microsoft.Maui.ApplicationModel;
using Microsoft.Maui.Controls;
using Microsoft.Maui.Graphics;
using System;
using System.Linq;
using System.Text.RegularExpressions;
using System.Threading.Tasks;

namespace KGV.Maui.Pages;

public sealed class MyProfilePage : ContentPage
{
    private static readonly Regex PlzRegex = new("^\\d{5}$", RegexOptions.Compiled);

    private readonly ISupabaseService _supabaseService;
    private readonly IAuthService _authService;
    private readonly UserContextState _state;
    private readonly PendingPhotoQueue _pendingPhotoQueue;
    private readonly IVereinskontext _vereinskontext;

    private MitgliedRecord? _member;
    private bool _loaded;

    private readonly Label _nameLabel;
    private readonly Label _emailLabel;
    private readonly Entry _newEmailEntry;
    private readonly Entry _emailOtpEntry;

    private readonly Entry _telefonEntry;
    private readonly Entry _handyEntry;
    private readonly Entry _adresseEntry;
    private readonly Entry _plzEntry;
    private readonly Entry _ortEntry;

    private readonly Label _statusLabel;
    private readonly Label _authStatusLabel;
    private readonly VerticalStackLayout _emailOtpSection;
    private readonly Button _requestEmailCodeButton;
    private readonly Button _verifyEmailCodeButton;
    private readonly Button _resetPasswordButton;
    private readonly Button _saveButton;
    private readonly Button _checkAddressButton;
    private readonly Button _changeClubButton;

    private bool _isAuthBusy;
    private bool _isEmailOtpRequested;

    public MyProfilePage(ISupabaseService supabaseService, IAuthService authService, UserContextState state, PendingPhotoQueue pendingPhotoQueue, IVereinskontext vereinskontext)
    {
        _supabaseService = supabaseService;
        _authService = authService;
        _state = state;
        _pendingPhotoQueue = pendingPhotoQueue;
        _vereinskontext = vereinskontext;

        Title = "Meine Stammdaten";

        _nameLabel = new Label { FontSize = 22, FontAttributes = FontAttributes.Bold };
        _emailLabel = new Label();
        _newEmailEntry = new Entry { Placeholder = "Neue E-Mail" };
        _emailOtpEntry = new Entry { Placeholder = "OTP-Code", Keyboard = Keyboard.Numeric };

        _telefonEntry = new Entry { Placeholder = "Telefon" };
        _handyEntry = new Entry { Placeholder = "Handy" };

        _adresseEntry = new Entry { Placeholder = "Adresse (Pflicht)" };
        _plzEntry = new Entry { Placeholder = "PLZ (Pflicht)", Keyboard = Keyboard.Numeric };
        _ortEntry = new Entry { Placeholder = "Ort (Pflicht)" };

        _statusLabel = new Label { TextColor = Colors.Red };
        _authStatusLabel = new Label { TextColor = Colors.DarkSlateBlue, LineBreakMode = LineBreakMode.WordWrap };

        _requestEmailCodeButton = new Button { Text = "Code anfordern" };
        _requestEmailCodeButton.Clicked += OnRequestEmailCodeClicked;

        _verifyEmailCodeButton = new Button { Text = "Code bestätigen" };
        _verifyEmailCodeButton.Clicked += OnVerifyEmailCodeClicked;

        _resetPasswordButton = new Button { Text = "Passwort-Reset senden" };
        _resetPasswordButton.Clicked += OnResetPasswordClicked;

        _checkAddressButton = new Button { Text = "Adresse prüfen" };
        _checkAddressButton.Clicked += OnCheckAddressClicked;

        _changeClubButton = new Button { Text = "Verein wechseln", TextColor = Colors.DarkRed };
        _changeClubButton.Clicked += async (_, _) => await ChangeClubAsync();

        if (Application.Current?.Resources != null && Application.Current.Resources.TryGetValue("AccentButton", out var accentStyle) && accentStyle is Style s1)
            _checkAddressButton.Style = s1;

        _saveButton = new Button { Text = "Speichern" };
        _saveButton.Clicked += OnSaveClicked;

        object? cardStyleObj = null;
        if (Application.Current?.Resources != null)
            Application.Current.Resources.TryGetValue("Card", out cardStyleObj);
        var cardStyle = cardStyleObj as Style;

        object? entryBorderStyleObj = null;
        if (Application.Current?.Resources != null)
            Application.Current.Resources.TryGetValue("EntryBorder", out entryBorderStyleObj);
        var entryBorderStyle = entryBorderStyleObj as Style;

        object? readOnlyStyleObj = null;
        if (Application.Current?.Resources != null)
            Application.Current.Resources.TryGetValue("ReadOnlyField", out readOnlyStyleObj);
        var readOnlyStyle = readOnlyStyleObj as Style;

        Border WrapEntry(Entry entry)
            => entryBorderStyle != null
                ? new Border { Style = entryBorderStyle, Content = entry }
                : new Border { Content = entry };

        _emailOtpSection = new VerticalStackLayout
        {
            Spacing = 10,
            IsVisible = false,
            Children =
            {
                new Label { Text = "OTP-Code", FontAttributes = FontAttributes.Bold },
                WrapEntry(_emailOtpEntry),
                new Label
                {
                    Text = "Der OTP-Code wird an die neue Mailadresse gesendet und hier direkt bestätigt.",
                    TextColor = Colors.Gray,
                    LineBreakMode = LineBreakMode.WordWrap
                },
                _verifyEmailCodeButton
            }
        };

        Border WrapCard(View content)
            => cardStyle != null
                ? new Border { Style = cardStyle, Content = content }
                : new Border { Content = content };

        var header = new VerticalStackLayout
        {
            Spacing = 8,
            Children =
            {
                _nameLabel,
                readOnlyStyle != null ? new Border { Style = readOnlyStyle, Content = _emailLabel } : _emailLabel,
                _statusLabel
            }
        };

        var kontakt = new VerticalStackLayout
        {
            Spacing = 10,
            Children =
            {
                new Label { Text = "Kontakt", FontAttributes = FontAttributes.Bold },
                WrapEntry(_telefonEntry),
                WrapEntry(_handyEntry)
            }
        };

        var adresse = new VerticalStackLayout
        {
            Spacing = 10,
            Children =
            {
                new Label { Text = "Adresse", FontAttributes = FontAttributes.Bold },
                WrapEntry(_adresseEntry),
                WrapEntry(_plzEntry),
                WrapEntry(_ortEntry)
            }
        };

        var auth = new VerticalStackLayout
        {
            Spacing = 10,
            Children =
            {
                new Label { Text = "Authentifizierung", FontAttributes = FontAttributes.Bold },
                new Label { Text = "Aktuelle E-Mail", FontAttributes = FontAttributes.Bold },
                readOnlyStyle != null ? new Border { Style = readOnlyStyle, Content = _emailLabel } : _emailLabel,
                new Label { Text = "Neue E-Mail", FontAttributes = FontAttributes.Bold },
                WrapEntry(_newEmailEntry),
                new Label
                {
                    Text = "Die Mailänderung folgt mobil demselben OTP-Kontext wie im Desktop-Dialog, aber als inline Dialogersatz auf der Profilseite.",
                    TextColor = Colors.Gray,
                    LineBreakMode = LineBreakMode.WordWrap
                },
                _requestEmailCodeButton,
                _emailOtpSection,
                new Label
                {
                    Text = "Passwort vergessen nutzt denselben OTP-/Recovery-Pfad wie Erstlogin. Die Codeeingabe und das neue Passwort bleiben im Login.",
                    TextColor = Colors.Gray,
                    LineBreakMode = LineBreakMode.WordWrap
                },
                _resetPasswordButton,
                _authStatusLabel
            }
        };

        var actions = new FlexLayout
        {
            Direction = FlexDirection.Row,
            Wrap = FlexWrap.Wrap,
            Children = { _checkAddressButton, _saveButton }
        };

        Content = new ScrollView
        {
            Content = new VerticalStackLayout
            {
                Padding = 24,
                Spacing = 14,
                Children =
                {
                    WrapCard(header),
                    WrapCard(kontakt),
                    WrapCard(adresse),
                WrapCard(auth),
                    actions,
                    _changeClubButton
                }
            }
        };

        Appearing += OnAppearing;
        UpdateAuthUiState();
    }

    private async void OnRequestEmailCodeClicked(object? sender, EventArgs e)
    {
        var currentEmail = _emailLabel.Text?.Trim() ?? string.Empty;
        var newEmail = (_newEmailEntry.Text ?? string.Empty).Trim();
        if (string.IsNullOrWhiteSpace(newEmail))
        {
            _authStatusLabel.Text = "Bitte eine neue Mailadresse eingeben.";
            return;
        }

        if (string.Equals(newEmail, currentEmail, StringComparison.OrdinalIgnoreCase))
        {
            _authStatusLabel.Text = "Bitte eine andere Mailadresse eingeben.";
            return;
        }

        SetAuthBusy(true);
        try
        {
            var requested = await _authService.RequestEmailChangeAsync(newEmail);
            if (!requested)
            {
                _authStatusLabel.Text = "OTP-Code für die Mailadressänderung konnte nicht angefordert werden.";
                return;
            }

            _isEmailOtpRequested = true;
            _emailOtpEntry.Text = string.Empty;
            _authStatusLabel.Text = "OTP-Code wurde an die neue Mailadresse gesendet. Bitte hier eingeben und bestätigen.";
            UpdateAuthUiState();
        }
        catch (Exception ex)
        {
            _authStatusLabel.Text = ex.Message;
        }
        finally
        {
            SetAuthBusy(false);
        }
    }

    private async void OnVerifyEmailCodeClicked(object? sender, EventArgs e)
    {
        var newEmail = (_newEmailEntry.Text ?? string.Empty).Trim();
        var otpCode = (_emailOtpEntry.Text ?? string.Empty).Trim();

        if (string.IsNullOrWhiteSpace(newEmail) || string.IsNullOrWhiteSpace(otpCode))
        {
            _authStatusLabel.Text = "Neue Mailadresse und OTP-Code sind erforderlich.";
            return;
        }

        SetAuthBusy(true);
        try
        {
            var verified = await _authService.VerifyEmailChangeOtpAsync(newEmail, otpCode);
            if (!verified)
            {
                _authStatusLabel.Text = "OTP-Code konnte nicht bestätigt werden.";
                return;
            }

            _authStatusLabel.Text = "Mailadresse erfolgreich geändert.";
            _isEmailOtpRequested = false;
            _newEmailEntry.Text = string.Empty;
            _emailOtpEntry.Text = string.Empty;
            _loaded = false;
            await LoadAsync();
            UpdateAuthUiState();
        }
        catch (Exception ex)
        {
            _authStatusLabel.Text = ex.Message;
        }
        finally
        {
            SetAuthBusy(false);
        }
    }

    private async void OnResetPasswordClicked(object? sender, EventArgs e)
    {
        var email = (_emailLabel.Text ?? string.Empty).Trim();
        if (string.IsNullOrWhiteSpace(email))
        {
            _authStatusLabel.Text = "Aktuelle Mailadresse fehlt.";
            return;
        }

        SetAuthBusy(true);
        try
        {
            var ok = await _authService.SendPasswordResetEmailAsync(email);
            _authStatusLabel.Text = ok
                ? "Falls ein berechtigtes Konto zu dieser E-Mail-Adresse besteht, erhältst du einen Code. Bitte prüfe dein Postfach."
                : "Passwort-Reset konnte nicht versendet werden.";
        }
        catch (Exception ex)
        {
            _authStatusLabel.Text = ex.Message;
        }
        finally
        {
            SetAuthBusy(false);
        }
    }

    private async void OnAppearing(object? sender, EventArgs e)
    {
        if (_loaded) return;
        _loaded = true;
        await LoadAsync();
    }

    private async Task LoadAsync()
    {
        _statusLabel.Text = string.Empty;

        if (_state.CurrentUserId == null)
        {
            _statusLabel.Text = "Nicht angemeldet.";
            return;
        }

        var rec = await _supabaseService.GetMitgliedByAuthUserIdAsync(_state.CurrentUserId.Value);
        if (rec == null)
        {
            _statusLabel.Text = "Mitglied nicht gefunden.";
            return;
        }

        _member = rec;
        _state.CurrentMitgliedId = rec.Id;

        _nameLabel.Text = $"{rec.Vorname} {rec.Name}".Trim();
        _emailLabel.Text = rec.Email ?? string.Empty;

        _telefonEntry.Text = rec.Telefon ?? string.Empty;
        _handyEntry.Text = rec.Handy ?? string.Empty;

        _adresseEntry.Text = rec.Adresse ?? string.Empty;
        _plzEntry.Text = rec.Plz ?? string.Empty;
        _ortEntry.Text = rec.Ort ?? string.Empty;
    }

    private async void OnSaveClicked(object? sender, EventArgs e)
    {
        if (_member == null)
        {
            await DisplayAlertAsync("Fehler", "Mitglied ist nicht geladen.", "OK");
            return;
        }

        var telefon = (_telefonEntry.Text ?? string.Empty).Trim();
        var handy = (_handyEntry.Text ?? string.Empty).Trim();
        var adresse = (_adresseEntry.Text ?? string.Empty).Trim();
        var plz = (_plzEntry.Text ?? string.Empty).Trim();
        var ort = (_ortEntry.Text ?? string.Empty).Trim();

        var error = Validate(adresse, plz, ort, telefon, handy);
        if (!string.IsNullOrEmpty(error))
        {
            await DisplayAlertAsync("Ungültige Eingabe", error, "OK");
            return;
        }

        SetBusy(true);
        try
        {
            var ok = await _supabaseService.UpdateOwnContactAsync(_member.Id, EmptyToNull(telefon), EmptyToNull(handy), adresse, plz, ort);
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
            await DisplayAlertAsync("Fehler", ex.Message, "OK");
        }
        finally
        {
            SetBusy(false);
        }
    }

    private async void OnCheckAddressClicked(object? sender, EventArgs e)
    {
        // Stub: funktioniert auch ohne API-Key
        var adresse = (_adresseEntry.Text ?? string.Empty).Trim();
        var plz = (_plzEntry.Text ?? string.Empty).Trim();
        var ort = (_ortEntry.Text ?? string.Empty).Trim();

        if (string.IsNullOrWhiteSpace(adresse) || string.IsNullOrWhiteSpace(plz) || string.IsNullOrWhiteSpace(ort))
        {
            await DisplayAlertAsync("Hinweis", "Bitte Adresse, PLZ und Ort ausfüllen.", "OK");
            return;
        }

        var okPlz = PlzRegex.IsMatch(plz);
        await DisplayAlertAsync("Adresse prüfen", okPlz ? "Format wirkt plausibel." : "PLZ ist ungültig.", "OK");
    }

    private async Task ChangeClubAsync()
    {
        var vereinId = _vereinskontext.Aktuell?.VereinId;
        var ownerUserId = _state.CurrentUserId;
        int pendingPhotoCount;
        try
        {
            pendingPhotoCount = vereinId.HasValue && ownerUserId.HasValue
                ? _pendingPhotoQueue.CountOpenForOwner(vereinId.Value, ownerUserId.Value)
                : 0;
        }
        catch (IOException)
        {
            await DisplayAlertAsync("Foto-Warteschlange", "Lokale Foto-Warteschlange nicht lesbar. Bitte zuerst die Foto-Uploads prüfen; kein Vereinswechsel durchgeführt.", "OK");
            return;
        }
        var pendingPhotoHint = pendingPhotoCount > 0
            ? $"\n\nEs gibt noch {pendingPhotoCount} eigene lokale Foto-Upload{(pendingPhotoCount == 1 ? string.Empty : "s")}. Sie bleiben diesem Benutzer und Verein zugeordnet, werden nach dem Wechsel aber nicht automatisch hochgeladen."
            : string.Empty;
        var confirmed = await DisplayAlertAsync(
            "Verein wechseln",
            "Du wirst abgemeldet. Die Vereinszuordnung und lokale Anmeldedaten werden auf diesem Gerät gelöscht. Danach die App erneut öffnen und die neue Vereins-ID eingeben." + pendingPhotoHint,
            "Abmelden und wechseln",
            "Abbrechen");
        if (confirmed && Application.Current is App app)
            await app.WechselVereinAsync();
    }

    private static string? Validate(string adresse, string plz, string ort, string telefon, string handy)
    {
        if (string.IsNullOrWhiteSpace(adresse)) return "Adresse ist Pflicht.";
        if (string.IsNullOrWhiteSpace(plz)) return "PLZ ist Pflicht.";
        if (!PlzRegex.IsMatch(plz)) return "PLZ muss 5-stellig sein (Regex ^\\d{5}$).";
        if (string.IsNullOrWhiteSpace(ort)) return "Ort ist Pflicht.";

        if (!IsValidPhone(telefon)) return "Telefon ist nicht plausibel.";
        if (!IsValidPhone(handy)) return "Handy ist nicht plausibel.";

        return null;
    }

    private static bool IsValidPhone(string value)
    {
        value = (value ?? string.Empty).Trim();
        if (string.IsNullOrEmpty(value)) return true; // optional

        // erlaubte Zeichen: Ziffern + Leerzeichen + + / - ( )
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

    private void SetBusy(bool busy)
    {
        _saveButton.IsEnabled = !busy;
        _checkAddressButton.IsEnabled = !busy;
        if (!busy)
            UpdateAuthUiState();
        else
            SetAuthControlsEnabled(false);
    }

    private void SetAuthBusy(bool busy)
    {
        _isAuthBusy = busy;
        UpdateAuthUiState();
    }

    private void UpdateAuthUiState()
    {
        _emailOtpSection.IsVisible = _isEmailOtpRequested;
        SetAuthControlsEnabled(!_isAuthBusy);
    }

    private void SetAuthControlsEnabled(bool enabled)
    {
        _newEmailEntry.IsEnabled = enabled;
        _emailOtpEntry.IsEnabled = enabled && _isEmailOtpRequested;
        _requestEmailCodeButton.IsEnabled = enabled;
        _verifyEmailCodeButton.IsEnabled = enabled && _isEmailOtpRequested;
        _resetPasswordButton.IsEnabled = enabled;
    }
}
