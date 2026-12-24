using KGV.Core.Interfaces;
using KGV.Core.Models;
using KGV.Core.Security;
using KGV.Maui.State;
using Microsoft.Maui;
using Microsoft.Maui.Controls;
using Microsoft.Maui.Graphics;

namespace KGV.Maui.Pages;

public sealed class MyArbeitsstundenPage : ContentPage
{
    private readonly ISupabaseService _supabaseService;
    private readonly UserContextState _state;
    private readonly MemberContextState _memberContextState;

    private bool _isLoading;
    private bool _loadScheduled;
    private bool _isNavigating;

    private readonly CollectionView _list;
    private readonly Label _status;
    private readonly Label _summarySaisonLabel;
    private readonly Label _summarySollLabel;
    private readonly Label _summaryGeleistetLabel;
    private readonly Label _summaryOffenLabel;
    private readonly Label _summaryWartungsvertragGutschriftLabel;
    private readonly Label _summaryEuroProFehlstundeLabel;
    private readonly Label _summaryFehlbetragLabel;
    private readonly Label _summaryStatusLabel;
    private readonly Button _newButton;

    private readonly List<MemberOption> _options = new();
    private readonly List<ArbeitsstundeDTO> _items = new();

    public MyArbeitsstundenPage(ISupabaseService supabaseService, UserContextState state, MemberContextState memberContextState)
    {
        _supabaseService = supabaseService;
        _state = state;
        _memberContextState = memberContextState;

        Title = "Meine Arbeitsstunden";

        _status = new Label { TextColor = Colors.DarkSlateBlue, LineBreakMode = LineBreakMode.WordWrap };

        _summarySaisonLabel = new Label { FontSize = 12, TextColor = Colors.Gray };
        _summarySollLabel = new Label { FontSize = 24, FontAttributes = FontAttributes.Bold, HorizontalTextAlignment = TextAlignment.Center };
        _summaryGeleistetLabel = new Label { FontSize = 24, FontAttributes = FontAttributes.Bold, HorizontalTextAlignment = TextAlignment.Center };
        _summaryOffenLabel = new Label { FontSize = 24, FontAttributes = FontAttributes.Bold, HorizontalTextAlignment = TextAlignment.Center };
        _summaryWartungsvertragGutschriftLabel = new Label { FontSize = 20, FontAttributes = FontAttributes.Bold, HorizontalTextAlignment = TextAlignment.Center };
        _summaryEuroProFehlstundeLabel = new Label { FontSize = 20, FontAttributes = FontAttributes.Bold, HorizontalTextAlignment = TextAlignment.Center };
        _summaryFehlbetragLabel = new Label { FontSize = 20, FontAttributes = FontAttributes.Bold, HorizontalTextAlignment = TextAlignment.Center };
        _summaryStatusLabel = new Label { TextColor = Colors.DarkSlateBlue, LineBreakMode = LineBreakMode.WordWrap };

        _newButton = new Button { Text = "Neu erfassen" };
        _newButton.Clicked += async (_, _) => await Shell.Current.GoToAsync(nameof(ArbeitsstundenEditorPage));

        _list = new CollectionView
        {
            SelectionMode = SelectionMode.Single,
            ItemsSource = _items,
            EmptyView = new Label
            {
                Text = "Aktuell liegen noch keine eigenen Arbeitsstunden vor.",
                TextColor = Colors.Gray
            },
            ItemTemplate = new DataTemplate(() =>
            {
                var title = new Label { FontAttributes = FontAttributes.Bold };
                title.SetBinding(Label.TextProperty, new Binding(path: ".", converter: new ArbeitsstundeTitleConverter()));

                var sub = new Label { FontSize = 12, TextColor = Colors.Gray, LineBreakMode = LineBreakMode.WordWrap };
                sub.SetBinding(Label.TextProperty, new Binding(path: ".", converter: new ArbeitsstundeSubConverter()));

                var access = new Label { FontSize = 12, TextColor = Colors.DarkSlateBlue };
                access.SetBinding(Label.TextProperty, new Binding(path: ".", converter: new ArbeitsstundeAccessConverter()));

                return new Border
                {
                    Stroke = Colors.LightGray,
                    Padding = 12,
                    Margin = new Thickness(0, 0, 0, 8),
                    Content = new VerticalStackLayout
                    {
                        Spacing = 4,
                        Children = { title, sub, access }
                    }
                };
            })
        };
        _list.SelectionChanged += OnSelectionChanged;

        Content = new ScrollView
        {
            Content = new VerticalStackLayout
            {
                Padding = 24,
                Spacing = 12,
                Children =
                {
                    new Label { Text = "Pflichtstunden-Überblick", FontAttributes = FontAttributes.Bold },
                    _summarySaisonLabel,
                    new Grid
                    {
                        ColumnDefinitions = new ColumnDefinitionCollection
                        {
                            new ColumnDefinition(GridLength.Star),
                            new ColumnDefinition(GridLength.Star),
                            new ColumnDefinition(GridLength.Star)
                        },
                        RowDefinitions = new RowDefinitionCollection
                        {
                            new RowDefinition(GridLength.Auto),
                            new RowDefinition(GridLength.Auto)
                        },
                        ColumnSpacing = 12,
                        RowSpacing = 12,
                        Children =
                        {
                            CreateSummaryCard("Soll", _summarySollLabel, 0, 0),
                            CreateSummaryCard("Geleistet", _summaryGeleistetLabel, 1, 0),
                            CreateSummaryCard("Offen", _summaryOffenLabel, 2, 0),
                            CreateSummaryCard("WV-Gutschrift", _summaryWartungsvertragGutschriftLabel, 2, 1),
                            CreateSummaryCard("Euro je Fehlstunde", _summaryEuroProFehlstundeLabel, 0, 1),
                            CreateSummaryCard("Fehlbetrag", _summaryFehlbetragLabel, 1, 1)
                        }
                    },
                    _summaryStatusLabel,
                    _decisionButton,
                    new Label
                    {
                        Text = "Die Übersicht bleibt bewusst ruhig. Erfassen und Bearbeiten öffnen als eigener mobiler Schritt statt im selben Sammelformular.",
                        TextColor = Colors.Gray,
                        LineBreakMode = LineBreakMode.WordWrap
                    },
                    _newButton,
                    _status,
                    new Label { Text = "Vorhandene Arbeitsstunden", FontAttributes = FontAttributes.Bold },
                    _list
                }
            }
        };

        Appearing += OnAppearing;
    }

    private void OnAppearing(object? sender, EventArgs e)
    {
        if (_isLoading || _loadScheduled)
            return;

        _loadScheduled = true;
        Dispatcher.Dispatch(async () =>
        {
            await Task.Yield();
            _loadScheduled = false;
            await RefreshAsync();
        });
    }

    private async Task RefreshAsync()
    {
        if (_isLoading)
            return;

        _isLoading = true;
        _status.Text = "Daten werden geladen.";
        _newButton.IsEnabled = false;
        try
        {
            var contextMemberId = GetContextMemberId();
            if (!contextMemberId.HasValue)
            {
                _status.Text = "Mitgliedskontext fehlt.";
                return;
            }

            await EnsureOptionsAsync();
            await LoadSummaryAsync();
            await LoadListAsync();
            if (_status.Text == "Daten werden geladen.")
                _status.Text = string.Empty;
        }
        finally
        {
            _newButton.IsEnabled = true;
            _isLoading = false;
        }
    }

    private async Task EnsureOptionsAsync()
    {
        _options.Clear();

        var contextMemberId = GetContextMemberId();
        if (!contextMemberId.HasValue)
            return;

        var mainId = contextMemberId.Value;
        var selectedMember = _memberContextState.SelectedMember;
        var useSelectedMemberContext = (PermissionChecks.CanReadWorkHours(_state.CurrentUserContext) || PermissionChecks.CanEditWorkHours(_state.CurrentUserContext))
            && selectedMember?.Id is > 0;

        var mainLabel = useSelectedMemberContext && selectedMember?.IstHauptmitglied == false
            ? "Ausgewähltes Mitglied"
            : "Hauptmitglied";

        _options.Add(new MemberOption(mainId, mainLabel));

        var allowNebenmitglied = !useSelectedMemberContext || selectedMember?.IstHauptmitglied != false;
        if (allowNebenmitglied)
        {
            var neben = await _supabaseService.GetNebenmitgliedByHauptmitgliedIdAsync(mainId);
            if (neben != null)
                _options.Add(new MemberOption(neben.Id, $"Nebenmitglied: {neben.Name} {neben.Vorname}".Trim()));
        }
    }

    private async Task LoadSummaryAsync()
    {
        var contextMemberId = GetContextMemberId();
        if (!contextMemberId.HasValue)
        {
            SetSummary(null);
            return;
        }

        var summary = await _supabaseService.GetPflichtstundenUebersichtForMitgliedAsync(contextMemberId.Value);
        SetSummary(summary);
    }

    private async Task LoadListAsync()
    {
        _items.Clear();

        var ids = _options.Select(o => o.MitgliedId).Distinct().ToArray();
        var list = await _supabaseService.GetArbeitsstundenAsync(ids);

        foreach (var a in list.OrderByDescending(x => x.Datum).ThenByDescending(x => x.Id))
            _items.Add(a);

        _list.ItemsSource = null;
        _list.ItemsSource = _items;
        _list.SelectedItem = null;
    }

    private async void OnSelectionChanged(object? sender, SelectionChangedEventArgs e)
    {
        var selected = e.CurrentSelection?.FirstOrDefault() as ArbeitsstundeDTO;
        if (selected == null)
            return;

        if (_isNavigating)
        {
            _list.SelectedItem = null;
            return;
        }

        _isNavigating = true;
        _list.SelectedItem = null;
        try
        {
            await Shell.Current.GoToAsync($"{nameof(ArbeitsstundenEditorPage)}?entryId={selected.Id}");
        }
        finally
        {
            _isNavigating = false;
        }
    }

    private readonly Button _decisionButton = new() { IsVisible = false };

    private async void SaveDecision(object? sender, EventArgs args)
    {
        if (_decisionButton.BindingContext is not PflichtstundenUebersichtRecord row ||
            row.SaisonJahr is not int year || GetContextMemberId() != row.MitgliedId) return;
        _decisionButton.IsEnabled = false;
        try
        {
            var action = row.Regelgrund == "Vorstandsbeschluss"
                ? await DisplayActionSheetAsync($"Befreiung {year}", "Abbrechen", null, "ändern", "widerrufen")
                : "befreien";
            if (action is not ("ändern" or "widerrufen" or "befreien")) return;
            decimal? sollstunden = null;
            if (action != "widerrufen")
            {
                var sollInput = await DisplayPromptAsync($"Pflichtstunden {year}", "Neue Sollstunden (0 = vollständige Befreiung)", "Weiter", "Abbrechen",
                    initialValue: (row.PflichtstundenSoll ?? 0).ToString("0.##", System.Globalization.CultureInfo.CurrentCulture), keyboard: Keyboard.Numeric);
                if (sollInput is null) return;
                if (!decimal.TryParse(sollInput.Trim().Replace(',', '.'), System.Globalization.NumberStyles.AllowDecimalPoint,
                    System.Globalization.CultureInfo.InvariantCulture, out var value) || value < 0 || decimal.Round(value, 2) != value)
                {
                    await DisplayAlertAsync("Sollstunden", "Bitte gültige Sollstunden mit höchstens zwei Nachkommastellen eingeben.", "OK");
                    return;
                }
                sollstunden = value;
            }
            var input = await DisplayPromptAsync($"Vorstandsbeschluss {year}", "Beschlussdatum (TT.MM.JJJJ)", "Weiter", "Abbrechen");
            if (input is null) return;
            if (!DateTime.TryParseExact(input.Trim(), "dd.MM.yyyy", System.Globalization.CultureInfo.InvariantCulture,
                System.Globalization.DateTimeStyles.None, out var date) || date > DateTime.Today)
            {
                await DisplayAlertAsync("Beschlussdatum", "Bitte ein gültiges Datum bis heute eingeben.", "OK");
                return;
            }
            var reason = await DisplayPromptAsync($"Pflichtstunden {year}", "Begründung", "Weiter", "Abbrechen", maxLength: 500);
            if (string.IsNullOrWhiteSpace(reason)) return;
            if (!await DisplayAlertAsync("Beschluss speichern", $"Saison {year} – {action}?\n{(sollstunden.HasValue ? $"Neue Sollstunden: {sollstunden:0.##} h\n" : "")}{date:dd.MM.yyyy} · {reason}", "Speichern", "Abbrechen")) return;
            if (GetContextMemberId() != row.MitgliedId || _decisionButton.BindingContext != row) return;
            if (!await _supabaseService.SaveDutyDecisionAsync(row.MitgliedId, year, action,
                date.ToString("yyyy-MM-dd", System.Globalization.CultureInfo.InvariantCulture), reason.Trim(), sollstunden))
            {
                await LoadSummaryAsync();
                await DisplayAlertAsync("Pflichtstunden", "Speicherung nicht bestätigt. Der aktuelle Stand wurde neu geladen.", "OK");
                return;
            }
            await LoadSummaryAsync();
        }
        catch (Exception)
        {
            await DisplayAlertAsync("Pflichtstunden", "Speicherstand unklar. Bitte die Seite erneut öffnen.", "OK");
        }
        finally { _decisionButton.IsEnabled = true; }
    }

    private void SetSummary(PflichtstundenUebersichtRecord? summary)
    {
        _decisionButton.BindingContext = summary;
        _decisionButton.IsVisible = summary?.SaisonJahr is > 0 && summary.MitgliedId == summary.HauptmitgliedId
            && _memberContextState.SelectedMember?.Id == summary.MitgliedId
            && PermissionChecks.CanEditWorkHours(_state.CurrentUserContext)
            && PermissionChecks.CanApproveWorkHours(_state.CurrentUserContext);
        _decisionButton.Text = summary?.Regelgrund == "Vorstandsbeschluss"
            ? "Sollstundenbeschluss ändern oder widerrufen" : "Sollstunden per Beschluss festlegen";
        _decisionButton.Clicked -= SaveDecision;
        _decisionButton.Clicked += SaveDecision;
        _summarySaisonLabel.Text = summary?.SaisonJahr is > 0
            ? $"Saison {summary.SaisonJahr}"
            : "Aktuell keine Pflichtstundenübersicht verfügbar";

        _summarySollLabel.Text = FormatHours(summary?.PflichtstundenSoll);
        _summaryGeleistetLabel.Text = FormatHours(summary?.GeleisteteStunden);
        _summaryOffenLabel.Text = FormatHours(summary?.OffeneStunden);
        _summaryWartungsvertragGutschriftLabel.Text = summary?.IstBefreit == true ? "–" : FormatHours(summary?.WartungsvertragGutschriftStunden);
        _summaryEuroProFehlstundeLabel.Text = FormatCurrency(summary?.EuroProFehlstunde);
        _summaryFehlbetragLabel.Text = FormatCurrency(summary?.Fehlbetrag);
        _summaryStatusLabel.Text = BuildSummaryStatus(summary);
    }

    private static Border CreateSummaryCard(string title, Label valueLabel, int column, int row)
    {
        var titleLabel = new Label
        {
            Text = title,
            FontSize = 12,
            TextColor = Colors.Gray,
            HorizontalTextAlignment = TextAlignment.Center
        };

        var stack = new VerticalStackLayout
        {
            Spacing = 4,
            Children = { titleLabel, valueLabel }
        };

        var border = new Border
        {
            Stroke = Colors.LightGray,
            Padding = 12,
            Content = stack
        };

        Grid.SetColumn(border, column);
        Grid.SetRow(border, row);
        return border;
    }

    private static string FormatHours(decimal? value)
    {
        return value.HasValue
            ? value.Value.ToString("0.##", System.Globalization.CultureInfo.CurrentCulture)
            : "–";
    }

    private static string FormatCurrency(decimal? value)
    {
        return value.HasValue
            ? value.Value.ToString("C", System.Globalization.CultureInfo.GetCultureInfo("de-DE"))
            : "–";
    }

    private static string BuildSummaryStatus(PflichtstundenUebersichtRecord? summary)
    {
        if (summary == null)
            return string.Empty;

        var notes = new List<string>();
        if (summary.IstBefreit)
            notes.Add(string.IsNullOrWhiteSpace(summary.Regelgrund) ? "Von Pflichtstunden befreit." : $"Von Pflichtstunden befreit: {summary.Regelgrund}");
        else if (!string.IsNullOrWhiteSpace(summary.Regelgrund))
            notes.Add($"Regelgrund: {summary.Regelgrund}");
        if (summary.HatWartungsvertrag)
            notes.Add("Ein Wartungsvertrag ist berücksichtigt.");
        if (!summary.IstBefreit && summary.WartungsvertragGutschriftStunden > 0)
            notes.Add($"WV-Gutschrift: {FormatHours(summary.WartungsvertragGutschriftStunden)} h.");
        if (summary.Altersbefreit)
            notes.Add("Altersbefreiung ist berücksichtigt.");
        if (summary.EintrittImSaisonjahr)
            notes.Add("Eintritt im Saisonjahr ist berücksichtigt.");
        if (summary.EintrittZweitesHalbjahr)
            notes.Add("Eintritt im zweiten Halbjahr ist berücksichtigt.");

        return string.Join(" ", notes);
    }

    private int? GetContextMemberId()
    {
        if (PermissionChecks.CanReadWorkHours(_state.CurrentUserContext) || PermissionChecks.CanEditWorkHours(_state.CurrentUserContext))
        {
            var selectedId = _memberContextState.SelectedMember?.Id;
            if (selectedId is > 0)
                return selectedId.Value;
        }

        return _state.CurrentMitgliedId is > 0 and <= int.MaxValue
            ? (int)_state.CurrentMitgliedId.Value
            : null;
    }

    private sealed record MemberOption(int MitgliedId, string Display);

    private sealed class ArbeitsstundeTitleConverter : IValueConverter
    {
        public object? Convert(object? value, Type targetType, object? parameter, System.Globalization.CultureInfo culture)
        {
            if (value is not ArbeitsstundeDTO a) return string.Empty;
            return $"{a.Datum:dd.MM.yyyy} – {a.Stunden:0.##}h";
        }

        public object? ConvertBack(object? value, Type targetType, object? parameter, System.Globalization.CultureInfo culture) => throw new NotSupportedException();
    }

    private sealed class ArbeitsstundeSubConverter : IValueConverter
    {
        public object? Convert(object? value, Type targetType, object? parameter, System.Globalization.CultureInfo culture)
        {
            if (value is not ArbeitsstundeDTO a) return string.Empty;
            var who = $"{a.Nachname} {a.Vorname}".Trim();
            var description = string.IsNullOrWhiteSpace(a.Beschreibung) ? "ohne Beschreibung" : a.Beschreibung.Trim();
            return string.IsNullOrWhiteSpace(who) ? description : $"{who}: {description}";
        }

        public object? ConvertBack(object? value, Type targetType, object? parameter, System.Globalization.CultureInfo culture) => throw new NotSupportedException();
    }

    private sealed class ArbeitsstundeAccessConverter : IValueConverter
    {
        public object? Convert(object? value, Type targetType, object? parameter, System.Globalization.CultureInfo culture)
        {
            if (value is not ArbeitsstundeDTO a) return string.Empty;
            return a.Freigegeben
                ? "Freigegeben – öffnet nur als Ansicht"
                : "Noch nicht freigegeben – öffnet zur Bearbeitung";
        }

        public object? ConvertBack(object? value, Type targetType, object? parameter, System.Globalization.CultureInfo culture) => throw new NotSupportedException();
    }
}
