using System.Buffers.Binary;
using System.Diagnostics;
using System.IO;
using System.Net.Http;
using NAudio.Vorbis;
using NAudio.Wave;
using NAudio.Wave.SampleProviders;

namespace Proactiview;

internal enum Cue { Connect, Disconnect, Enable, Disable, Photo }

internal sealed class CallOutput : IWaveProvider, IDisposable
{
    private const int LatencyMs = 90;
    private readonly object gate = new();
    private readonly WaveFormat format = new(24_000, 16, 1);
    private readonly BufferedWaveProvider speech;
    private readonly Queue<Cue> cues = new();
    private readonly Dictionary<Cue, byte[]> samples = [];
    private WaveOutEvent? output;
    private long speechUntil;
    private long cueUntil;
    private int cueOffset;

    public CallOutput()
    {
        speech = new BufferedWaveProvider(format)
        {
            BufferDuration = TimeSpan.FromSeconds(45),
            DiscardOnBufferOverflow = true,
            ReadFully = true
        };
        foreach (var cue in Enum.GetValues<Cue>())
        {
            var resource = $"Proactiview.Sounds.{cue.ToString().ToLowerInvariant()}.ogg";
            using var stream = typeof(CallOutput).Assembly.GetManifestResourceStream(resource)
                ?? throw new InvalidOperationException($"Missing sound {resource}.");
            using var reader = new VorbisWaveReader(stream);
            ISampleProvider sample = reader.WaveFormat.Channels == 2 ? new StereoToMonoSampleProvider(reader) : reader;
            var resampled = new SampleToWaveProvider16(new WdlResamplingSampleProvider(sample, format.SampleRate));
            using var decoded = new MemoryStream();
            var buffer = new byte[4096];
            int count;
            while ((count = resampled.Read(buffer, 0, buffer.Length)) > 0) decoded.Write(buffer, 0, count);
            samples[cue] = decoded.ToArray();
        }
    }

    public WaveFormat WaveFormat => format;
    public event Action? Failed;

    public void Start()
    {
        if (output?.PlaybackState == PlaybackState.Playing) return;
        Stop();
        var device = new WaveOutEvent { DesiredLatency = LatencyMs, NumberOfBuffers = 3 };
        try
        {
            device.Init(this);
            device.PlaybackStopped += PlaybackStopped;
            device.Play();
            output = device;
        }
        catch
        {
            device.PlaybackStopped -= PlaybackStopped;
            device.Dispose();
            throw;
        }
    }

    private void PlaybackStopped(object? sender, StoppedEventArgs args)
    {
        if (args.Exception is not null) Failed?.Invoke();
    }

    public bool IsSpeaking
    {
        get { lock (gate) return speech.BufferedBytes > 0 || Stopwatch.GetTimestamp() < speechUntil; }
    }

    public bool HasPendingCues
    {
        get
        {
            lock (gate) return output?.PlaybackState == PlaybackState.Playing
                && (cues.Count > 0 || Stopwatch.GetTimestamp() < cueUntil);
        }
    }

    public void Play(byte[] pcm)
    {
        lock (gate)
        {
            var length = pcm.Length & ~1;
            if (length > 0 && length <= speech.BufferLength - speech.BufferedBytes)
                speech.AddSamples(pcm, 0, length);
        }
    }

    public void Interrupt()
    {
        lock (gate) speech.ClearBuffer();
    }

    public void Play(Cue cue)
    {
        lock (gate) cues.Enqueue(cue);
    }

    public int Read(byte[] buffer, int offset, int count)
    {
        lock (gate)
        {
            if (speech.BufferedBytes > 0)
                speechUntil = Stopwatch.GetTimestamp() + (LatencyMs + 70) * Stopwatch.Frequency / 1000;
            speech.Read(buffer, offset, count);
            var end = offset + count;
            while (offset + 1 < end && cues.TryPeek(out var cue))
            {
                cueUntil = Stopwatch.GetTimestamp() + (LatencyMs + 30) * Stopwatch.Frequency / 1000;
                var sample = samples[cue];
                while (offset + 1 < end && cueOffset + 1 < sample.Length)
                {
                    var target = buffer.AsSpan(offset, 2);
                    var mixed = BinaryPrimitives.ReadInt16LittleEndian(target)
                        + BinaryPrimitives.ReadInt16LittleEndian(sample.AsSpan(cueOffset, 2));
                    BinaryPrimitives.WriteInt16LittleEndian(target, (short)Math.Clamp(mixed, short.MinValue, short.MaxValue));
                    offset += 2;
                    cueOffset += 2;
                }
                if (cueOffset + 1 < sample.Length) break;
                cues.Dequeue();
                cueOffset = 0;
            }
            return count;
        }
    }

    public void Stop()
    {
        if (output is not null)
        {
            output.PlaybackStopped -= PlaybackStopped;
            output.Dispose();
            output = null;
        }
        lock (gate)
        {
            cues.Clear();
            cueOffset = 0;
            speechUntil = 0;
            cueUntil = 0;
            speech.ClearBuffer();
        }
    }

    public void Dispose() => Stop();
}

internal sealed class VoicePreview : IDisposable
{
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(20) };
    public static readonly string[] Voices = ["", "Aoede", "Charon", "Fenrir", "Kore", "Leda", "Orus", "Puck", "Zephyr"];
    private CancellationTokenSource? active;

    public async Task<bool> PlayAsync(string voice, string key, string text, bool useDemo)
    {
        Stop();
        using var request = new CancellationTokenSource();
        active = request;
        try
        {
            var file = voice switch { "" => "zephyr", "Aoede" => "aoeda", _ => voice.ToLowerInvariant() };
            var url = $"https://firebase.google.com/static/docs/ai-logic/audio/voices/chirp3-hd-{file}.wav";
            var identity = useDemo ? "sample:demo:" + url : $"sample:gemini-3.8-flash-lite-tts:{voice}\n{text}";
            var bytes = await Task.Run(() => VoiceCache.Default.Read(identity), request.Token);
            var download = bytes is null;
            if (download && !useDemo && key.Length == 0) return false;
            bytes ??= useDemo ? await Http.GetByteArrayAsync(url, request.Token)
                : await GeminiVoices.SampleAsync(key, voice, text, request.Token);
            request.Token.ThrowIfCancellationRequested();
            using var stream = new MemoryStream(bytes, writable: false);
            using var wave = new WaveFileReader(stream);
            if (download) await Task.Run(() => VoiceCache.Default.Write(identity, bytes), request.Token);
            using var output = new WaveOutEvent();
            var done = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            output.PlaybackStopped += (_, args) =>
            {
                if (args.Exception is { } error) done.TrySetException(error);
                else done.TrySetResult();
            };
            output.Init(wave);
            output.Play();
            await done.Task.WaitAsync(request.Token);
        }
        catch (OperationCanceledException) when (request.IsCancellationRequested) { }
        finally
        {
            if (active == request) active = null;
        }
        return true;
    }

    public void Stop()
    {
        active?.Cancel();
        active = null;
    }

    public void Dispose() => Stop();
}
