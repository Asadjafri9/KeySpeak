using System.Windows;
using System.Windows.Controls;
using System.Windows.Media.Imaging;
using Hardcodet.Wpf.TaskbarNotification;
using KeySpeak.Core;

namespace KeySpeak.App;

public sealed class TrayController : IDisposable
{
    private readonly AppCoordinator _coordinator;
    private readonly TaskbarIcon _trayIcon;
    private readonly ContextMenu _menu;

    public TrayController(AppCoordinator coordinator)
    {
        _coordinator = coordinator;
        _menu = new ContextMenu();

        _trayIcon = new TaskbarIcon
        {
            IconSource = new BitmapImage(new Uri("pack://application:,,,/Assets/keyspeak.ico")),
            ToolTipText = "KeySpeak — Ready",
            ContextMenu = _menu
        };

        _trayIcon.TrayMouseDoubleClick += (_, _) => _coordinator.OpenSettingsWindow();
        _menu.Opened += (_, _) => RebuildMenu();
        _coordinator.StateChanged += UpdateTooltip;

        RebuildMenu();
        UpdateTooltip();
    }

    private void UpdateTooltip()
    {
        _trayIcon.ToolTipText = $"KeySpeak — {_coordinator.StatusBadge}";
    }

    private void RebuildMenu()
    {
        _menu.Items.Clear();

        var header = new MenuItem
        {
            Header = $"KeySpeak  •  {_coordinator.StatusBadge}",
            IsEnabled = false
        };
        _menu.Items.Add(header);
        _menu.Items.Add(new Separator());

        var toggleItem = new MenuItem
        {
            Header = _coordinator.IsRecording ? "Stop & Transcribe" : "Start Recording Now",
            IsEnabled = !_coordinator.IsTranscribing
        };
        toggleItem.Click += (_, _) => _coordinator.ToggleManualRecording();
        _menu.Items.Add(toggleItem);

        var hotkeyInfo = new MenuItem
        {
            Header = $"Hotkey: {_coordinator.Settings.Hotkey.DisplayName} ({_coordinator.Settings.HotkeyMode.DisplayName()})",
            IsEnabled = false
        };
        _menu.Items.Add(hotkeyInfo);

        if (!_coordinator.MicrophoneAvailable || !_coordinator.WhisperBinaryAvailable)
        {
            var setupItem = new MenuItem { Header = "Setup Required (Mic / Whisper)..." };
            setupItem.Click += (_, _) => _coordinator.OpenSettingsWindow();
            _menu.Items.Add(setupItem);
        }

        if (_coordinator.History.Count > 0)
        {
            _menu.Items.Add(new Separator());
            _menu.Items.Add(new MenuItem { Header = "Recent Transcripts (click to copy)", IsEnabled = false });

            foreach (var entry in _coordinator.History.Take(5))
            {
                var label = entry.Text.Replace("\r", " ").Replace("\n", " ");
                if (label.Length > 52) label = label[..49] + "...";
                var copyItem = new MenuItem { Header = label };
                var textToCopy = entry.Text;
                copyItem.Click += (_, _) => _coordinator.CopyToClipboard(textToCopy);
                _menu.Items.Add(copyItem);
            }
        }

        _menu.Items.Add(new Separator());

        var settingsItem = new MenuItem { Header = "Settings & Key Setup..." };
        settingsItem.Click += (_, _) => _coordinator.OpenSettingsWindow();
        _menu.Items.Add(settingsItem);

        var quitItem = new MenuItem { Header = "Quit KeySpeak" };
        quitItem.Click += (_, _) => System.Windows.Application.Current.Shutdown();
        _menu.Items.Add(quitItem);
    }

    public void Dispose()
    {
        _coordinator.StateChanged -= UpdateTooltip;
        _trayIcon.Dispose();
    }
}
