using System;
using System.Linq;
using System.Threading.Tasks;
using Android.Content;
using Android.App;
using Android.Content.PM;
using Android.OS;
using Android.Views;
using AndroidX.Activity;
using KGV.Maui.Services.Diagnostics;
using Microsoft.Maui;
using Microsoft.Maui.Controls;

namespace KGV.Maui;

[Activity(
    Theme = "@style/Maui.SplashTheme",
    MainLauncher = true,
    LaunchMode = LaunchMode.SingleTop,
    ConfigurationChanges = ConfigChanges.ScreenSize
        | ConfigChanges.Orientation
        | ConfigChanges.UiMode
        | ConfigChanges.ScreenLayout
        | ConfigChanges.SmallestScreenSize
        | ConfigChanges.Density)]
public class MainActivity : MauiAppCompatActivity
{
    private ActivityBackPressedCallback? _backPressedCallback;

    protected override void OnCreate(Bundle? savedInstanceState)
    {
        AppFileLog.Info("KGV.Navigation", "MainActivity.OnCreate registriert Android-BackCallback.");
        base.OnCreate(savedInstanceState);

        if (_backPressedCallback == null)
            _backPressedCallback = new ActivityBackPressedCallback(this);

        OnBackPressedDispatcher.AddCallback(this, _backPressedCallback);
    }

    public override bool DispatchTouchEvent(MotionEvent? ev)
    {
        RegisterUserActivity();
        return base.DispatchTouchEvent(ev);
    }

    public override bool DispatchKeyEvent(KeyEvent? e)
    {
        RegisterUserActivity();
        return base.DispatchKeyEvent(e);
    }

    private static void RegisterUserActivity()
    {
        if (Microsoft.Maui.Controls.Application.Current is App app)
            app.RegisterUserActivity();
    }

    public static void SetLandscapeOrientationEnabled(bool enabled)
    {
        try
        {
            if (Microsoft.Maui.ApplicationModel.Platform.CurrentActivity is not MainActivity activity)
                return;

            activity.RunOnUiThread(() =>
            {
                activity.RequestedOrientation = enabled
                    ? ScreenOrientation.SensorLandscape
                    : ScreenOrientation.Unspecified;
            });
        }
        catch (Exception ex)
        {
            AppFileLog.Warning("KGV.Navigation", $"MainActivity.SetLandscapeOrientationEnabled fehlgeschlagen: {ex.GetType().Name}: {ex.Message}");
        }
    }

    private bool TryHandleMauiBackNavigation()
    {
        try
        {
            var rootPage = Microsoft.Maui.Controls.Application.Current?
                .Windows
                .FirstOrDefault()?
                .Page;

            if (rootPage == null)
            {
                AppFileLog.Warning("KGV.Navigation", "MainActivity.TryHandleMauiBackNavigation: keine RootPage vorhanden.");
                return false;
            }

            var handled = rootPage.SendBackButtonPressed();

            AppFileLog.Info(
                "KGV.Navigation",
                $"MainActivity.TryHandleMauiBackNavigation: RootPage={rootPage.GetType().Name}, Handled={handled}");

            return handled;
        }
        catch (Exception ex)
        {
            AppFileLog.Warning(
                "KGV.Navigation",
                $"MainActivity.TryHandleMauiBackNavigation fehlgeschlagen: {ex.GetType().Name}: {ex.Message}");
            return false;
        }
    }

    private void InvokeSystemBackFallback()
    {
        if (_backPressedCallback != null)
            _backPressedCallback.Enabled = false;

        try
        {
            OnBackPressedDispatcher.OnBackPressed();
        }
        finally
        {
            if (_backPressedCallback != null)
                _backPressedCallback.Enabled = true;
        }
    }

    private const int CreatePdfRequestCode = 4721;
    private TaskCompletionSource<Android.Net.Uri?>? _pdfDestination;

    public Task<Android.Net.Uri?> ChoosePdfDestinationAsync(string fileName)
    {
        if (_pdfDestination != null)
            throw new InvalidOperationException("Ein Speicherdialog ist bereits geöffnet.");
        var pending = new TaskCompletionSource<Android.Net.Uri?>(TaskCreationOptions.RunContinuationsAsynchronously);
        _pdfDestination = pending;
        try
        {
            using var intent = new Intent(Intent.ActionCreateDocument);
            intent.AddCategory(Intent.CategoryOpenable);
            intent.SetType("application/pdf");
            intent.PutExtra(Intent.ExtraTitle, fileName);
            StartActivityForResult(intent, CreatePdfRequestCode);
            return pending.Task;
        }
        catch
        {
            _pdfDestination = null;
            throw;
        }
    }

    protected override void OnActivityResult(int requestCode, Result resultCode, Intent? data)
    {
        base.OnActivityResult(requestCode, resultCode, data);
        if (requestCode != CreatePdfRequestCode) return;
        var pending = _pdfDestination;
        _pdfDestination = null;
        pending?.TrySetResult(resultCode == Result.Ok ? data?.Data : null);
    }

    protected override void OnDestroy()
    {
        _pdfDestination?.TrySetResult(null);
        _pdfDestination = null;
        try
        {
            _backPressedCallback?.Remove();
            _backPressedCallback?.Dispose();
            _backPressedCallback = null;
        }
        catch
        {
            // bewusst schluckend
        }

        base.OnDestroy();
    }

    private sealed class ActivityBackPressedCallback : OnBackPressedCallback
    {
        private readonly MainActivity _activity;

        public ActivityBackPressedCallback(MainActivity activity) : base(true)
        {
            _activity = activity;
        }

        public override void HandleOnBackPressed()
        {
            AppFileLog.Info("KGV.Navigation", "MainActivity.ActivityBackPressedCallback.HandleOnBackPressed erreicht.");

            if (_activity.TryHandleMauiBackNavigation())
                return;

            _activity.InvokeSystemBackFallback();
        }
    }
}
