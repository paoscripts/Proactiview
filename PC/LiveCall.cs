using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Threading;
using NAudio;
using NAudio.Wave;

namespace Proactiview;

internal sealed class LiveCall
{
    private static readonly SemaphoreSlim CameraAccess = new(1, 1);
    private readonly Dispatcher dispatcher;
    private readonly GeminiLive live;
    private readonly CallOutput output;
    private readonly LocalStore store;
    private readonly Settings settings;
    private readonly CancellationTokenSource lifetime = new();
    private readonly DispatcherTimer saveTimer;
    private readonly object outputGate = new();
    private readonly StringBuilder[] textParts = [new(), new()];
    private readonly int[] positions = [-1, -1];
    private WaveInEvent? input;
    private CancellationTokenSource? cameraCapture;
    private int microphoneToken;
    private int cameraToken;
    private bool ready;
    private bool hadConnection;
    private bool ended;
    private bool dirty;
    private bool connectedCue;
    private bool enableMicCue;
    private bool enableCameraCue;
    private bool findingCameras;

    public event Action? Changed;
    public event Action? TranscriptChanged;
    public event Action<string>? Ended;
    public event Action? SavingFailed;

    public Conversation Conversation { get; private set; }
    public string Status { get; private set; } = "call_connecting";
    public string MicrophoneStatus { get; private set; } = "mic_starting";
    public string CameraStatus { get; private set; } = "camera_starting";
    public bool MicrophoneEnabled { get; private set; } = true;
    public bool CameraEnabled { get; private set; } = true;
    public CameraDevice[] Cameras { get; private set; } = [];
    public CameraDevice? SelectedCamera { get; private set; }

    public LiveCall(Dispatcher dispatcher, LocalStore store, Settings settings, CallOutput output, string apiKey,
        string instruction, Conversation? previous)
    {
        this.dispatcher = dispatcher;
        this.store = store;
        this.settings = settings;
        this.output = output;
        Conversation = previous is null ? Conversation.New() : previous with { Transcript = [.. previous.Transcript] };
        live = new GeminiLive(apiKey, instruction, settings.Voice, Conversation.Transcript.ToArray());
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
        Status = MicrophoneEnabled ? "call_preparing_audio" : "call_connected";
        if (input is null && MicrophoneEnabled) StartMicrophone();
        if (cameraCapture is null && CameraEnabled && SelectedCamera is not null) StartCamera();
        Changed?.Invoke();
    }

    private void Reconnecting()
    {
        ready = false;
        output.Interrupt();
        CompleteTurn();
        Status = "call_reconnecting";
        Changed?.Invoke();
    }

    public void ToggleMicrophone()
    {
        MicrophoneEnabled = !MicrophoneEnabled;
        enableMicCue = MicrophoneEnabled;
        if (MicrophoneEnabled)
        {
            MicrophoneStatus = "mic_starting";
            if (ready) StartMicrophone();
        }
        else
        {
            StopMicrophone();
            MicrophoneStatus = "mic_off";
            if (ready) Status = "call_connected";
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
        MicrophoneStatus = "mic_error";
        if (ready) Status = "call_connected";
        Changed?.Invoke();
    }

    private void AudioSent(int token)
    {
        if (!ready || !MicrophoneEnabled || token != microphoneToken) return;
        Status = "call_connected";
        MicrophoneStatus = "mic_on";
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
            if (SelectedCamera is null) CameraFailed();
            else if (ready) StartCamera();
        }
        catch (Exception ex) when (IsCameraFailure(ex))
        {
            if (!ended && CameraEnabled) CameraFailed();
        }
        finally
        {
            findingCameras = false;
            if (!ended) Changed?.Invoke();
        }
    }

    public void ToggleCamera()
    {
        CameraEnabled = !CameraEnabled;
        enableCameraCue = CameraEnabled;
        if (CameraEnabled)
        {
            CameraStatus = "camera_starting";
            if (SelectedCamera is null) _ = FindCamerasAsync();
            else if (ready) StartCamera();
        }
        else
        {
            StopCamera();
            CameraStatus = "camera_off";
            output.Play(Cue.Disable);
        }
        Changed?.Invoke();
    }

    public void SelectCamera(CameraDevice device)
    {
        if (SelectedCamera == device) return;
        SelectedCamera = device;
        if (CameraEnabled && ready) StartCamera();
        Changed?.Invoke();
    }

    private void StartCamera()
    {
        if (SelectedCamera is not { } device) return;
        StopCamera();
        var token = cameraToken;
        CameraStatus = "camera_starting";
        var cancellation = new CancellationTokenSource();
        cameraCapture = cancellation;
        _ = RunCameraAsync();

        async Task RunCameraAsync()
        {
            try
            {
                await CameraAccess.WaitAsync(cancellation.Token);
                try { await Webcam.CaptureAsync(device, jpeg => live.SendVideo(token, jpeg), cancellation.Token); }
                finally { CameraAccess.Release(); }
            }
            catch (Exception ex) when (IsCameraFailure(ex))
            {
                if (!ended && !cancellation.IsCancellationRequested && token == cameraToken) CameraFailed();
            }
            finally
            {
                if (cameraCapture == cancellation) cameraCapture = null;
                cancellation.Dispose();
            }
        }
    }

    private static bool IsCameraFailure(Exception ex) =>
        ex is COMException or InvalidOperationException or UnauthorizedAccessException
            or ArgumentException or OperationCanceledException or NotSupportedException or System.IO.IOException
            or TimeoutException;

    private void StopCamera()
    {
        cameraToken = live.ReplaceCamera();
        cameraCapture?.Cancel();
        cameraCapture = null;
    }

    private void VideoSent(int token)
    {
        if (!ready || !CameraEnabled || token != cameraToken) return;
        CameraStatus = "camera_sharing";
        if (enableCameraCue) output.Play(Cue.Enable);
        enableCameraCue = false;
        Changed?.Invoke();
    }

    private void CameraFailed()
    {
        CameraEnabled = false;
        CameraStatus = "camera_error";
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
        StopCamera();
        SaveTranscript();
        if (hadConnection) output.Play(Cue.Disconnect);
        Ended?.Invoke(status);
    }
}
