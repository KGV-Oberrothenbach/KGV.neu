using KGV.Core.Interfaces;
using KGV.Core.Models;
using KGV.Core.Security;
using KGV.Maui.Pages;
using KGV.Maui.Services.Diagnostics;
using KGV.Maui.Services.PendingPhotos;
using KGV.Maui.State;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Maui;
using Microsoft.Maui.ApplicationModel;
using Microsoft.Maui.Controls;
using Microsoft.Maui.Graphics;

namespace KGV.Maui;

public sealed class AdminShell : Shell, IAppShellInitializer
{
    private readonly IServiceProvider _services;
    private readonly UserContextState _userContextState;
    private readonly MemberContextState _memberContextState;
    private readonly PendingPhotoMenuState _pendingPhotoMenuState;
    private bool _menuBuilt;

    private FlyoutItem? _pendingPhotoUploadsItem;
    private FlyoutItem? _workhoursReviewItem;
    private FlyoutItem? _memberDetailsItem;
    private FlyoutItem? _memberDocumentsItem;
    private FlyoutItem? _memberProtokolleItem;
    private FlyoutItem? _memberWartungsvertraegeItem;
    private FlyoutItem? _memberNebenmitgliedItem;
    private FlyoutItem? _memberGardensItem;
    private FlyoutItem? _memberAdminMenuItem;
    private FlyoutItem? _memberWorkhoursItem;
    private string? _expandedNormalGroup;
    private bool _backNavigationInProgress;
    private bool _exitConfirmationInProgress;
    private string? _preferredStartupRoute;
    private bool _loadedInitializationScheduled;

    public AdminShell(IServiceProvider services, UserContextState userContextState, MemberContextState memberContextState, PendingPhotoMenuState pendingPhotoMenuState)
    {
        _services = services;
        _userContextState = userContextState;
        _memberContextState = memberContextState;
        _pendingPhotoMenuState = pendingPhotoMenuState;

        FlyoutBehavior = FlyoutBehavior.Flyout;
        BindingContext = memberContextState;
        Loaded += (_, _) =>
        {
            if (_loadedInitializationScheduled)
                return;

            _loadedInitializationScheduled = true;
            Dispatcher.Dispatch(async () =>
            {
                try
                {
                    await Task.Yield();
                    ClearImplicitOwnMemberContext();
                    BuildMenu();
                    EnsureActiveRouteAfterLoad();
                    await RefreshPendingPhotoUploadsMenu();
                    await RefreshWorkhoursReviewMenuAsync();
                }
                finally
                {
                    _loadedInitializationScheduled = false;
                }
            });
        };
        memberContextState.Changed += (_, _) => RefreshMemberContextMenu(memberContextState);
    }

    public void SetPreferredStartupRoute(string? route)
    {
        _preferredStartupRoute = route;
    }

    protected override bool OnBackButtonPressed()
    {
        AppFileLog.Info("KGV.Navigation", $"AdminShell.OnBackButtonPressed erreicht. Route={ShellNavigationHelper.GetActiveShellContentRoute(this) ?? "<none>"}");

        if (_backNavigationInProgress)
            return true;

        if (ShellNavigationHelper.ShouldSuppressBackNavigation())
            return true;

        if (ShellNavigationHelper.IsOnShellContentRoot(this, "home"))
        {
            if (_exitConfirmationInProgress)
                return true;

            _exitConfirmationInProgress = true;
            MainThread.BeginInvokeOnMainThread(async () =>
            {
                try
                {
                    var confirmExit = await DisplayAlertAsync("App beenden", "Soll die App wirklich beendet werden?", "Beenden", "Abbrechen");
                    if (!confirmExit)
                        return;

                    AppFileLog.Info("KGV.Navigation", "AdminShell.Zurück auf Startseite bestätigt App-Beenden.");
                    Application.Current?.Quit();
                }
                catch (Exception ex)
                {
                    AppFileLog.Warning("KGV.Navigation", $"AdminShell.Beenden-Rückfrage fehlgeschlagen: {ex.GetType().Name}: {ex.Message}");
                }
                finally
                {
                    _exitConfirmationInProgress = false;
                }
            });

            return true;
        }

        _backNavigationInProgress = true;
        MainThread.BeginInvokeOnMainThread(async () =>
        {
            try
            {
                await ShellNavigationHelper.NavigateBackAsync(this, "home");
            }
            catch (Exception ex)
            {
                AppFileLog.Warning("KGV.Navigation", $"AdminShell.System-Zurück fehlgeschlagen: {ex.GetType().Name}: {ex.Message}");
            }
            finally
            {
                _backNavigationInProgress = false;
            }
        });

        return true;
    }

    public void BuildMenu()
    {
        AppFileLog.Info("KGV.Navigation", $"AdminShell.BuildMenu aufgerufen. Items={Items.Count}, CurrentRoute={ShellNavigationHelper.GetActiveShellContentRoute(this) ?? "<none>"}.");

        if (_menuBuilt)
        {
            AppFileLog.Info("KGV.Navigation", "AdminShell.BuildMenu aktualisiert nur Sichtbarkeit/Status ohne Rebuild.");
            RefreshMemberContextMenu(BindingContext as MemberContextState);
            return;
        }

        Items.Add(CreateItem("Startseite", "home", () => _services.GetRequiredService<HomePage>()));
        Items.Add(CreateItem("Impressum", "impressum", () => _services.GetRequiredService<ImpressumPage>()));
        if (PermissionChecks.CanReadCommunicationWorkflows(_userContextState.CurrentUserContext) || PermissionChecks.CanManageCommunicationWorkflows(_userContextState.CurrentUserContext))
        {
            var communicationPages = _services.GetRequiredService<KommunikationPageFactory>();

            Items.Add(CreateManagementItem("Vorgänge",
                ("Signaturen", CommunicationAreaRoutes.Signatures, () => communicationPages.Create(CommunicationArea.Signatures)),
                ("Dokumente", CommunicationAreaRoutes.Documents, () => communicationPages.Create(CommunicationArea.Documents)),
                ("Vorstand", CommunicationAreaRoutes.Board, () => _services.GetRequiredService<MembershipBoardReviewPage>()),
                ("Mailausgang", CommunicationAreaRoutes.MailOutbox, () => communicationPages.Create(CommunicationArea.MailOutbox)),
                ("Versendet", CommunicationAreaRoutes.Sent, () => communicationPages.Create(CommunicationArea.Sent)),
                ("Druckausgabe", CommunicationAreaRoutes.Print, () => communicationPages.Create(CommunicationArea.Print)),
                ("Verlauf", CommunicationAreaRoutes.History, () => communicationPages.Create(CommunicationArea.History))));
        }
        if (PermissionChecks.HasAnyMeterAccess(_userContextState.CurrentUserContext))
        {
            Items.Add(CreateItem("Ablesung erfassen", "reading_capture", () => _services.GetRequiredService<AblesungErfassenPage>()));
            Items.Add(CreateItem("JAE erfassen", "annual_reading_capture", CreateAnnualReadingPage));
            Items.Add(CreateItem("Zählerwechsel", "meter_changes", () => _services.GetRequiredService<ZaehlerwechselPage>()));
            Items.Add(CreateItem("RFID einrichten", "rfid_setup", () => _services.GetRequiredService<RfidEinrichtenPage>()));
            Items.Add(CreateItem("Ablesungen freigeben", "reading_review", () => _services.GetRequiredService<AblesungenFreigabePage>()));

            _pendingPhotoMenuState.Refresh();
            _pendingPhotoUploadsItem = CreateItem(
                _pendingPhotoMenuState.MenuTitle,
                "photo_uploads",
                () => _services.GetRequiredService<PendingPhotoUploadsPage>());
            _pendingPhotoUploadsItem.IsVisible = _pendingPhotoMenuState.HasOpenItems;
            Items.Add(_pendingPhotoUploadsItem);
        }

        if (PermissionChecks.CanReadParzellen(_userContextState.CurrentUserContext)
            || PermissionChecks.CanManageBelegungen(_userContextState.CurrentUserContext))
            Items.Add(CreateItem("Parzellenverwaltung", "parzellen", () => _services.GetRequiredService<ParzellenPage>()));

        if (PermissionChecks.CanEditAllMembers(_userContextState.CurrentUserContext))
            Items.Add(CreateItem("Wartungsverträge", "wartungsvertraege", () => _services.GetRequiredService<WartungsvertraegePage>()));

        if (PermissionChecks.CanApproveWorkHours(_userContextState.CurrentUserContext))
        {
            _workhoursReviewItem = CreateItem("Arbeitsstunden freigeben", "workhours_review", () => _services.GetRequiredService<ArbeitsstundenReviewPage>());
            Items.Add(_workhoursReviewItem);
        }

        if (PermissionChecks.CanManageExports(_userContextState.CurrentUserContext))
            Items.Add(CreateItem("Export", "export", () => _services.GetRequiredService<ExportPage>()));

        var managementEntries = new List<(string ContentTitle, string Route, Func<Page> PageFactory)>();
        var managementContext = _userContextState.CurrentUserContext;
        if (PermissionChecks.CanManageClubSeasonConfiguration(managementContext) || managementContext?.HasFachrecht(FachrechteV2.VereinsdatenAlleLesen) == true)
            managementEntries.Add(("Saisonverwaltung", "season_management", () => _services.GetRequiredService<SaisonverwaltungPage>()));
        if (PermissionChecks.HasAnyFinanceAccess(managementContext))
            managementEntries.Add(("Jahresabschluss", "annual_closing", () => _services.GetRequiredService<JahresabschlussPage>()));
        if (PermissionChecks.CanRegisterHistoricalContracts(managementContext))
            managementEntries.Add(("Historische Verträge", "historical_contracts", () => _services.GetRequiredService<HistoricalContractRegistrationPage>()));
        if (PermissionChecks.CanManageClubConfiguration(managementContext) || managementContext?.HasFachrecht(FachrechteV2.VereinsdatenAlleLesen) == true)
            managementEntries.Add(("Vereinskonfiguration", "club_configuration", () => _services.GetRequiredService<VereinskonfigurationPage>()));
        if (PermissionChecks.CanManageClubDocuments(managementContext) || managementContext?.HasFachrecht(FachrechteV2.VereinsdatenAlleLesen) == true)
            managementEntries.Add(("Vereinsunterlagen", "club_documents", () => _services.GetRequiredService<VereinsunterlagenPage>()));
        if (PermissionChecks.CanManageClubFunctions(managementContext))
            managementEntries.Add(("Vereinsfunktionen", "club_functions", () => _services.GetRequiredService<VereinsfunktionenPage>()));
        if (PermissionChecks.CanReadRoleManagement(managementContext))
            managementEntries.Add(("Rollenstandardrechte", "role_defaults", () => new RollenstandardrechtePage(_services.GetRequiredService<ISupabaseClientFactory>())));
        foreach (var managementEntry in managementEntries)
            Items.Add(CreateItem(managementEntry.ContentTitle, managementEntry.Route, managementEntry.PageFactory));

        if (PermissionChecks.CanSearchMembers(_userContextState.CurrentUserContext))
            Items.Add(CreateItem("Mitgliedersuche", "membersearch", () => _services.GetRequiredService<MemberSearchPage>()));

       
        _memberDetailsItem = CreateItem("↳ Stammdaten", "memberdetails", () => _services.GetRequiredService<MemberDetailPage>());
        _memberDocumentsItem = CreateItem("↳ Dokumente", "member_documents", () => _services.GetRequiredService<DokumentePage>());
        _memberProtokolleItem = CreateItem("↳ Protokolle", "member_protocols", () => _services.GetRequiredService<ParzellenProtokollePage>());
        _memberWartungsvertraegeItem = CreateItem("↳ Wartungsverträge", "member_wartungsvertraege", () => _services.GetRequiredService<MemberWartungsvertraegePage>());
        _memberNebenmitgliedItem = CreateItem("↳ Nebenmitglied", "member_nebenmitglied", () => _services.GetRequiredService<NebenmitgliedPage>());
        _memberGardensItem = CreateItem("↳ Gärten des Mitglieds", "member_gardens", () => _services.GetRequiredService<MemberGardensPage>());
        _memberAdminMenuItem = CreateItem("↳ Admin-Menü", "member_adminmenu", () => _services.GetRequiredService<AdminMenuPage>());
        _memberWorkhoursItem = CreateItem("↳ Arbeitsstunden", "member_workhours", () => _services.GetRequiredService<MyArbeitsstundenPage>());

        Items.Add(_memberDetailsItem);
        Items.Add(_memberDocumentsItem);
        Items.Add(_memberProtokolleItem);
        Items.Add(_memberWartungsvertraegeItem);
        Items.Add(_memberNebenmitgliedItem);
        Items.Add(_memberGardensItem);
        Items.Add(_memberAdminMenuItem);
        Items.Add(_memberWorkhoursItem);

        RefreshMemberContextMenu(BindingContext as MemberContextState);

        _menuBuilt = true;
        RebuildFlyoutMenu();
    }

    private void RefreshMemberContextMenu(MemberContextState? state)
    {
        var selectedMemberId = state?.SelectedMember?.Id;
        var hasMember = selectedMemberId is > 0;
        if (_memberDetailsItem != null) _memberDetailsItem.IsVisible = hasMember && PermissionChecks.CanShowStammdaten(_userContextState.CurrentUserContext);
        if (_memberDocumentsItem != null) _memberDocumentsItem.IsVisible = hasMember && CanOpenMemberDocuments(selectedMemberId);
        if (_memberProtokolleItem != null) _memberProtokolleItem.IsVisible = hasMember && PermissionChecks.CanManageBegehungen(_userContextState.CurrentUserContext);
        if (_memberWartungsvertraegeItem != null) _memberWartungsvertraegeItem.IsVisible = hasMember;
        if (_memberNebenmitgliedItem != null) _memberNebenmitgliedItem.IsVisible = hasMember && PermissionChecks.CanReadStammdaten(_userContextState.CurrentUserContext);
        if (_memberGardensItem != null) _memberGardensItem.IsVisible = hasMember &&
            (PermissionChecks.CanShowParzellen(_userContextState.CurrentUserContext)
             || PermissionChecks.CanManageBelegungen(_userContextState.CurrentUserContext));
        if (_memberAdminMenuItem != null) _memberAdminMenuItem.IsVisible = hasMember && (PermissionChecks.CanReadUsers(_userContextState.CurrentUserContext) || PermissionChecks.CanReadRoleManagement(_userContextState.CurrentUserContext));
        if (_memberWorkhoursItem != null) _memberWorkhoursItem.IsVisible = hasMember && (PermissionChecks.CanReadWorkHours(_userContextState.CurrentUserContext) || PermissionChecks.CanEditWorkHours(_userContextState.CurrentUserContext));

        if (_menuBuilt)
            RebuildFlyoutMenu();

        var currentRoute = ShellNavigationHelper.GetActiveShellContentRoute(this);
        if (currentRoute is "memberdetails" or "member_documents" or "member_protocols" or "member_wartungsvertraege" or "member_nebenmitglied" or "member_gardens" or "member_adminmenu" or "member_workhours")
        {
            if (!hasMember)
                ShellNavigationHelper.EnsureActiveShellItem(this, "home");
        }
    }

    private bool CanOpenMemberDocuments(int? memberId)
    {
        if (memberId is not > 0)
            return false;

        var userContext = _userContextState.CurrentUserContext;
        return PermissionChecks.CanReadDocumentsForMember(userContext, memberId);
    }

    private void ClearImplicitOwnMemberContext()
    {
        var ownMemberId = _userContextState.CurrentMitgliedId is > 0 and <= int.MaxValue
            ? (int?)_userContextState.CurrentMitgliedId.Value
            : null;

        var selectedMember = _memberContextState.SelectedMember;
        if (!ownMemberId.HasValue || selectedMember?.Id != ownMemberId.Value)
            return;

        var hasExplicitSelectionContext = !string.IsNullOrWhiteSpace(selectedMember.DisplayName)
            || !string.IsNullOrWhiteSpace(selectedMember.Vorname)
            || !string.IsNullOrWhiteSpace(selectedMember.Nachname)
            || selectedMember.IstHauptmitglied;

        if (hasExplicitSelectionContext)
            return;

        _memberContextState.Clear();
    }

    private void EnsureActiveRouteAfterLoad()
    {
        var preferredRoute = _preferredStartupRoute;
        _preferredStartupRoute = null;

        if (!string.IsNullOrWhiteSpace(preferredRoute)
            && ShellNavigationHelper.HasVisibleShellContentRoute(this, preferredRoute))
        {
            AppFileLog.Info("KGV.Navigation", $"AdminShell aktiviert bevorzugte Start-Route: {preferredRoute}.");
            ShellNavigationHelper.EnsureActiveShellItem(this, preferredRoute);
            return;
        }

        var currentRoute = ShellNavigationHelper.GetActiveShellContentRoute(this);
        if (currentRoute != null && ShellNavigationHelper.HasVisibleShellContentRoute(this, currentRoute))
        {
            AppFileLog.Info("KGV.Navigation", $"AdminShell belässt aktive Route: {currentRoute}.");
            return;
        }

        AppFileLog.Warning("KGV.Navigation", $"AdminShell verwendet Fallback auf home. Aktive Route war {(currentRoute ?? "<none>")}.");
        ShellNavigationHelper.EnsureActiveShellItem(this, "home");
    }

    public async Task RefreshWorkhoursReviewMenuAsync()
    {
        if (_workhoursReviewItem == null)
            return;

        try
        {
            var supabaseService = _services.GetRequiredService<ISupabaseService>();
            var offene = await supabaseService.GetUnapprovedArbeitsstundenByMitgliedAsync();
            var count = offene.Sum(x => x.Count);

            _workhoursReviewItem.Title = count > 0
                ? $"Arbeitsstunden freigeben ({count})"
                : "Arbeitsstunden freigeben";
        }
        catch
        {
            _workhoursReviewItem.Title = "Arbeitsstunden freigeben";
        }

        RebuildFlyoutMenu();
    }

    private static FlyoutItem CreateItem(string title, string route, Func<Page> pageFactory)
    {
        return new FlyoutItem
        {
            Title = title,
            Items =
            {
                new ShellContent
                {
                    Title = title,
                    Route = route,
                    ContentTemplate = new DataTemplate(pageFactory)
                }
            }
        };
    }

    private static FlyoutItem CreateManagementItem(string title, params (string ContentTitle, string Route, Func<Page> PageFactory)[] entries)
    {
        var item = new FlyoutItem { Title = title };
        foreach (var entry in entries)
        {
            item.Items.Add(new ShellContent
            {
                Title = entry.ContentTitle,
                Route = entry.Route,
                ContentTemplate = new DataTemplate(entry.PageFactory)
            });
        }
        return item;
    }

    private Page CreateAnnualReadingPage()
    {
        var page = _services.GetRequiredService<AblesungErfassenPage>();
        page.ApplyQueryAttributes(new Dictionary<string, object> { ["art"] = AblesungArt.JahresEnde });
        return page;
    }

    public Task RefreshPendingPhotoUploadsMenu()
    {
        if (_pendingPhotoUploadsItem == null)
            return Task.CompletedTask;

        _pendingPhotoMenuState.Refresh();
        _pendingPhotoUploadsItem.Title = _pendingPhotoMenuState.MenuTitle;
        _pendingPhotoUploadsItem.IsVisible = _pendingPhotoMenuState.HasOpenItems;
        RebuildFlyoutMenu();
        return Task.CompletedTask;
    }

    private void RebuildFlyoutMenu()
    {
        if (!_menuBuilt)
            return;

        var menu = new VerticalStackLayout { Padding = new Thickness(12, 24), Spacing = 2 };
        menu.Children.Add(SessionIdentityHeader.CreateFlyoutHeader(this));
        var heading = new Label { Text = "Menü", FontSize = 22, FontAttributes = FontAttributes.Bold, Margin = new Thickness(8, 0, 8, 8) };
        heading.SetAppThemeColor(Label.TextColorProperty, Colors.Black, Colors.White);
        menu.Children.Add(heading);

        AddNavigationButton(menu, "Startseite", "home");
        AddNavigationButton(menu, "Impressum", "impressum");

        if (PermissionChecks.HasAnyMeterAccess(_userContextState.CurrentUserContext))
        {
            AddNormalGroup(menu, "meters", "Ablesen", new[]
            {
                ("Ablesung erfassen", "reading_capture", true),
                ("JAE erfassen", "annual_reading_capture", true),
                ("Zählerwechsel", "meter_changes", true),
                ("RFID einrichten", "rfid_setup", true),
                ("Ablesungen freigeben", "reading_review", true),
                (_pendingPhotoUploadsItem?.Title ?? "Foto-Uploads", "photo_uploads", _pendingPhotoUploadsItem?.IsVisible == true),
            });
        }

        if (PermissionChecks.CanReadParzellen(_userContextState.CurrentUserContext)
            || PermissionChecks.CanManageBelegungen(_userContextState.CurrentUserContext))
            AddNavigationButton(menu, "Parzellenverwaltung", "parzellen");
        if (PermissionChecks.CanEditAllMembers(_userContextState.CurrentUserContext))
            AddNavigationButton(menu, "Wartungsverträge", "wartungsvertraege");
        if (PermissionChecks.CanApproveWorkHours(_userContextState.CurrentUserContext))
            AddNavigationButton(menu, _workhoursReviewItem?.Title ?? "Arbeitsstunden freigeben", "workhours_review");
        if (PermissionChecks.CanManageExports(_userContextState.CurrentUserContext))
            AddNavigationButton(menu, "Export", "export");
        if (PermissionChecks.CanReadCommunicationWorkflows(_userContextState.CurrentUserContext) || PermissionChecks.CanManageCommunicationWorkflows(_userContextState.CurrentUserContext))
            AddNormalGroup(menu, "processes", "Vorgänge", new[]
            {
                ("Signaturen", CommunicationAreaRoutes.Signatures, true),
                ("Dokumente", CommunicationAreaRoutes.Documents, true),
                ("Vorstand", CommunicationAreaRoutes.Board, true),
                ("Mailausgang", CommunicationAreaRoutes.MailOutbox, true),
                ("Versendet", CommunicationAreaRoutes.Sent, true),
                ("Druckausgabe", CommunicationAreaRoutes.Print, true),
                ("Verlauf", CommunicationAreaRoutes.History, true),
            });

        var managementEntries = new List<(string Title, string Route, bool Visible)>();
        var context = _userContextState.CurrentUserContext;
        if (PermissionChecks.CanManageClubSeasonConfiguration(context) || context?.HasFachrecht(FachrechteV2.VereinsdatenAlleLesen) == true) managementEntries.Add(("Saisonverwaltung", "season_management", true));
        if (PermissionChecks.HasAnyFinanceAccess(context)) managementEntries.Add(("Jahresabschluss", "annual_closing", true));
        if (PermissionChecks.CanRegisterHistoricalContracts(context)) managementEntries.Add(("Historische Verträge", "historical_contracts", true));
        if (PermissionChecks.CanManageClubConfiguration(context) || context?.HasFachrecht(FachrechteV2.VereinsdatenAlleLesen) == true) managementEntries.Add(("Vereinskonfiguration", "club_configuration", true));
        if (PermissionChecks.CanManageClubDocuments(context) || context?.HasFachrecht(FachrechteV2.VereinsdatenAlleLesen) == true)
        {
            managementEntries.Add(("Vereinsunterlagen", "club_documents", true));
        }
        if (PermissionChecks.CanManageClubFunctions(context))
        {
            managementEntries.Add(("Vereinsfunktionen", "club_functions", true));
        }
        if (PermissionChecks.CanReadRoleManagement(context))
            managementEntries.Add(("Rollenstandardrechte", "role_defaults", true));
        if (managementEntries.Count > 0)
            AddNormalGroup(menu, "administration", "Verwaltung", managementEntries);

        if (PermissionChecks.CanSearchMembers(context))
            AddMemberSearchGroup(menu);

        var flyout = new ScrollView { Content = menu };
        flyout.SetAppThemeColor(VisualElement.BackgroundColorProperty, Colors.White, Color.FromArgb("#202124"));
        FlyoutContent = flyout;
    }

    private void AddNormalGroup(VerticalStackLayout menu, string id, string title, IEnumerable<(string Title, string Route, bool Visible)> entries)
    {
        var visibleEntries = entries.Where(entry => entry.Visible).ToArray();
        if (visibleEntries.Length == 0) return;
        var expanded = string.Equals(_expandedNormalGroup, id, StringComparison.Ordinal);
        var toggle = new Button
        {
            Text = $"{(expanded ? "▾" : "▸")} {title}",
            HorizontalOptions = LayoutOptions.Start,
            BackgroundColor = Colors.Transparent,
            HeightRequest = -1,
            MinimumHeightRequest = 0,
            CornerRadius = 0,
            BorderWidth = 0,
            Padding = new Thickness(8, 10)
        };
        toggle.SetAppThemeColor(Button.TextColorProperty, Colors.Black, Colors.White);
        toggle.Clicked += (_, _) =>
        {
            _expandedNormalGroup = expanded ? null : id;
            RebuildFlyoutMenu();
        };
        menu.Children.Add(toggle);

        if (!expanded)
            return;

        foreach (var entry in visibleEntries)
        {
            if (entry.Route == "role_defaults")
            {
                menu.Children.Add(new Label { Text = "Benutzer & Rechte", Margin = new Thickness(28, 8, 8, 2), FontAttributes = FontAttributes.Bold });
                AddNavigationButton(menu, entry.Title, entry.Route, 40);
            }
            else AddNavigationButton(menu, entry.Title, entry.Route, 28);
        }
    }

    private void AddMemberSearchGroup(VerticalStackLayout menu)
    {
        var selectedMember = _memberContextState.SelectedMember;
        var hasMember = selectedMember?.Id is > 0;
        AddNavigationButton(menu, "Mitgliedersuche", "membersearch");

        if (!hasMember)
            return;

        var selectedLabel = new Label { Text = $"Ausgewähltes Mitglied: {selectedMember!.DisplayName}", Margin = new Thickness(28, 0, 8, 4), LineBreakMode = LineBreakMode.WordWrap };
        selectedLabel.SetAppThemeColor(Label.TextColorProperty, Color.FromArgb("#555555"), Colors.LightGray);
        menu.Children.Add(selectedLabel);

        AddNavigationButton(menu, "Stammdaten", "memberdetails", 28, _memberDetailsItem?.IsVisible == true);
        AddNavigationButton(menu, "Dokumente", "member_documents", 28, _memberDocumentsItem?.IsVisible == true);
        AddNavigationButton(menu, "Protokolle", "member_protocols", 28, _memberProtokolleItem?.IsVisible == true);
        AddNavigationButton(menu, "Wartungsverträge", "member_wartungsvertraege", 28, _memberWartungsvertraegeItem?.IsVisible == true);
        AddNavigationButton(menu, "Nebenmitglied", "member_nebenmitglied", 28, _memberNebenmitgliedItem?.IsVisible == true);
        AddNavigationButton(menu, "Gärten des Mitglieds", "member_gardens", 28, _memberGardensItem?.IsVisible == true);
        AddNavigationButton(menu, "Admin-Menü", "member_adminmenu", 28, _memberAdminMenuItem?.IsVisible == true);
        AddNavigationButton(menu, "Arbeitsstunden", "member_workhours", 28, _memberWorkhoursItem?.IsVisible == true);
    }

    private void AddNavigationButton(VerticalStackLayout menu, string title, string route, double indent = 0, bool visible = true)
    {
        if (!visible)
            return;

        var button = new Button
        {
            Text = title,
            HorizontalOptions = LayoutOptions.Start,
            BackgroundColor = Colors.Transparent,
            HeightRequest = -1,
            MinimumHeightRequest = 0,
            CornerRadius = 0,
            BorderWidth = 0,
            Padding = new Thickness(8 + indent, 8, 8, 8)
        };
        button.SetAppThemeColor(Button.TextColorProperty, Colors.Black, Colors.White);
        button.Clicked += (_, _) =>
        {
            ShellNavigationHelper.EnsureActiveShellItem(this, route);
            FlyoutIsPresented = false;
        };
        menu.Children.Add(button);
    }
}


