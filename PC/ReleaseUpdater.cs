using System.Globalization;
using System.IO;
using System.Net.Http;
using System.Reflection;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Proactiview;

internal static class ReleaseUpdater
{
    private const string Repository = "paoscripts/Proactiview";
    private const string AssetName = "Proactiview-Windows-x64.zip";
    private const string Releases = "https://api.github.com/repos/" + Repository + "/releases";
    private const long MaximumBytes = 512 * 1024 * 1024;
    private static readonly Regex VersionName = new(@"\A[0-9]{1,6}(\.[0-9]{1,6}){1,2}\z");
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(15) };

    internal sealed record Download(string Version, Uri Address, long Size, string Digest);
    internal sealed record Update(string Version, string Path);
    internal static string CurrentVersion { get; } = typeof(ReleaseUpdater).Assembly
        .GetCustomAttribute<AssemblyInformationalVersionAttribute>()!.InformationalVersion.Split('+')[0];

    public static async Task<Update?> CheckAsync(CancellationToken cancellation)
    {
        using var json = await GetReleaseAsync("/latest", cancellation);
        if (VersionFromTag(json.RootElement, CurrentVersion) is not { } latest) return null;
        DateTimeOffset? installedPublished = null;
        if (latest != CurrentVersion && NumericVersion(latest) == NumericVersion(CurrentVersion))
        {
            using var installed = await GetReleaseAsync("/tags/v" + CurrentVersion, cancellation);
            installedPublished = PublishedAt(installed.RootElement);
        }
        var download = ReadRelease(json.RootElement, CurrentVersion, installedPublished);
        if (download is null) return null;

        var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        if (local.Length == 0) throw new IOException("Update folder unavailable.");
        var directory = Directory.CreateDirectory(Path.Combine(local, "Proactiview", "Updates")).FullName;
        var target = Path.Combine(directory, AssetName);
        if (!await IsVerifiedAsync(target, download, cancellation))
            await DownloadAsync(download, directory, target, cancellation);
        return new Update(download.Version, target);
    }

    private static async Task<JsonDocument> GetReleaseAsync(string path, CancellationToken cancellation)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, Releases + path);
        request.Headers.UserAgent.ParseAdd("Proactiview-Updater");
        request.Headers.Accept.ParseAdd("application/vnd.github+json");
        using var response = await Http.SendAsync(request, cancellation);
        response.EnsureSuccessStatusCode();
        await using var stream = await response.Content.ReadAsStreamAsync(cancellation);
        return await JsonDocument.ParseAsync(stream, cancellationToken: cancellation);
    }

    internal static Download? ReadRelease(JsonElement release, string current, DateTimeOffset? installedPublished = null)
    {
        if (VersionFromTag(release, current) is not { } version || version == current) return null;
        var order = NumericVersion(version).CompareTo(NumericVersion(current));
        if (order < 0 || (order == 0 && !(PublishedAt(release) > installedPublished))) return null;
        foreach (var asset in release.GetProperty("assets").EnumerateArray())
        {
            if (asset.GetProperty("name").GetString() != AssetName) continue;
            var size = asset.GetProperty("size").GetInt64();
            var digest = asset.GetProperty("digest").GetString() ?? "";
            var url = $"https://github.com/{Repository}/releases/download/v{version}/{AssetName}";
            if (size <= 0 || size > MaximumBytes || !Regex.IsMatch(digest, @"\Asha256:[0-9a-fA-F]{64}\z")
                || asset.GetProperty("browser_download_url").GetString() != url) return null;
            return new Download(version, new Uri(url), size, digest[7..]);
        }
        return null;
    }

    private static string? VersionFromTag(JsonElement release, string current)
    {
        if (release.GetProperty("draft").GetBoolean() || release.GetProperty("prerelease").GetBoolean()) return null;
        var tag = release.GetProperty("tag_name").GetString() ?? "";
        return tag.StartsWith('v') && VersionName.IsMatch(tag[1..]) && VersionName.IsMatch(current) ? tag[1..] : null;
    }

    private static Version NumericVersion(string name)
    {
        var version = Version.Parse(name);
        return new Version(version.Major, version.Minor, Math.Max(0, version.Build));
    }

    private static DateTimeOffset? PublishedAt(JsonElement release) =>
        release.TryGetProperty("published_at", out var value) && DateTimeOffset.TryParse(
            value.GetString(), CultureInfo.InvariantCulture, DateTimeStyles.None, out var time) ? time : null;

    internal static async Task<bool> IsVerifiedAsync(string path, Download download, CancellationToken cancellation)
    {
        var file = new FileInfo(path);
        if (!file.Exists || file.Length != download.Size) return false;
        await using var stream = file.OpenRead();
        var digest = Convert.ToHexString(await SHA256.HashDataAsync(stream, cancellation));
        return digest.Equals(download.Digest, StringComparison.OrdinalIgnoreCase);
    }

    private static async Task DownloadAsync(Download download, string directory, string target, CancellationToken cancellation)
    {
        var temporary = Path.Combine(directory, $"update-{Guid.NewGuid():N}.part");
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        deadline.CancelAfter(TimeSpan.FromMinutes(5));
        var token = deadline.Token;
        try
        {
            using var response = await Http.GetAsync(download.Address, HttpCompletionOption.ResponseHeadersRead, token);
            response.EnsureSuccessStatusCode();
            if (response.RequestMessage?.RequestUri?.Scheme != Uri.UriSchemeHttps) throw new IOException("Insecure update redirect.");
            await using var source = await response.Content.ReadAsStreamAsync(token);
            await using (var output = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                var buffer = new byte[64 * 1024];
                long remaining = download.Size;
                int count;
                while ((count = await source.ReadAsync(buffer, token)) != 0)
                {
                    if (count > remaining) throw new IOException("Unexpected update size.");
                    await output.WriteAsync(buffer.AsMemory(0, count), token);
                    remaining -= count;
                }
            }
            if (!await IsVerifiedAsync(temporary, download, token)) throw new IOException("Update checksum mismatch.");
            File.Move(temporary, target, overwrite: true);
        }
        finally { File.Delete(temporary); }
    }
}
