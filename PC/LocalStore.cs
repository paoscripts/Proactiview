using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Proactiview;

internal sealed record Settings
{
    [JsonRequired] public string Language { get; init; } = "";
    [JsonRequired] public string Voice { get; init; } = "";
    [JsonRequired, JsonPropertyName("windowsCameraId")] public string CameraId { get; init; } = "";
    public string ApiKey { get; init; } = "";
    [JsonPropertyName("liveProvider"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? WindowsLiveProvider { get; init; }
    [JsonPropertyName("openAiVoice"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? OpenAiVoice { get; init; }
    [JsonPropertyName("allowOpenAiSearch"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
    public bool AllowOpenAiSearch { get; init; }
    [JsonPropertyName("windowsLiveProvider"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? TestProvider { get => null; init => WindowsLiveProvider ??= value; }
    [JsonPropertyName("windowsOpenAiVoice"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? TestVoice { get => null; init => OpenAiVoice ??= value; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? ProtectedOpenAiKey { get; init; }
    [JsonIgnore] public bool UsesOpenAi => WindowsLiveProvider == OpenAiLiveProtocol.Provider;
    public string[]? ModelOrder { get; init; }
    public bool LiveUseGemini { get; init; } = true;
    public string? LiveSystemInstruction { get; init; }
    public bool AllowLiveSearch { get; init; } = true;
    public string? LiveVoice { get; init; }
    public string? ProtectedLiveKey { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? LiveApiKey { get; init; }
    public bool SaveHistory { get; init; } = true;
    public bool DuplexUseGemini { get; init; } = true;
    public string? DuplexSystemInstruction { get; init; }
    public bool AllowDuplexSearch { get; init; } = true;
    public string? DuplexVoice { get; init; }
    public string? ProtectedDuplexKey { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? DuplexApiKey { get; init; }
    [JsonIgnore] public bool UsesDuplex => WindowsLiveProvider == "duplex";
    [JsonIgnore] public bool UsesLive => WindowsLiveProvider == "live";
    [JsonIgnore] public string[] Order => (ModelOrder ?? [WindowsLiveProvider ?? "gemini"])
        .Concat(["gemini", "openai", "duplex", "live"]).Where(id => id is "gemini" or "openai" or "duplex" or "live").Distinct().ToArray();
    [JsonIgnore] public string[] Available => Order.Where(id => KeyFor(id).Length != 0).ToArray();
    [JsonIgnore] public string CallKey => KeyFor(WindowsLiveProvider ?? "gemini");
    [JsonIgnore] public bool HasAnyKey => Available.Length != 0;
    public string KeyFor(string id) => id switch
    {
        "duplex" => DuplexUseGemini ? ApiKey : OpenAiCredential.Read(ProtectedDuplexKey),
        "live" => LiveUseGemini ? ApiKey : OpenAiCredential.Read(ProtectedLiveKey),
        "openai" => KeyFor(true),
        _ => ApiKey
    };
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? OpenAiApiKey { get; init; }
    [JsonPropertyName("openAiSystemInstruction"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? OpenAiSystemInstruction { get; init; }
    public string KeyFor(bool openAi) => openAi ? OpenAiCredential.Read(ProtectedOpenAiKey) : ApiKey;
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? CaptureFolder { get; init; }
    public bool FriendlyCaptureNames { get; init; } = true;
    public bool CaptureNameDateTime { get; init; } = true;
    [JsonRequired] public bool EchoProtection { get; init; }
    public bool AllowGoogleSearch { get; init; } = true;
    public bool WelcomeCompleted { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? LastRunVersion { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public CallShortcuts? CallShortcuts { get; init; }
    [JsonPropertyName("callShortcutsMobile"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public PortableCallShortcuts? CallShortcutsMobile { get; init; }
    [JsonRequired] public Dictionary<string, string> Prompts { get; init; } = [];
}

internal sealed record PortableCallShortcuts(
    [property: JsonPropertyName("firstAction")] string FirstAction,
    [property: JsonPropertyName("secondAction")] string SecondAction,
    [property: JsonPropertyName("firstMessage")] string FirstMessage,
    [property: JsonPropertyName("secondMessage")] string SecondMessage);

internal sealed record TranscriptLine(bool Gemini, string Text)
{
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Provider { get; init; }

    public string Speaker(Strings strings) => !Gemini ? strings["speaker_user"]
        : strings["speaker_gemini"];
}

internal sealed record Conversation(Guid Id, DateTimeOffset Updated, string Name, bool Favorite,
    List<TranscriptLine> Transcript)
{
    // Kopia rozmowy przy zmianie modelu dziedziczy tę samą decyzję o zapisie.
    [JsonIgnore] public bool KeepHistory { get; init; } = true;
    public static Conversation New(bool keepHistory = true) =>
        new(Guid.NewGuid(), DateTimeOffset.Now, "", false, []) { KeepHistory = keepHistory };

    public string Title(Strings strings)
    {
        if (Name.Length > 0) return Name;
        var first = Transcript.FirstOrDefault(line => !line.Gemini) ?? Transcript.FirstOrDefault();
        if (first is null) return strings["conversation"];
        var title = string.Join(" ", first.Text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
        if (title.Length <= 80) return title;
        var length = char.IsHighSurrogate(title[79]) ? 79 : 80;
        return title[..length] + "…";
    }
}

internal sealed record SavedData(Settings Settings, IReadOnlyDictionary<Guid, Conversation> Conversations);

internal sealed class LocalStore
{
    private sealed record LegacySettings(string ProtectedKey = "", string Language = "", string Voice = "",
        string CameraId = "", bool EchoProtection = false, bool WelcomeCompleted = false,
        Dictionary<string, string>? Prompts = null);

    private readonly string settingsPath;
    private readonly string previousSettingsPath;
    private readonly string historyDirectory;
    private readonly object gate = new();
    private SavedData? data;
    public DiagnosticLog Diagnostics { get; }
    private static readonly JsonSerializerOptions LegacyJson = new() { RespectNullableAnnotations = true };

    public LocalStore() : this(AppContext.BaseDirectory, Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Proactiview")) { }

    public LocalStore(string directory) : this(directory, directory) { }

    internal LocalStore(string applicationDirectory, string profileDirectory)
    {
        settingsPath = Path.GetFullPath(Path.Combine(applicationDirectory, "settings.json"));
        previousSettingsPath = Path.GetFullPath(Path.Combine(profileDirectory, "settings.json"));
        historyDirectory = Path.Combine(profileDirectory, "History");
        Diagnostics = new DiagnosticLog(Path.Combine(profileDirectory, "Diagnostics"));
    }

    public Settings ReadSettings()
    {
        lock (gate) return Load().Settings;
    }

    public bool HasLocalData => File.Exists(settingsPath);

    public void SaveSettings(Settings settings)
    {
        lock (gate) Save(Load() with { Settings = settings });
    }

    public Conversation[] ReadConversations()
    {
        lock (gate) return [.. Load().Conversations.Values];
    }

    public void SaveConversation(Conversation conversation) => SaveConversations([conversation]);

    public void SaveConversations(IEnumerable<Conversation> conversations)
    {
        var saved = conversations.Where(item => item.KeepHistory).ToArray();
        if (saved.Length == 0) return;
        lock (gate)
        {
            var current = Load();
            var updated = new Dictionary<Guid, Conversation>(current.Conversations);
            foreach (var item in saved)
                updated[item.Id] = item with { Transcript = [.. item.Transcript] };
            Save(current with { Conversations = updated });
        }
    }

    public void DeleteConversations(IEnumerable<Guid> ids)
    {
        lock (gate)
        {
            var current = Load();
            var updated = new Dictionary<Guid, Conversation>(current.Conversations);
            foreach (var id in ids) updated.Remove(id);
            Save(current with { Conversations = updated });
        }
    }

    public void Export(string path, bool includeApiKey = true)
    {
        if (!includeApiKey && string.Equals(Path.GetFullPath(path), settingsPath, StringComparison.OrdinalIgnoreCase))
            throw new IOException("An export cannot replace the application's data file.");
        lock (gate)
        {
            var data = Load();
            if (!string.Equals(Path.GetFullPath(path), settingsPath, StringComparison.OrdinalIgnoreCase))
                data = data with { Settings = data.Settings with
                {
                    CaptureFolder = null, LastRunVersion = null, ProtectedOpenAiKey = null,
                    WindowsLiveProvider = data.Settings.Order[0], ModelOrder = data.Settings.Order,
                    ProtectedLiveKey = null,
                    LiveApiKey = includeApiKey ? OpenAiCredential.Read(data.Settings.ProtectedLiveKey) : null,
                    ProtectedDuplexKey = null,
                    DuplexApiKey = includeApiKey ? OpenAiCredential.Read(data.Settings.ProtectedDuplexKey) : null,
                    OpenAiApiKey = includeApiKey && data.Settings.KeyFor(true) is { Length: > 0 } key ? key : null
                } };
            PortableBackup.Write(path, data, includeApiKey);
        }
    }

    public Settings Import(string path)
    {
        lock (gate)
        {
            using var document = PortableBackup.Open(path);
            var incoming = PortableBackup.Read(document.RootElement);
            var importedSettings = document.RootElement.GetProperty("settings");
            var current = Load();
            var settings = incoming.Settings with
            {
                ApiKey = importedSettings.TryGetProperty("apiKey", out _)
                    ? incoming.Settings.ApiKey : current.Settings.ApiKey,
                AllowGoogleSearch = importedSettings.TryGetProperty("allowGoogleSearch", out _)
                    ? incoming.Settings.AllowGoogleSearch : current.Settings.AllowGoogleSearch,
                CallShortcuts = incoming.Settings.CallShortcuts ?? current.Settings.CallShortcuts,
                CaptureFolder = current.Settings.CaptureFolder,
                WindowsLiveProvider = incoming.Settings.WindowsLiveProvider ?? current.Settings.WindowsLiveProvider,
                OpenAiVoice = incoming.Settings.OpenAiVoice ?? current.Settings.OpenAiVoice,
                OpenAiSystemInstruction = incoming.Settings.OpenAiSystemInstruction ?? current.Settings.OpenAiSystemInstruction,
                AllowOpenAiSearch = importedSettings.TryGetProperty("allowOpenAiSearch", out _)
                    ? incoming.Settings.AllowOpenAiSearch : current.Settings.AllowOpenAiSearch,
                ProtectedOpenAiKey = incoming.Settings.OpenAiApiKey is { } openAiKey
                    ? OpenAiCredential.Protect(openAiKey) : current.Settings.ProtectedOpenAiKey,
                OpenAiApiKey = null, DuplexApiKey = null, LiveApiKey = null,
                ModelOrder = incoming.Settings.ModelOrder ?? (incoming.Settings.WindowsLiveProvider is null ? current.Settings.Order : incoming.Settings.Order),
                LiveVoice = incoming.Settings.LiveVoice ?? current.Settings.LiveVoice,
                LiveUseGemini = importedSettings.TryGetProperty("liveUseGemini", out _)
                    ? incoming.Settings.LiveUseGemini : current.Settings.LiveUseGemini,
                LiveSystemInstruction = incoming.Settings.LiveSystemInstruction ?? current.Settings.LiveSystemInstruction,
                AllowLiveSearch = importedSettings.TryGetProperty("allowLiveSearch", out _)
                    ? incoming.Settings.AllowLiveSearch : current.Settings.AllowLiveSearch,
                ProtectedLiveKey = incoming.Settings.LiveApiKey is { Length: > 0 } liveKey
                    ? OpenAiCredential.Protect(liveKey) : current.Settings.ProtectedLiveKey,
                SaveHistory = importedSettings.TryGetProperty("saveHistory", out _)
                    ? incoming.Settings.SaveHistory : current.Settings.SaveHistory,
                DuplexVoice = incoming.Settings.DuplexVoice ?? current.Settings.DuplexVoice,
                DuplexUseGemini = importedSettings.TryGetProperty("duplexUseGemini", out _)
                    ? incoming.Settings.DuplexUseGemini : current.Settings.DuplexUseGemini,
                DuplexSystemInstruction = incoming.Settings.DuplexSystemInstruction ?? current.Settings.DuplexSystemInstruction,
                AllowDuplexSearch = importedSettings.TryGetProperty("allowDuplexSearch", out _)
                    ? incoming.Settings.AllowDuplexSearch : current.Settings.AllowDuplexSearch,
                ProtectedDuplexKey = incoming.Settings.DuplexApiKey is { Length: > 0 } duplexKey
                    ? OpenAiCredential.Protect(duplexKey) : current.Settings.ProtectedDuplexKey,
                CallShortcutsMobile = incoming.Settings.CallShortcutsMobile ?? current.Settings.CallShortcutsMobile,
                LastRunVersion = current.Settings.LastRunVersion,
                FriendlyCaptureNames = importedSettings.TryGetProperty("friendlyCaptureNames", out _)
                    ? incoming.Settings.FriendlyCaptureNames : current.Settings.FriendlyCaptureNames,
                CaptureNameDateTime = importedSettings.TryGetProperty("captureNameDateTime", out _)
                    ? incoming.Settings.CaptureNameDateTime : current.Settings.CaptureNameDateTime,
                WelcomeCompleted = current.Settings.WelcomeCompleted || current.Settings.ApiKey.Length != 0
                    || incoming.Settings.WelcomeCompleted || incoming.Settings.ApiKey.Length != 0
            };
            var merged = new Dictionary<Guid, Conversation>(current.Conversations);
            foreach (var item in incoming.Conversations) merged.TryAdd(item.Key, item.Value);
            Save(new SavedData(settings, merged));
            return settings;
        }
    }

    private SavedData Load()
    {
        if (data is not null) return data;
        using var local = OpenIfPresent(settingsPath);
        if (local?.RootElement is { ValueKind: JsonValueKind.Object } root && root.TryGetProperty("format", out _))
            return data = PortableBackup.Read(root);

        using var profile = local is null
            && !string.Equals(settingsPath, previousSettingsPath, StringComparison.OrdinalIgnoreCase)
            ? OpenIfPresent(previousSettingsPath) : null;
        var old = local ?? profile;
        var settings = old is null ? new Settings() : ReadLegacySettings(old.RootElement);
        var conversations = new Dictionary<Guid, Conversation>();
        if (Directory.Exists(historyDirectory))
        {
            foreach (var path in Directory.EnumerateFiles(historyDirectory, "*.json"))
            {
                using var stream = File.OpenRead(path);
                var item = JsonSerializer.Deserialize<Conversation>(stream, LegacyJson) ?? throw new InvalidDataException();
                if (item.Id == Guid.Empty || item.Transcript.Any(line => line is null)
                    || !conversations.TryAdd(item.Id, item))
                    throw new InvalidDataException();
            }
        }
        var snapshot = new SavedData(settings, conversations);
        if (old is not null || conversations.Count > 0) Save(snapshot);
        return data = snapshot;
    }

    private void Save(SavedData snapshot)
    {
        PortableBackup.Write(settingsPath, snapshot);
        data = snapshot;
    }

    private static JsonDocument? OpenIfPresent(string path)
    {
        try { return PortableBackup.Open(path); }
        catch (FileNotFoundException) { return null; }
        catch (DirectoryNotFoundException) { return null; }
    }

    private static Settings ReadLegacySettings(JsonElement root)
    {
        if (root.ValueKind != JsonValueKind.Object || !root.TryGetProperty("ProtectedKey", out _))
            throw new InvalidDataException();
        var old = root.Deserialize<LegacySettings>(LegacyJson) ?? throw new InvalidDataException();
        return new Settings
        {
            ApiKey = UnprotectLegacyKey(old.ProtectedKey),
            Language = old.Language,
            Voice = old.Voice,
            CameraId = old.CameraId,
            EchoProtection = old.EchoProtection,
            WelcomeCompleted = old.WelcomeCompleted,
            Prompts = old.Prompts ?? []
        };
    }

    private static string UnprotectLegacyKey(string value)
    {
        if (value.Length == 0) return "";
        var bytes = ProtectedData.Unprotect(Convert.FromBase64String(value), null, DataProtectionScope.CurrentUser);
        try
        {
            return Encoding.UTF8.GetString(bytes);
        }
        finally { CryptographicOperations.ZeroMemory(bytes); }
    }

    public static bool IsStorageError(Exception error) => error is IOException or UnauthorizedAccessException
        or JsonException or InvalidDataException or FormatException or CryptographicException;
}
