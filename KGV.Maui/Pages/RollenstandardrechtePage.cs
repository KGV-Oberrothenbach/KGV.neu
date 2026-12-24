using System;
using System.Collections.Generic;
using System.Linq;
using System.Reflection;
using System.Threading.Tasks;
using KGV.Core.Interfaces;
using KGV.Core.Security;
using Microsoft.Maui;
using Microsoft.Maui.Controls;
using Microsoft.Maui.Graphics;
using Newtonsoft.Json;
using Supabase;

namespace KGV.Maui.Pages;

public sealed class RollenstandardrechtePage : ContentPage
{
    public sealed class Cell
    {
        [JsonProperty("rollentyp")] public string Rollentyp { get; set; } = "";
        [JsonProperty("rollencode")] public string Rollencode { get; set; } = "";
        [JsonProperty("rollentitel")] public string Rollentitel { get; set; } = "";
        [JsonProperty("code")] public string Code { get; set; } = "";
        [JsonProperty("gruppe")] public string Gruppe { get; set; } = "";
        [JsonProperty("titel")] public string Titel { get; set; } = "";
        [JsonProperty("erlaubt")] public bool Erlaubt { get; set; }
        [JsonProperty("editierbar")] public bool Editierbar { get; set; }
    }
    private static readonly (string Type, string Code, string Title)[] Roles =
    {
        ("hauptrolle", "mitglied", "Mitglied"),
        ("hauptrolle", "bauausschuss", "Bauausschuss"),
        ("hauptrolle", "vorstand", "Vorstand"),
        ("hauptrolle", "vorstand_schriftfuehrer", "Schriftführer"),
        ("hauptrolle", "vorstand_kassenwart", "Kassenwart"),
        ("zusatzrolle", "wertermittlung", "Wertermittlung"),
        ("zusatzrolle", "admin", "Admin"),
    };
    private static readonly string[] Groups = { "Mitglieder & Mitgliedschaft", "Parzellen, Pacht & Wertermittlung", "Zähler & Ablesungen", "Finanzen & Jahresabschluss", "Arbeitsstunden & Arbeitseinsätze", "Dokumente & Vorlagen", "Verträge, Vorgänge & Kommunikation", "Vereinsorganisation", "Auswertungen & Export", "Benutzer & Systemsicherheit" };
    private static readonly HashSet<string> KnownCodes = typeof(FachrechteV2).GetFields(BindingFlags.Public | BindingFlags.Static)
        .Where(f => f.IsLiteral && f.FieldType == typeof(string)).Select(f => (string)f.GetRawConstantValue()!).ToHashSet(StringComparer.Ordinal);
    private readonly ISupabaseClientFactory _factory;
    private readonly Entry _reason = new() { Placeholder = "Begründung hier eingeben", MaxLength = 250 };
    private readonly Button _save = new() { Text = "Alle Änderungen speichern" };
    private readonly Label _pendingStatus = new() { LineBreakMode = LineBreakMode.WordWrap };
    private readonly Dictionary<Cell, bool> _pending = new();
    private readonly Label _status = new() { LineBreakMode = LineBreakMode.WordWrap };
    private readonly Button _reload = new() { Text = "Aktualisieren" };
    private readonly ScrollView _matrix = new() { Orientation = ScrollOrientation.Both };
    private readonly List<(Button Button, Cell Cell)> _buttons = new();
    private bool _canManage, _busy;

    public RollenstandardrechtePage(ISupabaseClientFactory factory)
    {
        _factory = factory;
        Title = "Rollenstandardrechte";
        _reload.Clicked += async (_, _) =>
        {
            if (_pending.Count == 0 || await DisplayAlertAsync("Aktualisieren", "Ungespeicherte Änderungen verwerfen?", "Verwerfen", "Abbrechen"))
                await LoadAsync();
        };
        _save.Clicked += async (_, _) => await SaveAsync();
        _reason.TextChanged += (_, _) => UpdateControls();
        var header = new VerticalStackLayout { Spacing = 6, Children = {
            new Label { Text = "Benutzer & Rechte", FontSize = 14 },
            new Label { Text = "Rollenstandardrechte", FontSize = 23, FontAttributes = FontAttributes.Bold },
            new Label { Text = "55 Fachrechte · 7 Rollen. Begründung eingeben, Fachrechte auswählen und unten einmal speichern. Gespeicherte Änderungen gelten für alle Benutzer der Rolle. Gesperrte Systemrechte bleiben unverändert.", LineBreakMode = LineBreakMode.WordWrap },
            new Label { Text = "Begründung für alle Änderungen (Pflichtfeld)", FontAttributes = FontAttributes.Bold },
            new Border { Stroke = Colors.Gray, StrokeThickness = 2, Padding = 6, Content = _reason },
            new Label { Text = "Mindestens 3 Zeichen", FontSize = 12 },
            _reload } };
        SemanticProperties.SetDescription(_reason, "Begründung für alle Änderungen, Pflichtfeld");
        var layout = new Grid { Padding = 12, RowSpacing = 8 };
        layout.RowDefinitions.Add(new RowDefinition(GridLength.Auto));
        layout.RowDefinitions.Add(new RowDefinition(GridLength.Star));
        layout.RowDefinitions.Add(new RowDefinition(GridLength.Auto));
        layout.Children.Add(header);
        Grid.SetRow(_matrix, 1); layout.Children.Add(_matrix);
        var footer = new VerticalStackLayout { Spacing = 4, Children = { _pendingStatus, _status, _save } };
        Grid.SetRow(footer, 2); layout.Children.Add(footer);
        Content = layout;
        UpdateControls();
    }

    protected override async void OnAppearing() { base.OnAppearing(); if (_pending.Count == 0) await LoadAsync(); }
    private void UpdateControls()
    {
        _reload.IsEnabled = !_busy;
        _reason.IsEnabled = _canManage && !_busy;
        var validReason = (_reason.Text?.Trim().Length ?? 0) >= 3;
        foreach (var pair in _buttons)
        {
            pair.Button.IsEnabled = !_busy && _canManage && pair.Cell.Editierbar && validReason;
            var draft = _pending.TryGetValue(pair.Cell, out var value);
            pair.Button.Text = ((draft ? value : pair.Cell.Erlaubt) ? "Ja" : "Nein") + (pair.Cell.Editierbar ? "" : " 🔒") + (draft ? " *" : "");
            pair.Button.BorderWidth = draft ? 2 : 0;
            pair.Button.BorderColor = draft ? Colors.Goldenrod : Colors.Transparent;
        }
        _pendingStatus.Text = _pending.Count == 0 ? "Keine ungespeicherten Änderungen" : $"{_pending.Count} ungespeicherte Änderungen (*)";
        _save.IsVisible = _canManage;
        _save.IsEnabled = !_busy && _canManage && validReason && _pending.Count > 0;
    }
    private async Task LoadAsync()
    {
        if (_busy) return;
        _busy = true; _canManage = false; _pending.Clear(); _buttons.Clear(); _matrix.Content = null; UpdateControls();
        try
        {
            Client client = await _factory.CreateAsync();
            var rows = await client.Rpc<Cell[]>("ap02_list_role_defaults", new { });
            if (rows == null || rows.Length != 385 || KnownCodes.Count != 55 || rows.Any(c => c == null || !Roles.Any(r => r.Type == c.Rollentyp && r.Code == c.Rollencode) || !KnownCodes.Contains(c.Code) || c.Gruppe.Length != 1 || c.Gruppe[0] < 'A' || c.Gruppe[0] > 'J') || rows.Select(c => (c.Rollentyp,c.Rollencode,c.Code)).Distinct().Count() != 385)
                throw new InvalidOperationException("Unvollständige oder ungültige Rollenstandardmatrix.");
            _canManage = await client.Rpc<bool>("ap02_can_manage_rights", new { });
            Render(rows);
            _status.Text = _canManage ? "Begründung eingeben, Änderungen auswählen und gemeinsam speichern." : "Nur Lesezugriff.";
        }
        catch (Exception ex) { _canManage = false; _matrix.Content = null; _buttons.Clear(); _status.Text = "Matrix konnte nicht geladen werden: " + ex.Message; }
        finally { _busy = false; UpdateControls(); }
    }
    private void Render(Cell[] cells)
    {
        var grid = new Grid { ColumnSpacing = 5, RowSpacing = 4, Padding = 4 };
        grid.ColumnDefinitions.Add(new ColumnDefinition(new GridLength(245)));
        foreach (var role in Roles) grid.ColumnDefinitions.Add(new ColumnDefinition(new GridLength(112)));
        int row = 0;
        void Add(View view, int col, int span = 1) { Grid.SetRow(view,row); Grid.SetColumn(view,col); Grid.SetColumnSpan(view,span); grid.Children.Add(view); }
        void NewRow() => grid.RowDefinitions.Add(new RowDefinition(GridLength.Auto));
        NewRow(); Add(new Label { Text = "Fachrecht", FontAttributes = FontAttributes.Bold },0); Add(new Label { Text = "Hauptrollen", FontAttributes = FontAttributes.Bold },1,5); Add(new Label { Text = "Zusatzrollen", FontAttributes = FontAttributes.Bold },6,2);
        row++; NewRow();
        for (int i = 0; i < Roles.Length; i++) Add(new Label { Text = Roles[i].Title, FontAttributes = FontAttributes.Bold, HorizontalTextAlignment = TextAlignment.Center },i+1);
        var map = cells.ToDictionary(c => (c.Rollentyp,c.Rollencode,c.Code));
        var rights = cells.Where(c => c.Rollentyp == Roles[0].Type && c.Rollencode == Roles[0].Code);
        for (int g = 0; g < Groups.Length; g++)
        {
            var group = ((char)('A'+g)).ToString(); row++; NewRow();
            Add(new Label { Text = group + " · " + Groups[g], FontAttributes = FontAttributes.Bold, Margin = new Thickness(0,8,0,2) },0,8);
            foreach (var right in rights.Where(c => c.Gruppe == group).OrderBy(c => c.Code))
            {
                row++; NewRow(); Add(new Label { Text = right.Titel + "\n" + right.Code, FontSize = 12, LineBreakMode = LineBreakMode.WordWrap },0);
                for (int i = 0; i < Roles.Length; i++)
                {
                    var cell = map[(Roles[i].Type,Roles[i].Code,right.Code)];
                    var button = new Button { Text = (cell.Erlaubt ? "Ja" : "Nein") + (cell.Editierbar ? "" : " 🔒"), FontSize = 12, Padding = new Thickness(4), MinimumHeightRequest = 40 };
                    SemanticProperties.SetDescription(button, right.Titel + " – " + Roles[i].Title);
                    button.Clicked += (_, _) => Change(cell);
                    _buttons.Add((button,cell)); Add(button,i+1);
                }
            }
        }
        _matrix.Content = grid;
    }
    private void Change(Cell cell)
    {
        if (_busy || !_canManage || !cell.Editierbar || (_reason.Text?.Trim().Length ?? 0) < 3) return;
        if (!_pending.Remove(cell)) _pending.Add(cell, !cell.Erlaubt);
        _status.Text = "";
        UpdateControls();
    }

    private async Task SaveAsync()
    {
        var reason = _reason.Text?.Trim() ?? "";
        if (_busy || !_canManage || reason.Length < 3 || _pending.Count == 0) return;
        var changes = _pending.Select(pair => new {
            rollentyp = pair.Key.Rollentyp, rollencode = pair.Key.Rollencode, fachrecht = pair.Key.Code,
            erlaubt = pair.Value, erwartet = pair.Key.Erlaubt
        }).ToArray();
        _busy = true; UpdateControls();
        try
        {
            var client = await _factory.CreateAsync();
            await client.Rpc("ap02_set_role_defaults", new { p_aenderungen = changes, p_grund = reason });
            _pending.Clear();
            _reason.Text = "";
        }
        catch (Exception ex)
        {
            _status.Text = "Speichern fehlgeschlagen: " + ex.Message;
            return;
        }
        finally { _busy = false; UpdateControls(); }
        await LoadAsync();
        _status.Text = $"{changes.Length} Änderungen gespeichert und protokolliert.";
        if (Application.Current is App app) await app.RefreshFachrechteAfterAdministrationAsync();
    }
}
