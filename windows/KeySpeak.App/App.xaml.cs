using System.Windows;

namespace KeySpeak.App;

public partial class App : System.Windows.Application
{
    private Mutex? _singleInstanceMutex;
    private AppCoordinator? _coordinator;
    private TrayController? _trayController;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        _singleInstanceMutex = new Mutex(true, @"Local\KeySpeak_SingleInstance_Mutex", out var createdNew);
        if (!createdNew)
        {
            MessageBox.Show(
                "KeySpeak is already running in the system tray.",
                "KeySpeak",
                MessageBoxButton.OK,
                MessageBoxImage.Information
            );
            Shutdown();
            return;
        }

        _coordinator = new AppCoordinator();
        _trayController = new TrayController(_coordinator);

        if (!_coordinator.MicrophoneAvailable || !_coordinator.WhisperBinaryAvailable)
        {
            Dispatcher.BeginInvoke(() => _coordinator.OpenSettingsWindow());
        }
    }

    protected override void OnExit(ExitEventArgs e)
    {
        _trayController?.Dispose();
        _coordinator?.Shutdown();
        _coordinator?.Dispose();
        _singleInstanceMutex?.ReleaseMutex();
        _singleInstanceMutex?.Dispose();
        base.OnExit(e);
    }
}
