using System.Buffers.Binary;
using System.Diagnostics;
using System.IO;
using System.Net.Http;
using NAudio.Vorbis;
using NAudio.Wave;
using NAudio.Wave.SampleProviders;

namespace Proactiview;

internal enum Cue { Connect, Disconnect, Enable, Disable }

internal sealed class CallOutput : IWaveProvider, IDisposable
{
    private const int LatencyMs = 90;
    private readonly object gate = new();
    private readonly WaveFormat format = new(24_000, 16, 1);
    private readonly BufferedWaveProvider speech;
    private readonly Queue<byte[]> stagedSpeech = new();
    private readonly Queue<byte[]> completeSpeech = new();
    private const int MaxBufferedBytes = 24_000 * 2 * 600;
    private bool waitForComplete;
    private int stagedBytes;
    private int completeBytes;
    private int speechOffset;
    private bool stagedOverflow;
    private readonly Queue<Cue> cues = new();
    private readonly Dictionary<Cue, byte[]> samples = [];
    private readonly byte[] processed = new byte[8192];
    private SonicSpeech? sonic;
    private bool sonicPending;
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
        get { lock (gate) return HasSpeech || Stopwatch.GetTimestamp() < speechUntil; }
    }

    private bool HasSpeech => waitForComplete ? completeBytes > 0 : speech.BufferedBytes > 0;

    public bool HasPendingCues
    {
        get
        {
            lock (gate) return output?.PlaybackState == PlaybackState.Playing
                && (cues.Count > 0 || Stopwatch.GetTimestamp() < cueUntil);
        }
    }

    public bool TrySetSpeechSpeed(double speed, bool waitForComplete = false)
    {
        lock (gate)
        {
            sonic?.Dispose();
            sonic = null;
            sonicPending = false;
            ClearSpeech();
            this.waitForComplete = waitForComplete;
            if (speed == 1) return true;
            try
            {
                sonic = new SonicSpeech(format.SampleRate, speed);
                return true;
            }
            catch (Exception ex) when (ex is DllNotFoundException or BadImageFormatException or
                EntryPointNotFoundException or InvalidOperationException)
            {
                return false;
            }
        }
    }

    public void Play(byte[] pcm)
    {
        lock (gate)
        {
            var length = pcm.Length & ~1;
            if (length == 0) return;
            if (sonic is null) QueueSpeech(pcm, length);
            else
            {
                sonic.Write(pcm, length);
                sonicPending = true;
                DrainSonic(sonic, play: true);
            }
        }
    }

    public void FinishSpeech()
    {
        lock (gate)
        {
            FlushSonic(play: true);
            while (stagedSpeech.TryDequeue(out var part)) completeSpeech.Enqueue(part);
            completeBytes += stagedBytes;
            stagedBytes = 0;
            stagedOverflow = false;
        }
    }

    public void Interrupt()
    {
        lock (gate)
        {
            ClearSpeech();
            FlushSonic(play: false);
        }
    }

    private void FlushSonic(bool play)
    {
        if (!sonicPending || sonic is not { } processor) return;
        sonicPending = false;
        processor.Flush();
        DrainSonic(processor, play);
    }

    private void DrainSonic(SonicSpeech processor, bool play)
    {
        int length;
        while ((length = processor.Read(processed)) != 0)
            if (play) QueueSpeech(processed, length);
    }

    private void QueueSpeech(byte[] pcm, int length)
    {
        if (!waitForComplete)
        {
            if (length <= speech.BufferLength - speech.BufferedBytes) speech.AddSamples(pcm, 0, length);
            return;
        }
        if (stagedOverflow) return;
        if (length > MaxBufferedBytes - stagedBytes - completeBytes)
        {
            stagedSpeech.Clear();
            stagedBytes = 0;
            stagedOverflow = true;
            return;
        }
        stagedSpeech.Enqueue(pcm.AsSpan(0, length).ToArray());
        stagedBytes += length;
    }

    private void ClearSpeech()
    {
        speech.ClearBuffer();
        stagedSpeech.Clear();
        completeSpeech.Clear();
        stagedBytes = completeBytes = speechOffset = 0;
        stagedOverflow = false;
        speechUntil = 0;
    }

    private void ReadCompleteSpeech(Span<byte> buffer)
    {
        while (!buffer.IsEmpty && completeSpeech.TryPeek(out var part))
        {
            var count = Math.Min(buffer.Length, part.Length - speechOffset);
            part.AsSpan(speechOffset, count).CopyTo(buffer);
            buffer = buffer[count..];
            completeBytes -= count;
            speechOffset += count;
            if (speechOffset == part.Length)
            {
                completeSpeech.Dequeue();
                speechOffset = 0;
            }
        }
        buffer.Clear();
    }

    public void Play(Cue cue)
    {
        lock (gate) cues.Enqueue(cue);
    }

    public int Read(byte[] buffer, int offset, int count)
    {
        lock (gate)
        {
            if (HasSpeech)
                speechUntil = Stopwatch.GetTimestamp() + (LatencyMs + 70) * Stopwatch.Frequency / 1000;
            if (waitForComplete) ReadCompleteSpeech(buffer.AsSpan(offset, count));
            else speech.Read(buffer, offset, count);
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
            cueUntil = 0;
            ClearSpeech();
            FlushSonic(play: false);
        }
    }

    public void Dispose()
    {
        Stop();
        lock (gate)
        {
            sonic?.Dispose();
            sonic = null;
        }
    }
}

internal sealed class VoicePreview : IDisposable
{
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(20) };
    public static readonly string[] Voices = ["", "Aoede", "Charon", "Fenrir", "Kore", "Leda", "Orus", "Puck", "Zephyr"];
    private CancellationTokenSource? active;

    public async Task PlayAsync(string voice, string key, string text, bool useDemo)
    {
        Stop();
        using var request = new CancellationTokenSource();
        active = request;
        try
        {
            var file = voice switch { "" => "zephyr", "Aoede" => "aoeda", _ => voice.ToLowerInvariant() };
            var url = $"https://firebase.google.com/static/docs/ai-logic/audio/voices/chirp3-hd-{file}.wav";
            var bytes = useDemo ? await Http.GetByteArrayAsync(url, request.Token)
                : await GeminiVoices.SampleAsync(key, voice, text, request.Token);
            request.Token.ThrowIfCancellationRequested();
            using var stream = new MemoryStream(bytes, writable: false);
            using var wave = new WaveFileReader(stream);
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
    }

    public void Stop()
    {
        active?.Cancel();
        active = null;
    }

    public void Dispose() => Stop();
}
