using KGV.Maui.Pages;
using KGV.Core.Interfaces;
using KGV.Maui.State;
using KGV.Maui.Services;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Maui;
using Microsoft.Maui.ApplicationModel;
using Microsoft.Maui.Controls;
using Microsoft.Maui.Dispatching;
using System;
using System.Linq;
using System.Threading.Tasks;

namespace KGV.Maui;

public partial class App : Application
{
    private static readonly TimeSpan ResumeTimeoutThreshold = TimeSpan.FromMinutes(15);
    private static readonly TimeSpan FachrechteV2ReloadInterval = TimeSpan.FromSeconds(60);

    private readonly IServiceProvider _services;
    private readonly UserContextState _userContextState;
    private readonly IVereinskontext _vereinskontext;
    private readonly IClientInstanceIdProvider _clientInstanceIdProvider;
    private readonly FachrechteV2SnapshotService _fachrechteV2SnapshotService;
    private Window? _mainWindow;
    private IDispatcherTimer? _inactivityTimer;
    private DateTime _lastUserActivityUtc = DateTime.UtcNow;
    private string? _pendingLoginMessage;
    private bool _resumeTimeoutResetInProgress;
    private bool _fachrechteV2RefreshInProgress;
    private bool _fachrechteV2ErrorLogged;
    private DateTime _fachrechteV2LastAttemptUtc = DateTime.MinValue;

    public App(IServiceProvider services, UserContextState userContextState, IVereinskontext vereinskontext, IClientInstanceIdProvider clientInstanceIdProvider)
    {
        _services = services;
        _userContextState = userContextState;
        _vereinskontext = vereinskontext;
        _clientInstanceIdProvider = clientInstanceIdProvider;
        _fachrechteV2SnapshotService = new FachrechteV2SnapshotService(services.GetRequiredService<ISupabaseClientFactory>());
    }

    protected override Window CreateWindow(IActivationState? activationState)
    {
        _mainWindow = new Window(CreateRootPage());

        _mainWindow.Stopped += async (_, _) =>
        {
            _inactivityTimer?.Stop();
            Settings.AppSettings.MarkBackgroundedNowUtc();
            Services.Diagnostics.AppFileLog.Marker("APP_STOPPED");
            await PersistCurrentBiometricTokensAsync();
        };

        _mainWindow.Resumed += async (_, _) =>
        {
            await HandleWindowResumedAsync();
            if (_userContextState.CurrentUserId != null && _userContextState.CurrentUserContext != null)
                await RefreshFachrechteV2Async(force: true);
            _lastUserActivityUtc = DateTime.UtcNow;
            _inactivityTimer?.Start();
        };

        StartInactivityTimer();

        return _mainWindow;
    }

    /// <summary>
    /// Wird von der Android-Aktivität für jede Benutzerinteraktion aufgerufen.
    /// Damit ist die Frist echte Inaktivität und nicht nur die Zeit im Hintergrund.
    /// </summary>
    public void RegisterUserActivity()
    {
        if (!_resumeTimeoutResetInProgress)
            _lastUserActivityUtc = DateTime.UtcNow;
    }

    private void StartInactivityTimer()
    {
        _inactivityTimer ??= Dispatcher.CreateTimer();
        _inactivityTimer.Interval = TimeSpan.FromSeconds(15);
        _inactivityTimer.Tick += async (_, _) => await HandleInactivityTimerTickAsync();
        _inactivityTimer.Start();
    }

    private async Task HandleInactivityTimerTickAsync()
    {
        if (_resumeTimeoutResetInProgress
            || _userContextState.CurrentUserId == null
            || _userContextState.CurrentUserContext == null)
            return;

        var inactiveFor = DateTime.UtcNow - _lastUserActivityUtc;
        if (inactiveFor <= ResumeTimeoutThreshold)
        {
            await RefreshFachrechteV2Async();
            return;
        }

        await ResetToLoginAfterInactivityAsync(inactiveFor);
    }

    public Task SwitchToCurrentRootAsync()
        => SwitchToCurrentRootAsync(null);

    public async Task WechselVereinAsync()
    {
        await ReleaseCurrentClientLocksAsync("Vereinswechsel");
        _services.GetService<BiometricSessionStore>()?.Clear();
        try
        {
            var authService = _services.GetService<IAuthService>();
            if (authService != null)
                await authService.LogoutAsync();
        }
        catch (Exception ex)
        {
            Services.Diagnostics.AppFileLog.Warning("KGV.Vereinswechsel", $"Logout vor Vereinswechsel fehlgeschlagen: {ex.GetType().Name}: {ex.Message}");
        }

        ClearTransientState();
        _vereinskontext.Loeschen();
        Settings.AppSettings.Vereinskontext = null;
        Settings.AppSettings.AppMode = null;
        Settings.AppSettings.LastEmail = null;
        Settings.AppSettings.Save();
        Services.Diagnostics.AppFileLog.Info("KGV.Vereinswechsel", "Vereinskontext und lokale Anmeldedaten wurden gelöscht. App wird für einen sauberen Neustart beendet.");

        // Auth- und Supabase-Dienste halten Clients pro App-Lauf fest. Ein Prozessneustart
        // verhindert, dass eine bereits aufgebaute Verbindung in einen anderen Verein gelangt.
        Quit();
    }

    public async Task SwitchToCurrentRootAsync(string? preferredContentRoute)
    {
        using var navigationScope = NavigationCoordinator.TryBegin(
            NavigationCoordinator.RootSwitchScope,
            $"root -> {(string.IsNullOrWhiteSpace(preferredContentRoute) ? "login/default" : preferredContentRoute)}",
            NavigationCoordinator.MemberSwitchScope);

        if (navigationScope == null)
            return;

        await SwitchToCurrentRootCoreAsync(preferredContentRoute);
    }

    private async Task SwitchToCurrentRootCoreAsync(string? preferredContentRoute)
    {
        await MainThread.InvokeOnMainThreadAsync(() =>
        {
            var nextRootPage = CreateRootPage(preferredContentRoute);
            var currentWindow = _mainWindow ?? Windows.FirstOrDefault();

            if (!string.IsNullOrWhiteSpace(preferredContentRoute))
            {
                Services.Diagnostics.AppFileLog.Info(
                    "KGV.Navigation",
                    $"Shell-Root wird neu aufgebaut. Zielroute: {preferredContentRoute}.");
            }

            if (currentWindow == null)
            {
                _mainWindow = new Window(nextRootPage);
                OpenWindow(_mainWindow);
                return;
            }

            currentWindow.Page = nextRootPage;
            _mainWindow = currentWindow;
        });
        if (_userContextState.CurrentUserId != null && _userContextState.CurrentUserContext != null)
            _ = RefreshFachrechteV2Async(force: true);
    }

    private Page CreateRootPage(string? preferredContentRoute = null)
    {
        if (!_vereinskontext.IstAusgewaehlt)
            return _services.GetRequiredService<VereinsauswahlPage>();

        if (_userContextState.CurrentUserId == null || _userContextState.CurrentUserContext == null)
        {
            var loginPage = _services.GetRequiredService<LoginPage>();
            if (!string.IsNullOrWhiteSpace(_pendingLoginMessage))
            {
                loginPage.ShowResumeTimeoutMessage(_pendingLoginMessage);
                _pendingLoginMessage = null;
            }

            return loginPage;
        }

        var currentContext = _userContextState.CurrentUserContext;
        var useAdminShell = Core.Security.PermissionChecks.HasAnyManagementWorkspaceAccess(currentContext);

        var shell = useAdminShell
            ? (Shell)_services.GetRequiredService<AdminShell>()
            : _services.GetRequiredService<UserShell>();

        SessionIdentityHeader.Attach(shell, _userContextState, _services.GetRequiredService<ISupabaseService>(), _services.GetRequiredService<IAuthService>(), _vereinskontext.Aktuell);

        if (shell is IAppShellInitializer initializer)
            initializer.BuildMenu();

        var initialRoute = string.IsNullOrWhiteSpace(preferredContentRoute)
            ? "home"
            : preferredContentRoute;

        ShellNavigationHelper.EnsureActiveShellItem(shell, initialRoute);
        return shell;
    }

    private async Task HandleWindowResumedAsync()
    {
        try
        {
            var delta = Settings.AppSettings.TryGetTimeSinceLastBackgroundUtc(DateTime.UtcNow);

            Services.Diagnostics.AppFileLog.Marker("APP_RESUMED");
            Services.Diagnostics.AppFileLog.Info("KGV.Lifecycle", delta == null
                ? "App resumed (kein Background-Timestamp)."
                : $"App resumed nach {delta.Value.TotalSeconds:0} Sekunden im Hintergrund.");

            Settings.AppSettings.ClearBackgroundedTimestamp();

            if (delta == null)
            {
                Services.Diagnostics.AppFileLog.Marker("APP_RESUME_TIMEOUT_NO_TIMESTAMP");
                return;
            }

            if (delta <= ResumeTimeoutThreshold)
            {
                Services.Diagnostics.AppFileLog.Marker("APP_RESUME_TIMEOUT_WITHIN_THRESHOLD");
                return;
            }

            if (_userContextState.CurrentUserId == null || _userContextState.CurrentUserContext == null)
            {
                Services.Diagnostics.AppFileLog.Marker("APP_RESUME_TIMEOUT_SKIPPED_NO_SESSION");
                return;
            }

            await ResetToLoginAsync(
                "APP_RESUME_TIMEOUT_TRIGGERED",
                $"Resume-Timeout überschritten ({delta.Value.TotalMinutes:0.0} Minuten im Hintergrund). Sitzung wird auf Login zurückgesetzt.",
                "Die App war zu lange im Hintergrund. Bitte erneut anmelden.");
        }
        catch (Exception ex)
        {
            Services.Diagnostics.AppFileLog.Error("KGV.Lifecycle", "Resume-Verarbeitung ist fehlgeschlagen.", ex);
        }
    }

    internal Task RefreshFachrechteAfterAdministrationAsync() => RefreshFachrechteV2Async(force: true);

    private async Task RefreshFachrechteV2Async(bool force = false)
    {
        // Compare only a complete, server-evaluated snapshot with the active login context.
        var userId = _userContextState.CurrentUserId;
        var context = _userContextState.CurrentUserContext;
        if (userId == null || context == null)
        {
            _userContextState.ClearFachrechteV2();
            return;
        }
        var now = DateTime.UtcNow;
        if (_fachrechteV2RefreshInProgress ||
            (!force && now - _fachrechteV2LastAttemptUtc < FachrechteV2ReloadInterval))
            return;

        _fachrechteV2RefreshInProgress = true;
        _fachrechteV2LastAttemptUtc = now;
        try
        {
            var rights = await _fachrechteV2SnapshotService.LoadAsync();
            var communicationAreas = await _fachrechteV2SnapshotService.LoadCommunicationAreasAsync();
            if (_userContextState.CurrentUserId == userId && ReferenceEquals(_userContextState.CurrentUserContext, context))
            {
                _userContextState.SetFachrechteV2(rights);
                _fachrechteV2ErrorLogged = false;
                var granted = rights.Where(right => right.Erlaubt).Select(right => right.Code!).ToArray();
                var ownReadDenied = rights.Any(right => right.Code == Core.Security.FachrechteV2.MitgliedLesen && right.IndividuellEntzogen);
                var mask = Core.Security.FachrechteV2EffectiveMask.FromNamedRights(granted, ownReadDenied ? null : context.MitgliedId);
                var namedRightsChanged = rights.Any(right => right.Erlaubt != context.HasFachrecht(right.Code!));
                if (namedRightsChanged || mask != context.Permissions || !context.HasSameCommunicationAreas(communicationAreas))
                {
                    // A fresh login rebuilds the entire Shell and all pages, including cached action guards.
                    // Do not change the authorization context underneath a live editor.
                    await ResetToLoginAsync(
                        "APP_FACHRECHTE_CHANGED",
                        "Wirksame Fachrechte wurden geändert. Sitzung wird kontrolliert neu angemeldet.",
                        "Deine Berechtigungen wurden geändert. Bitte erneut anmelden. Nicht gespeicherte Eingaben wurden nicht übernommen.");
                }
            }
        }
        catch (Exception ex)
        {
            if (_userContextState.CurrentUserId == userId && ReferenceEquals(_userContextState.CurrentUserContext, context))
            {
                _userContextState.ClearFachrechteV2();
                if (!_fachrechteV2ErrorLogged)
                {
                    Services.Diagnostics.AppFileLog.Warning("KGV.FachrechteV2", $"Schattenrechte momentan nicht verfuegbar: {ex.GetType().Name}");
                    _fachrechteV2ErrorLogged = true;
                }
            }
        }
        finally
        {
            _fachrechteV2RefreshInProgress = false;
        }
    }

    private Task ResetToLoginAfterInactivityAsync(TimeSpan inactiveFor)
        => ResetToLoginAsync(
            "APP_IDLE_TIMEOUT_TRIGGERED",
            $"Inaktivitäts-Timeout überschritten ({inactiveFor.TotalMinutes:0.0} Minuten ohne Eingabe). Sitzung wird auf Login zurückgesetzt.",
            "Die App war 15 Minuten nicht aktiv. Bitte erneut anmelden.");

    private async Task ResetToLoginAsync(string marker, string logMessage, string loginMessage)
    {
        if (_resumeTimeoutResetInProgress)
        {
            Services.Diagnostics.AppFileLog.Marker("APP_RESUME_TIMEOUT_ALREADY_RUNNING");
            return;
        }

        _resumeTimeoutResetInProgress = true;
        try
        {
            Services.Diagnostics.AppFileLog.Marker(marker);
            Services.Diagnostics.AppFileLog.Warning("KGV.Lifecycle", logMessage);

            await ClearActiveSessionAsync();
            ClearTransientState();

            Settings.AppSettings.AppMode = null;
            Settings.AppSettings.Save();

            _pendingLoginMessage = loginMessage;
            await SwitchToCurrentRootCoreAsync(null);
            Services.Diagnostics.AppFileLog.Marker("APP_TIMEOUT_RESET_COMPLETED");
        }
        finally
        {
            _resumeTimeoutResetInProgress = false;
        }
    }

    private async Task PersistCurrentBiometricTokensAsync()
    {
        if (_userContextState.CurrentUserId == null || _resumeTimeoutResetInProgress) return;
        try
        {
            var context = _vereinskontext.Aktuell;
            var scope = context == null ? null : Core.Security.BiometricSessionScope.Create(context.VereinId, context.SupabaseUrl);
            var store = _services.GetRequiredService<BiometricSessionStore>();
            if (scope == null || !await store.IsEnabledAsync(scope)) return;
            var auth = _services.GetRequiredService<IAuthService>();
            if (await auth.GetSessionTokensAsync() is { } tokens && _userContextState.CurrentUserId != null && ReferenceEquals(context, _vereinskontext.Aktuell))
                await store.SaveAsync(scope, tokens);
        }
        catch (Exception ex)
        {
            Services.Diagnostics.AppFileLog.Warning("KGV.Lifecycle", $"Biometriesitzung konnte nicht aktualisiert werden: {ex.GetType().Name}");
        }
    }

    private async Task ClearActiveSessionAsync()
    {
        await ReleaseCurrentClientLocksAsync("Logout");
        try
        {
            var authService = _services.GetService<IAuthService>();
            if (authService != null)
            {
                var context = _vereinskontext.Aktuell;
                var scope = context == null ? null : Core.Security.BiometricSessionScope.Create(context.VereinId, context.SupabaseUrl);
                var store = _services.GetRequiredService<BiometricSessionStore>();
                if (scope != null && await store.IsEnabledAsync(scope))
                {
                    var tokens = await authService.GetSessionTokensAsync();
                    if (tokens != null) await store.SaveAsync(scope, tokens);
                    await authService.LockSessionAsync();
                }
                else
                    await authService.LogoutAsync();
            }
        }
        catch (Exception ex)
        {
            // If secure token persistence fails, still end the active session.
            if (_services.GetService<IAuthService>() is { } authService)
                await authService.LogoutAsync();
            Services.Diagnostics.AppFileLog.Warning("KGV.Lifecycle", $"Logout beim Resume-Timeout fehlgeschlagen: {ex.GetType().Name}: {ex.Message}");
        }
    }

    private async Task ReleaseCurrentClientLocksAsync(string reason)
    {
        try
        {
            var supabaseService = _services.GetService<ISupabaseService>();
            if (supabaseService != null)
                await supabaseService.ReleaseAllBrowserEditLocksAsync(_clientInstanceIdProvider.GetClientInstanceId());
        }
        catch (Exception ex)
        {
            Services.Diagnostics.AppFileLog.Warning("KGV.Lifecycle", $"Lock-Freigabe bei {reason} fehlgeschlagen: {ex.GetType().Name}: {ex.Message}");
        }
    }

    private void ClearTransientState()
    {
        _userContextState.CurrentUserId = null;
        _userContextState.CurrentMitgliedId = null;
        _userContextState.CurrentNebenMitgliedId = null;
        _userContextState.CurrentAppMode = null;
        _userContextState.CurrentUserContext = null;
        _userContextState.ClearFachrechteV2();

        _services.GetService<MemberContextState>()?.Clear();
        _services.GetService<ParzellenContextState>()?.Clear();
        _services.GetService<HomeContextState>()?.Clear();
        _services.GetService<ArbeitsstundenReviewState>()?.Clear();
        _services.GetService<ArbeitseinsaetzeManagementState>()?.Clear();
        _services.GetService<ArbeitseinsaetzeUserState>()?.Clear();
        _services.GetService<TermineUserState>()?.Clear();
        _services.GetService<ZaehlerwechselWorkflowState>()?.Clear();
    }
}
