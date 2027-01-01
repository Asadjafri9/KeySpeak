using System.Text.Json;

namespace KeySpeak.Core;

public sealed class SettingsStore
{
    public string BaseDirectory { get; }
    public string ModelsDirectory { get; }
    public string BinDirectory { get; }

    private readonly string _settingsPath;
    private readonly string _historyPath;

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase
    };

    public SettingsStore(string? baseDirectory = null)
    {
        var resolvedBase = baseDirectory ?? Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
            "KeySpeak"
        );
        BaseDirectory = resolvedBase;
        ModelsDirectory = Path.Combine(resolvedBase, "models");
        BinDirectory = Path.Combine(resolvedBase, "bin");
        _settingsPath = Path.Combine(resolvedBase, "settings.json");
        _historyPath = Path.Combine(resolvedBase, "history.json");

        Directory.CreateDirectory(BaseDirectory);
        Directory.CreateDirectory(ModelsDirectory);
        Directory.CreateDirectory(BinDirectory);
    }

    public AppSettings LoadSettings()
    {
        try
        {
            if (!File.Exists(_settingsPath)) return new AppSettings();
            var json = File.ReadAllText(_settingsPath);
            var decoded = JsonSerializer.Deserialize<AppSettings>(json, JsonOptions);
            return decoded?.WithNormalizedDefaults() ?? new AppSettings();
        }
        catch
        {
            return new AppSettings();
        }
    }

    public void SaveSettings(AppSettings settings)
    {
        try
        {
            var json = JsonSerializer.Serialize(settings, JsonOptions);
            WriteAtomic(_settingsPath, json);
        }
        catch
        {
            // Ignore transient IO failures during settings save
        }
    }

    public List<TranscriptEntry> LoadHistory()
    {
        try
        {
            if (!File.Exists(_historyPath)) return [];
            var json = File.ReadAllText(_historyPath);
            return JsonSerializer.Deserialize<List<TranscriptEntry>>(json, JsonOptions) ?? [];
        }
        catch
        {
            return [];
        }
    }

    public void SaveHistory(IEnumerable<TranscriptEntry> entries)
    {
        try
        {
            var capped = entries.Take(50).ToList();
            var json = JsonSerializer.Serialize(capped, JsonOptions);
            WriteAtomic(_historyPath, json);
        }
        catch
        {
            // Ignore transient IO failures during history save
        }
    }

    public string ModelFilePath(WhisperModelPreset preset)
        => Path.Combine(ModelsDirectory, preset.FileName);

    public bool IsModelDownloaded(WhisperModelPreset preset)
    {
        var path = ModelFilePath(preset);
        if (!File.Exists(path)) return false;
        var info = new FileInfo(path);
        return info.Length > 1_000_000;
    }

    private static void WriteAtomic(string destinationPath, string content)
    {
        var dir = Path.GetDirectoryName(destinationPath)!;
        Directory.CreateDirectory(dir);
        var tempPath = Path.Combine(dir, $".tmp-{Guid.NewGuid():N}");
        File.WriteAllText(tempPath, content);
        File.Move(tempPath, destinationPath, overwrite: true);
    }
}
