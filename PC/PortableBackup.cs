using System.IO;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Serialization.Metadata;

namespace Proactiview;

internal static class PortableBackup
{
    private sealed record Document(string Format, int Version, Settings Settings, List<Entry> Conversations);
    private sealed record Entry(Guid Id, long UpdatedAt, string Name, bool Favorite, List<TranscriptLine> Transcript);

    private const string FormatName = "Proactiview";
    private const int MaxBytes = 32 * 1024 * 1024;
    private const int Version = 1;
    private static readonly JsonSerializerOptions Json = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
        RespectRequiredConstructorParameters = true,
        RespectNullableAnnotations = true
    };
    private static readonly JsonSerializerOptions JsonWithoutKey = new(Json)
    {
        TypeInfoResolver = new DefaultJsonTypeInfoResolver
        {
            Modifiers =
            {
                type =>
                {
                    if (type.Type == typeof(Settings))
                        type.Properties.Single(property => property.Name == "apiKey").ShouldSerialize = (_, _) => false;
                }
            }
        }
    };

    public static void Write(string path, SavedData data, bool includeApiKey = true)
    {
        var conversations = data.Conversations.Values.Select(item => new Entry(item.Id,
            item.Updated.ToUnixTimeMilliseconds(), item.Name, item.Favorite, item.Transcript)).ToList();
        var document = new Document(FormatName, Version, data.Settings, conversations);
        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(path))!);
        var temporary = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            using (var stream = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                JsonSerializer.Serialize(stream, document, includeApiKey ? Json : JsonWithoutKey);
                if (stream.Length > MaxBytes) throw new InvalidDataException();
                stream.Flush(flushToDisk: true);
            }
            File.Move(temporary, path, overwrite: true);
        }
        finally { File.Delete(temporary); }
    }

    public static JsonDocument Open(string path)
    {
        using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
        if (stream.Length > MaxBytes) throw new InvalidDataException();
        return JsonDocument.Parse(stream);
    }

    public static SavedData Read(JsonElement root)
    {
        var backup = root.Deserialize<Document>(Json);
        if (backup is null || backup.Format != FormatName || backup.Version != Version
            || !MainWindow.IsKeyFormat(backup.Settings.ApiKey)
            || (backup.Settings.LiveApiKey is { } liveKey && !MainWindow.IsKeyFormat(liveKey))
            || (backup.Settings.DuplexApiKey is { } duplexKey && !MainWindow.IsKeyFormat(duplexKey))
            || (backup.Settings.OpenAiApiKey is { } openAiKey && !MainWindow.IsKeyFormat(openAiKey))
            || backup.Settings.CallShortcuts is { IsValid: false }
            || backup.Settings.Voice is not { Length: <= 256 } voice || voice != voice.Trim() || voice.Any(char.IsControl)
            || (backup.Settings.Language.Length != 0 && Strings.NormalizeLanguage(backup.Settings.Language) is null)
            || backup.Settings.Prompts.Any(prompt => Strings.NormalizeLanguage(prompt.Key) is null || prompt.Value is null))
            throw new InvalidDataException();
        var conversations = new Dictionary<Guid, Conversation>(backup.Conversations.Count);
        foreach (var item in backup.Conversations)
        {
            if (item is null || item.Id == Guid.Empty || item.UpdatedAt is < -62135596800000L or > 253402300799999L
                || item.Transcript.Any(line => line is null))
                throw new InvalidDataException();
            if (!conversations.TryAdd(item.Id, new Conversation(item.Id, DateTimeOffset.FromUnixTimeMilliseconds(item.UpdatedAt),
                item.Name, item.Favorite, item.Transcript)))
                throw new InvalidDataException();
        }
        var settings = backup.Settings with
        {
            Language = Strings.NormalizeLanguage(backup.Settings.Language) ?? "",
            Prompts = backup.Settings.Prompts.GroupBy(prompt => Strings.NormalizeLanguage(prompt.Key)!)
                .ToDictionary(group => group.Key, group => backup.Settings.Prompts.GetValueOrDefault(group.Key) ?? group.First().Value)
        };
        return new SavedData(settings, conversations);
    }
}
