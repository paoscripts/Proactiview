using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Threading;
using NAudio;
using NAudio.Wave;

namespace Proactiview;

internal sealed class LiveCall
{
    private enum VideoSource { Off, Camera, Screen }
    private sealed record CaptureFrame(byte[] Jpeg, long Timestamp, DateTime CapturedAt);
    private sealed record PhotoResult(string? FileName, string? Error);
    private sealed class CameraFrames
    {
        public volatile CaptureFrame? Latest;
    }

    private static readonly SemaphoreSlim CameraAccess = new(1, 1);
    private readonly Dispatcher dispatcher;
    private readonly GeminiLive live;
    private readonly CallOutput output;
    private readonly LocalStore store;
    private readonly Settings settings;
    private readonly string apiKey;
    private readonly Strings strings;
    private readonly CancellationTokenSource lifetime = new();
    private readonly DispatcherTimer saveTimer;
    private readonly object outputGate = new();
    private readonly StringBuilder[] textParts = [new(), new()];
    private readonly int[] positions = [-1, -1];
    private WaveInEvent? input;
    private CancellationTokenSource? videoCapture;
    private CameraFrames? videoFrames;
    private VideoSource videoSource = VideoSource.Camera;
    private int microphoneToken;
    private int cameraToken;
    private bool ready;
    private bool hadConnection;
    private bool ended;
    private bool dirty;
    private bool connectedCue;
    private bool enableMicCue;
    private bool enableVideoCue;
    private bool findingCameras;
    private bool savingPhoto;

    public event Action? Changed;
    public event Action? TranscriptChanged;
    public event Action<string>? Ended;
    public event Action? SavingFailed;
    public event Action<string>? PhotoNotice;

    public Conversation Conversation { get; private set; }
    public bool HasMicrophoneError { get; private set; }
    public string? VideoError { get; private set; }
    public bool MicrophoneEnabled { get; private set; } = true;
    public bool CameraEnabled => videoSource == VideoSource.Camera;
    public bool SharingScreen => videoSource == VideoSource.Screen;
    public bool CanTakePhoto => !ended && ready && CameraEnabled && videoFrames?.Latest is not null && !savingPhoto;
    public CameraDevice[] Cameras { get; private set; } = [];
    public CameraDevice? SelectedCamera { get; private set; }

    public LiveCall(Dispatcher dispatcher, LocalStore store, Settings settings, CallOutput output, string apiKey,
        string instruction, Conversation? previous)
    {
        this.dispatcher = dispatcher;
        this.store = store;
        this.settings = settings;
        this.apiKey = apiKey;
        strings = new Strings(settings.Language);
        this.output = output;
        Conversation = previous is null ? Conversation.New() : previous with { Transcript = [.. previous.Transcript] };
        live = new GeminiLive(apiKey, instruction + "\n\nVideo may show the Windows desktop. When it does, "
            + "describe the relevant window or control by its label and location in the user's language.",
            settings.Voice, Conversation.Transcript.ToArray());
        live.Ready += () => OnUi(Ready);
        live.Reconnecting += () => OnUi(Reconnecting);
        live.FirstAudioSent += token => OnUi(() => AudioSent(token));
        live.FirstVideoSent += token => OnUi(() => VideoSent(token));
        live.Audio += pcm =>
        {
            lock (outputGate)
                if (!ended) output.Play(pcm);
        };
        live.Interrupted += () =>
        {
            lock (outputGate)
                if (!ended) output.Interrupt();
        };
        live.Transcript += (gemini, text) => OnUi(() => SetTranscript(gemini, text));
        live.TurnComplete += () => OnUi(CompleteTurn);
        live.CaptureRequested = CaptureForGeminiAsync;
        saveTimer = new DispatcherTimer(TimeSpan.FromMilliseconds(800), DispatcherPriority.Background,
            (_, _) => SaveTranscript(), dispatcher);
    }

    public async Task RunAsync()
    {
        try
        {
            output.Start();
            output.Failed += OnOutputFailed;
            _ = FindCamerasAsync();
            var result = await Task.Run(() => live.RunAsync(lifetime.Token));
            End(result);
        }
        catch (Exception ex) when (ex is MmException or InvalidOperationException)
        {
            End("call_audio_error");
        }
        finally { lifetime.Dispose(); }
    }

    private void OnOutputFailed() => OnUi(() => End("call_audio_error"));

    private void OnUi(Action action) => dispatcher.BeginInvoke(DispatcherPriority.Normal, () =>
    {
        if (!ended) action();
    });

    private void Ready()
    {
        ready = true;
        hadConnection = true;
        if (input is null && MicrophoneEnabled) StartMicrophone();
        if (videoCapture is null) StartVideo();
        Changed?.Invoke();
    }

    private void Reconnecting()
    {
        ready = false;
        output.Interrupt();
        CompleteTurn();
        Changed?.Invoke();
    }

    public void ToggleMicrophone()
    {
        MicrophoneEnabled = !MicrophoneEnabled;
        HasMicrophoneError = false;
        enableMicCue = MicrophoneEnabled;
        if (MicrophoneEnabled)
        {
            if (ready) StartMicrophone();
        }
        else
        {
            StopMicrophone();
            output.Play(Cue.Disable);
        }
        Changed?.Invoke();
    }

    private void StartMicrophone()
    {
        var token = live.ReplaceMicrophone();
        microphoneToken = token;
        var device = new WaveInEvent { DeviceNumber = -1, WaveFormat = new WaveFormat(16_000, 16, 1), BufferMilliseconds = 40 };
        device.DataAvailable += (_, args) =>
        {
            if (!settings.EchoProtection || !output.IsSpeaking)
                live.SendAudio(token, args.Buffer.AsSpan(0, args.BytesRecorded));
        };
        device.RecordingStopped += (_, args) =>
        {
            if (args.Exception is not null) OnUi(() => MicrophoneFailed(token));
        };
        try
        {
            device.StartRecording();
            input = device;
        }
        catch (Exception ex) when (ex is MmException or InvalidOperationException or UnauthorizedAccessException)
        {
            DisposeInput(device);
            MicrophoneFailed(token);
        }
    }

    private void StopMicrophone()
    {
        microphoneToken = live.ReplaceMicrophone();
        var device = input;
        input = null;
        if (device is not null) DisposeInput(device);
    }

    private static void DisposeInput(WaveInEvent device)
    {
        try { device.Dispose(); }
        catch (MmException) { }
    }

    private void MicrophoneFailed(int token)
    {
        if (token != microphoneToken) return;
        StopMicrophone();
        MicrophoneEnabled = false;
        HasMicrophoneError = true;
        Changed?.Invoke();
    }

    private void AudioSent(int token)
    {
        if (!ready || !MicrophoneEnabled || token != microphoneToken) return;
        if (!connectedCue)
        {
            connectedCue = true;
            output.Play(Cue.Connect);
        }
        else if (enableMicCue) output.Play(Cue.Enable);
        enableMicCue = false;
        Changed?.Invoke();
    }

    private async Task FindCamerasAsync()
    {
        if (findingCameras) return;
        findingCameras = true;
        try
        {
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
            timeout.CancelAfter(TimeSpan.FromSeconds(15));
            Cameras = await Task.Run(() => Webcam.FindAsync(timeout.Token));
            if (ended) return;
            SelectedCamera = Cameras.FirstOrDefault(device => device.Id == settings.CameraId) ?? Cameras.FirstOrDefault();
            if (!CameraEnabled) return;
            if (SelectedCamera is null) VideoFailed(VideoSource.Camera);
            else if (ready) StartVideo();
        }
        catch (Exception ex) when (IsVideoFailure(ex))
        {
            if (!ended && CameraEnabled) VideoFailed(VideoSource.Camera);
        }
        finally
        {
            findingCameras = false;
            if (!ended) Changed?.Invoke();
        }
    }

    public void ToggleCamera() => ChangeVideoSource(CameraEnabled ? VideoSource.Off : VideoSource.Camera);

    public void ToggleScreenShare() => ChangeVideoSource(SharingScreen ? VideoSource.Off : VideoSource.Screen);

    private void ChangeVideoSource(VideoSource source)
    {
        StopVideo();
        videoSource = source;
        enableVideoCue = source != VideoSource.Off;
        VideoError = null;
        if (source == VideoSource.Off) output.Play(Cue.Disable);
        else if (source == VideoSource.Camera && SelectedCamera is null) _ = FindCamerasAsync();
        else if (ready) StartVideo();
        Changed?.Invoke();
    }

    public void SelectCamera(CameraDevice device)
    {
        if (SelectedCamera == device) return;
        SelectedCamera = device;
        if (CameraEnabled && ready)
        {
            enableVideoCue = true;
            StartVideo();
        }
        else output.Play(Cue.Enable);
        Changed?.Invoke();
    }

    private void StartVideo()
    {
        var source = videoSource;
        var device = SelectedCamera;
        if (source == VideoSource.Off || (source == VideoSource.Camera && device is null)) return;
        if (videoCapture is not null) StopVideo();
        var token = cameraToken;
        var cancellation = new CancellationTokenSource();
        videoCapture = cancellation;
        var frames = new CameraFrames();
        videoFrames = frames;
        _ = CaptureAsync();

        async Task CaptureAsync()
        {
            try
            {
                void Send(byte[] jpeg)
                {
                    frames.Latest = new CaptureFrame(jpeg, Stopwatch.GetTimestamp(), DateTime.Now);
                    live.SendVideo(token, jpeg);
                }
                if (source == VideoSource.Screen) await DesktopVideo.CaptureAsync(Send, cancellation.Token);
                else
                {
                    await CameraAccess.WaitAsync(cancellation.Token);
                    try { await Webcam.CaptureAsync(device!, Send, cancellation.Token); }
                    finally { CameraAccess.Release(); }
                }
            }
            catch (Exception ex) when (IsVideoFailure(ex))
            {
                if (!ended && !cancellation.IsCancellationRequested && token == cameraToken) VideoFailed(source);
            }
            finally
            {
                if (videoCapture == cancellation) videoCapture = null;
                cancellation.Dispose();
            }
        }
    }

    private static bool IsVideoFailure(Exception ex) =>
        ex is COMException or InvalidOperationException or UnauthorizedAccessException
            or ArgumentException or OperationCanceledException or NotSupportedException or System.IO.IOException
            or TimeoutException or Win32Exception;

    private void StopVideo()
    {
        cameraToken = live.ReplaceCamera();
        videoFrames = null;
        videoCapture?.Cancel();
        videoCapture = null;
    }

    public async Task TakePhotoAsync()
    {
        if (ended) return;
        var result = await CaptureAsync(screenshot: false, null, userNamed: false, requireMicrophone: false, lifetime.Token);
        if (!ended && result.Error is not null) PhotoNotice?.Invoke("call_photo_failed");
    }

    private async Task<object> CaptureForGeminiAsync(bool screenshot, string? name, bool userNamed, CancellationToken cancellation)
    {
        var result = await dispatcher.InvokeAsync(() => CaptureAsync(screenshot, name, userNamed, requireMicrophone: true, cancellation),
            DispatcherPriority.Normal, cancellation).Task.Unwrap();
        if (result.Error is not null) return new { error = result.Error };
        return new { saved = true, fileName = result.FileName,
            location = settings.CaptureFolder is null ? "Pictures/Proactiview" : "Selected capture folder" };
    }

    private async Task<PhotoResult> CaptureAsync(bool screenshot, string? title, bool userNamed, bool requireMicrophone, CancellationToken cancellation)
    {
        if (requireMicrophone && !MicrophoneEnabled)
            return new(null, "Live voice input is paused or unavailable");
        if (savingPhoto) return new(null, "A photo is already being saved");
        var frame = videoFrames?.Latest;
        if (ended || !ready) return new(null, "The call is unavailable");
        var current = frame is not null && Stopwatch.GetElapsedTime(frame.Timestamp) <= TimeSpan.FromSeconds(3);
        if (!screenshot && (!CameraEnabled || !current)) return new(null, "The active camera has no fresh frame");
        var fromLive = current && (screenshot ? SharingScreen : CameraEnabled) ? frame : null;

        savingPhoto = true;
        Changed?.Invoke();
        string? fileName = null;
        try
        {
            fileName = await Task.Run(async () =>
            {
                byte[] jpeg = fromLive?.Jpeg ?? DesktopVideo.CapturePrimaryDisplay();
                DateTime capturedAt = fromLive?.CapturedAt ?? DateTime.Now;
                if (!settings.FriendlyCaptureNames && !userNamed) title = null;
                if (settings.FriendlyCaptureNames && CallPhoto.CleanName(title, "").Length == 0)
                {
                    title = await CallPhoto.SuggestNameAsync(apiKey, strings.Language, jpeg, cancellation);
                    if (CallPhoto.CleanName(title, "").Length == 0)
                        title = strings[screenshot ? "capture_screen_kind" : "capture_photo_kind"];
                }
                return await CallPhoto.SaveAsync(CallPhoto.Folder(settings.CaptureFolder), jpeg, screenshot, title,
                    settings.CaptureNameDateTime, capturedAt, cancellation);
            }, cancellation);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Security.SecurityException
            or Win32Exception or InvalidOperationException or ArgumentException)
        {
            return new(null, "The device could not save the image to the capture folder");
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested)
        {
            return new(null, "Photo capture was cancelled");
        }
        finally
        {
            savingPhoto = false;
            if (!ended) Changed?.Invoke();
        }
        output.Play(Cue.Photo);
        if (!ended) PhotoNotice?.Invoke("capture_saved");
        return new(fileName, null);
    }

    private void VideoSent(int token)
    {
        if (!ready || videoSource == VideoSource.Off || token != cameraToken) return;
        if (enableVideoCue) output.Play(Cue.Enable);
        enableVideoCue = false;
        Changed?.Invoke();
    }

    private void VideoFailed(VideoSource source)
    {
        StopVideo();
        videoSource = VideoSource.Off;
        VideoError = source == VideoSource.Screen ? "screen_share_error" : "camera_error";
        Changed?.Invoke();
    }

    private void SetTranscript(bool gemini, string text)
    {
        var speaker = gemini ? 1 : 0;
        var body = textParts[speaker].Append(text).ToString().Trim();
        if (body.Length == 0) return;
        var line = new TranscriptLine(gemini, body);
        if (positions[speaker] == -1)
        {
            positions[speaker] = Conversation.Transcript.Count;
            Conversation.Transcript.Add(line);
        }
        else Conversation.Transcript[positions[speaker]] = line;
        dirty = true;
        if (!saveTimer.IsEnabled) saveTimer.Start();
        TranscriptChanged?.Invoke();
    }

    private void CompleteTurn()
    {
        foreach (var part in textParts) part.Clear();
        Array.Fill(positions, -1);
        SaveTranscript();
    }

    private void SaveTranscript()
    {
        saveTimer.Stop();
        if (!dirty) return;
        try
        {
            Conversation = Conversation with { Updated = DateTimeOffset.Now };
            store.SaveConversation(Conversation);
            dirty = false;
        }
        catch (Exception ex) when (LocalStore.IsStorageError(ex))
        {
            SavingFailed?.Invoke();
        }
    }

    public void End(string status = "call_ended")
    {
        lock (outputGate)
        {
            if (ended) return;
            ended = true;
            output.Interrupt();
        }
        lifetime.Cancel();
        output.Failed -= OnOutputFailed;
        StopMicrophone();
        StopVideo();
        SaveTranscript();
        if (hadConnection) output.Play(Cue.Disconnect);
        Ended?.Invoke(status);
    }
}
