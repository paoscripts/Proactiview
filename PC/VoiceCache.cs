using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace Proactiview;

internal sealed class VoiceCache(string directory)
{
    private static readonly TimeSpan Retention = TimeSpan.FromDays(7);
    private const int MaxEntrySize = 8 * 1024 * 1024;
    internal static readonly VoiceCache Default = new(Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Proactiview", "VoiceCache"));
    private readonly object gate = new();

    public byte[]? Read(string identity)
    {
        lock (gate)
        {
            try
            {
                if (!Directory.Exists(directory)) return null;
                RemoveExpired();
                var file = new FileInfo(PathFor(identity));
                return file.Exists && file.Length is > 0 and <= MaxEntrySize ? File.ReadAllBytes(file.FullName) : null;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                return null;
            }
        }
    }

    public void Write(string identity, byte[] bytes)
    {
        if (bytes.Length is 0 or > MaxEntrySize) return;
        lock (gate)
        {
            try
            {
                Directory.CreateDirectory(directory);
                RemoveExpired();
                var path = PathFor(identity);
                var temporary = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
                try
                {
                    File.WriteAllBytes(temporary, bytes);
                    File.Move(temporary, path, overwrite: true);
                }
                finally { File.Delete(temporary); }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        }
    }

    private void RemoveExpired()
    {
        var cutoff = DateTime.UtcNow - Retention;
        foreach (var path in Directory.EnumerateFiles(directory, "*.cache"))
            if (File.GetLastWriteTimeUtc(path) <= cutoff) File.Delete(path);
    }

    private string PathFor(string identity) => Path.Combine(directory,
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(identity))) + ".cache");
}
