using System.Globalization;
using System.IO;
using System.Text;

namespace Proactiview;

// Zdarzenie i czas trwania są jedynymi danymi, które można przekazać z rozmowy.
internal enum DiagnosticEvent
{
    AppStarted, StorageError, MissingKey, Gemini4Live, GeminiLive1, GeminiLiveDuplex1, GptLive12,
    Connected, Reconnecting, MicrophoneSent, CameraSent, ScreenSent, FirstAudioAfterConnect,
    MicrophoneOn, MicrophoneOff, CameraOn, ScreenOn, VideoOff, Paused, Resumed,
    MicrophoneError, CameraError, ScreenError, AudioError, PhotoError, HistoryError,
    SwitchModel, AutomaticSwitch, Ended, Disconnected, Timeout, NetworkError,
    QuotaError, ApiError, RuntimeMissing, OtherError, Interrupted, VoicePlayback, VoiceError,
    ECHO_SETTING_ON, ECHO_SETTING_OFF, ECHO_CALL_ON, ECHO_CALL_OFF, ECHO_BYPASS_DUPLEX,
    ECHO_BLOCK_START, ECHO_BLOCK_END, CALL_SEARCH_ON, CALL_SEARCH_OFF
}

internal sealed class EchoMonitor(Action<DiagnosticEvent> record)
{
    private bool blocked;

    public void Observe(bool value)
    {
        if (blocked == value) return;
        blocked = value;
        record(value ? DiagnosticEvent.ECHO_BLOCK_START : DiagnosticEvent.ECHO_BLOCK_END);
    }
}

internal sealed class DiagnosticLog(string directory, TimeProvider? clock = null)
{
    internal const int MaximumBytes = 1_000_000;
    private static readonly string[] Timestamps = ["yyyy-MM-dd'T'HH:mm:ss'Z'", "yyyy-MM-dd'T'HH:mm:ss.fff'Z'"];
    private const string Clock = "HH:mm:ss";
    private const string Day = "yyyy-MM-dd' UTC'";
    private readonly string journal = Path.Combine(directory, "events.log");
    private readonly string attachment = Path.Combine(directory, "Proactiview.txt");
    private readonly TimeProvider time = clock ?? TimeProvider.System;
    private readonly Lock gate = new();
    private Task tail = Task.CompletedTask;
    private readonly record struct Entry(DateTimeOffset At, string Day, string Line);
    private readonly Queue<Entry> entries = new();
    private int bytes;
    private bool loaded;
    private DateTimeOffset latest;

    public void Record(DiagnosticEvent kind, TimeSpan? elapsed = null)
    {
        if (!Enum.IsDefined(kind)) return;
        int? duration = elapsed is { } span ? (int)Math.Clamp(span.TotalMilliseconds, 0, 86_400_000) : null;
        _ = Enqueue(at =>
        {
            if (kind == DiagnosticEvent.AppStarted) DeleteAttachment();
            Update(at, kind, duration);
        });
    }

    private static string SettingsHeader(Settings settings)
    {
        static string Yes(bool enabled) => enabled ? "tak" : "nie";
        var models = settings.Order.Select(id => id switch
        {
            "openai" => "GPT Live", "duplex" => "Duplex", "live" => "Gemini Live 1", _ => "Gemini"
        });
        var shared = settings.DuplexUseGemini;
        var duplex = shared ? settings.AllowGoogleSearch : settings.AllowDuplexSearch;
        return "Ustawienia w chwili zgłoszenia\r\n"
            + "Dodatkowa ochrona przed echem – " + (settings.EchoProtection ? "włączona" : "wyłączona") + "\r\n"
            + "Kolejność modeli – " + string.Join(", ", models) + "\r\n"
            + $"Wyszukiwanie – Gemini {Yes(settings.AllowGoogleSearch)}, GPT Live {Yes(settings.AllowOpenAiSearch)}, "
            + $"Duplex {Yes(duplex)}" + (shared ? " (jak Gemini)" : "") + "\r\n"
            + $"Opisowe nazwy zdjęć – {Yes(settings.FriendlyCaptureNames)}, data i godzina – {Yes(settings.CaptureNameDateTime)}\r\n\r\n";
    }

    public async Task<string> PrepareReportAsync(Settings? settings = null)
    {
        var header = settings is null ? "" : SettingsHeader(settings);
        // Migawka czeka na wcześniejsze zapisy i nie zawiera surowych danych z dysku.
        if (!await Enqueue(now =>
        {
            Update(now, null, null);
            File.WriteAllText(attachment, Render(header));
        }).ConfigureAwait(false)) throw new IOException();
        return attachment;
    }

    public void DeleteAttachment()
    {
        if (!Path.IsPathFullyQualified(directory)) return;
        try { File.Delete(attachment); }
        catch (Exception ex) when (LocalStore.IsStorageError(ex)) { }
    }

    public Task FlushAsync()
    {
        lock (gate) return tail;
    }

    private Task<bool> Enqueue(Action<DateTimeOffset> action)
    {
        lock (gate)
        {
            var now = time.GetUtcNow();
            var next = tail.ContinueWith(_ =>
            {
                try { action(now); return true; }
                catch (Exception ex) when (LocalStore.IsStorageError(ex))
                {
                    loaded = false;
                    return false;
                }
            }, TaskScheduler.Default);
            tail = next;
            return next;
        }
    }

    private void Update(DateTimeOffset now, DiagnosticEvent? kind, int? duration)
    {
        if (!Path.IsPathFullyQualified(directory)) throw new IOException();
        var cutoff = now.AddHours(-24);
        if (now < latest) loaded = false;
        var compact = !loaded;
        if (!loaded)
        {
            Directory.CreateDirectory(directory);
            entries.Clear();
            bytes = 0;
            latest = default;
            if (File.Exists(journal)) Load(cutoff, now);
            loaded = true;
        }
        var line = kind.HasValue ? Add(now, kind.Value, duration) : null;
        compact |= Trim(cutoff);
        if (compact)
        {
            var temporary = journal + ".tmp";
            try
            {
                File.WriteAllText(temporary, Render(""));
                File.Move(temporary, journal, overwrite: true);
            }
            finally { File.Delete(temporary); }
        }
        else if (line != null) File.AppendAllText(journal, line);
    }

    private bool Trim(DateTimeOffset cutoff)
    {
        var removed = false;
        while (entries.TryPeek(out var item) && (item.At <= cutoff || bytes > MaximumBytes))
        {
            var old = entries.Dequeue();
            bytes -= old.Line.Length;
            if (!entries.TryPeek(out var next) || next.Day != old.Day) bytes -= old.Day.Length;
            removed = true;
        }
        return removed;
    }

    private string Render(string header)
    {
        int remaining = MaximumBytes - Encoding.UTF8.GetByteCount(header);
        var report = new StringBuilder(header, header.Length + bytes);
        var pending = bytes;
        string? day = null;
        foreach (var item in entries)
        {
            bool newDay = day != item.Day;
            if (newDay) pending -= item.Day.Length;
            day = item.Day;
            if (pending + item.Day.Length <= remaining)
            {
                if (newDay || report.Length == header.Length) report.Append(day);
                report.Append(item.Line);
            }
            pending -= item.Line.Length;
        }
        return report.ToString();
    }

    private void Load(DateTimeOffset cutoff, DateTimeOffset now)
    {
        // Czytaj od nagłówka dnia, ograniczając kolejkę również w czasie odczytu.
        using var reader = new StreamReader(journal);
        string? date = null;
        while (reader.ReadLine() is { } raw)
        {
            if (raw.EndsWith(" UTC", StringComparison.Ordinal))
            {
                date = raw.Length == 14 ? raw[..10] : null;
                continue;
            }
            var parts = raw.Split(' ');
            bool legacy = parts[0].EndsWith('Z');
            if (!legacy && date is null) continue;
            var stamp = legacy ? parts[0] : date + "T" + parts[0] + "Z";
            if (parts.Length is < 2 or > 3
                || !DateTimeOffset.TryParseExact(stamp, Timestamps, CultureInfo.InvariantCulture,
                    DateTimeStyles.AssumeUniversal, out var at) || at <= cutoff || at > now || at < latest
                || !Enum.TryParse<DiagnosticEvent>(parts[1], out var kind)
                || !Enum.IsDefined(kind) || parts[1] != kind.ToString()) continue;
            int? duration = null;
            if (parts.Length == 3)
            {
                if (!parts[2].EndsWith("ms", StringComparison.Ordinal)
                    || !int.TryParse(parts[2].AsSpan(0, parts[2].Length - 2), NumberStyles.None,
                        CultureInfo.InvariantCulture, out var value) || value > 86_400_000) continue;
                duration = value;
            }
            Add(at, kind, duration);
            Trim(cutoff);
        }
    }

    private string Add(DateTimeOffset at, DiagnosticEvent kind, int? duration)
    {
        // Wszystkie dozwolone znaki są jednobajtowe w UTF-8. Nie zapisujemy BOM.
        var ms = duration?.ToString(CultureInfo.InvariantCulture);
        var day = at.ToString(Day, CultureInfo.InvariantCulture) + "\r\n";
        var line = at.ToString(Clock, CultureInfo.InvariantCulture) + " " + kind
            + (ms == null ? "" : " " + ms + "ms") + "\r\n";
        var append = entries.Count == 0 || latest.UtcDateTime.Date != at.UtcDateTime.Date ? day + line : line;
        entries.Enqueue(new Entry(at, day, line));
        latest = at;
        bytes += append.Length;
        return append;
    }
}
