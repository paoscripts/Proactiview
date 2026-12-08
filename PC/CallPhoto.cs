using System.IO;

namespace Proactiview;

internal static class CallPhoto
{
    public const string Location = "Pictures/Proactiview";

    public static async Task<string> SaveAsync(string pictures, byte[] jpeg, CancellationToken cancellation)
    {
        cancellation.ThrowIfCancellationRequested();
        if (pictures.Length == 0) throw new IOException("Pictures folder is unavailable.");
        var directory = Directory.CreateDirectory(Path.Combine(pictures, "Proactiview")).FullName;
        var name = FormattableString.Invariant($"Proactiview-{DateTime.UtcNow:yyyyMMdd-HHmmss}-{Guid.NewGuid():N}.jpg");
        var temporary = Path.Combine(directory, name + ".tmp");
        try
        {
            await File.WriteAllBytesAsync(temporary, jpeg, cancellation);
            cancellation.ThrowIfCancellationRequested();
            File.Move(temporary, Path.Combine(directory, name));
            return name;
        }
        finally
        {
            File.Delete(temporary);
        }
    }
}
