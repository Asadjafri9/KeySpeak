namespace KeySpeak.Core;

public sealed class ModelDownloader : IDisposable
{
    private readonly HttpClient _httpClient;
    private CancellationTokenSource? _activeCts;

    public ModelDownloader()
    {
        _httpClient = new HttpClient
        {
            Timeout = TimeSpan.FromMinutes(30)
        };
        _httpClient.DefaultRequestHeaders.UserAgent.ParseAdd("KeySpeak/1.0");
    }

    public async Task<string> DownloadAsync(
        WhisperModelPreset preset,
        string destinationPath,
        IProgress<double>? progress = null,
        CancellationToken cancellationToken = default)
    {
        Cancel();
        var linkedCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        _activeCts = linkedCts;
        var token = linkedCts.Token;

        var dir = Path.GetDirectoryName(destinationPath)!;
        Directory.CreateDirectory(dir);
        var tempPath = Path.Combine(dir, $".download-{Guid.NewGuid():N}.tmp");

        try
        {
            using var response = await _httpClient.GetAsync(
                preset.DownloadUri,
                HttpCompletionOption.ResponseHeadersRead,
                token
            );
            response.EnsureSuccessStatusCode();

            var totalBytes = response.Content.Headers.ContentLength ?? -1L;
            await using var contentStream = await response.Content.ReadAsStreamAsync(token);
            await using (var fileStream = new FileStream(tempPath, FileMode.Create, FileAccess.Write, FileShare.None, 81920, useAsync: true))
            {
                var buffer = new byte[81920];
                long totalRead = 0;
                int bytesRead;
                while ((bytesRead = await contentStream.ReadAsync(buffer, token)) > 0)
                {
                    await fileStream.WriteAsync(buffer.AsMemory(0, bytesRead), token);
                    totalRead += bytesRead;
                    if (totalBytes > 0)
                    {
                        var fraction = Math.Clamp((double)totalRead / totalBytes, 0.0, 1.0);
                        progress?.Report(fraction);
                    }
                }
            }

            File.Move(tempPath, destinationPath, overwrite: true);
            progress?.Report(1.0);
            return destinationPath;
        }
        catch
        {
            try { if (File.Exists(tempPath)) File.Delete(tempPath); } catch { }
            throw;
        }
        finally
        {
            if (ReferenceEquals(_activeCts, linkedCts))
            {
                _activeCts = null;
            }
            linkedCts.Dispose();
        }
    }

    public void Cancel()
    {
        try { _activeCts?.Cancel(); } catch { }
    }

    public void Dispose()
    {
        Cancel();
        _httpClient.Dispose();
    }
}
