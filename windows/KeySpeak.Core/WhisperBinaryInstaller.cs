using System.IO.Compression;
using System.Runtime.InteropServices;
using System.Text.Json;

namespace KeySpeak.Core;

public sealed class WhisperBinaryInstaller : IDisposable
{
    private const string ReleasesApiUrl = "https://api.github.com/repos/ggml-org/whisper.cpp/releases?per_page=15";
    private const string PinnedX64Url = "https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-bin-x64.zip";
    private const string PinnedArm64Url = "https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-bin-win-cpu-arm64.zip";

    private readonly HttpClient _httpClient;

    public WhisperBinaryInstaller()
    {
        _httpClient = new HttpClient
        {
            Timeout = TimeSpan.FromMinutes(10)
        };
        _httpClient.DefaultRequestHeaders.UserAgent.ParseAdd("KeySpeak/1.0");
    }

    public async Task<string> InstallLatestAsync(
        string binDirectory,
        IProgress<double>? progress = null,
        CancellationToken cancellationToken = default)
    {
        Directory.CreateDirectory(binDirectory);

        var isArm64 = RuntimeInformation.OSArchitecture == Architecture.Arm64;
        var preferredAsset = isArm64 ? "whisper-bin-win-cpu-arm64.zip" : "whisper-bin-x64.zip";
        var fallbackUrl = isArm64 ? PinnedArm64Url : PinnedX64Url;
        var downloadUrl = await ResolveDownloadUrlAsync(preferredAsset, cancellationToken) ?? fallbackUrl;

        var tempZip = Path.Combine(Path.GetTempPath(), $"keyspeak-whisper-{Guid.NewGuid():N}.zip");
        try
        {
            using var response = await _httpClient.GetAsync(downloadUrl, HttpCompletionOption.ResponseHeadersRead, cancellationToken);
            response.EnsureSuccessStatusCode();

            var totalBytes = response.Content.Headers.ContentLength ?? -1L;
            await using (var src = await response.Content.ReadAsStreamAsync(cancellationToken))
            await using (var dst = new FileStream(tempZip, FileMode.Create, FileAccess.Write, FileShare.None, 81920, useAsync: true))
            {
                var buffer = new byte[81920];
                long totalRead = 0;
                int read;
                while ((read = await src.ReadAsync(buffer, cancellationToken)) > 0)
                {
                    await dst.WriteAsync(buffer.AsMemory(0, read), cancellationToken);
                    totalRead += read;
                    if (totalBytes > 0)
                    {
                        progress?.Report(Math.Clamp((double)totalRead / totalBytes * 0.9, 0.0, 0.9));
                    }
                }
            }

            using (var archive = ZipFile.OpenRead(tempZip))
            {
                foreach (var entry in archive.Entries)
                {
                    if (string.IsNullOrEmpty(entry.Name)) continue;
                    var ext = Path.GetExtension(entry.Name);
                    if (!ext.Equals(".exe", StringComparison.OrdinalIgnoreCase) &&
                        !ext.Equals(".dll", StringComparison.OrdinalIgnoreCase))
                    {
                        continue;
                    }

                    var destPath = Path.Combine(binDirectory, entry.Name);
                    entry.ExtractToFile(destPath, overwrite: true);
                }
            }

            progress?.Report(1.0);
            var resolved = WhisperLocalEngine.ResolveServerBinary("", binDirectory)
                        ?? WhisperLocalEngine.ResolveCliBinary("", binDirectory);
            if (string.IsNullOrEmpty(resolved))
            {
                throw new InvalidOperationException("Downloaded archive did not contain whisper-server.exe or whisper-cli.exe.");
            }
            return resolved;
        }
        finally
        {
            try { if (File.Exists(tempZip)) File.Delete(tempZip); } catch { }
        }
    }

    private async Task<string?> ResolveDownloadUrlAsync(string assetName, CancellationToken cancellationToken)
    {
        try
        {
            using var cts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            cts.CancelAfter(TimeSpan.FromSeconds(8));
            var json = await _httpClient.GetStringAsync(ReleasesApiUrl, cts.Token);
            using var doc = JsonDocument.Parse(json);
            if (doc.RootElement.ValueKind != JsonValueKind.Array) return null;

            foreach (var release in doc.RootElement.EnumerateArray())
            {
                if (!release.TryGetProperty("assets", out var assets) || assets.ValueKind != JsonValueKind.Array)
                {
                    continue;
                }
                foreach (var asset in assets.EnumerateArray())
                {
                    var name = asset.TryGetProperty("name", out var n) ? n.GetString() : null;
                    var url = asset.TryGetProperty("browser_download_url", out var u) ? u.GetString() : null;
                    if (string.Equals(name, assetName, StringComparison.OrdinalIgnoreCase) &&
                        !string.IsNullOrEmpty(url))
                    {
                        return url;
                    }
                }
            }
        }
        catch
        {
            // Fall back to pinned release URL on offline/rate-limited environments
        }
        return null;
    }

    public void Dispose()
    {
        _httpClient.Dispose();
    }
}
