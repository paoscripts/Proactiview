package pl.proactivelive.app;

import android.content.Context;
import android.media.projection.MediaProjection;
import android.Manifest;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;

import java.util.ArrayList;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.ExecutorService;
import java.util.function.Consumer;

final class ActiveCall implements GeminiLive.Listener {
    enum MediaState { OFF, STARTING, ON, ERROR }

    private record MediaBeforePause(boolean microphone, boolean camera, boolean flashlight) {}
    private record PendingScreenshot(String name, boolean userNamed, Consumer<CallPhoto.Result> complete) {}

    enum LightResult {
        APPLIED(0, null),
        UNAVAILABLE(R.string.light_unavailable, "The light is missing, busy, or unavailable on this device");

        final int message;
        final String error;

        LightResult(int message, String error) {
            this.message = message;
            this.error = error;
        }
    }

    interface Listener {
        void onStateChanged();
        void onMediaNotice(int message);
        void onTranscriptChanged();
        void onCallEnded(int status);
        default void onScreenSharingStopped() { }
        default boolean requestScreenshotConsent() { return false; }
    }

    final String id;
    final String sessionId = UUID.randomUUID().toString();
    final long startedAt;
    private final Context context;
    private final ExecutorService storage;
    private final Listener listener;
    private final Handler main = new Handler(Looper.getMainLooper());
    record Model(boolean openAi, String key, String voice, boolean webSearch) {}
    private volatile LiveSession gemini;
    private final String instruction;
    private Model model;
    private Model alternative;
    private boolean fallbackUsed;
    private final CallSounds sounds;
    private final PhoneFlashlight flashlight;
    private volatile boolean echoProtection;
    private final List<HistoryStore.Entry> transcript;
    private final Map<Integer, HistoryStore.Entry> changes = new LinkedHashMap<>();
    private final StringBuilder userText = new StringBuilder();
    private final StringBuilder geminiText = new StringBuilder();
    private int userPosition = -1;
    private int geminiPosition = -1;

    MediaState microphoneState;
    MediaState cameraState;
    boolean frontCamera;
    int status = R.string.call_connecting;
    private boolean connected;
    private boolean wasConnected;
    private boolean closed;
    private boolean playbackReady;
    private boolean microphoneStreaming;
    private boolean connectionCuePlayed;
    private boolean microphoneEnableCue;
    private boolean cameraEnableCue;
    private int microphoneToken;
    private int cameraToken;
    private CallAudio.Microphone microphone;
    private CallAudio.Speaker speaker;
    private CommunicationAudio audioRoute;
    private CameraFeed camera;
    private ScreenFeed screenFeed;
    private ScreenFeed screenshotFeed;
    private PendingScreenshot pendingScreenshot;
    private volatile int screenGeneration;
    private volatile int screenToken;
    private String apiKey;
    private MediaBeforePause paused;
    private boolean phoneInterruptionPaused;
    private boolean phoneInterruptionPausedMedia;
    private boolean composingMessage;
    private boolean restoreFlashlight;
    private boolean automaticLightAllowed = true;
    private boolean checkingLight;
    private boolean savingPhoto;

    ActiveCall(Context context, ExecutorService storage, String instruction, Model model, Model alternative,
               boolean echoProtection, boolean microphoneAllowed,
               boolean cameraAllowed, HistoryStore.Conversation conversation,
               List<HistoryStore.Entry> history, Listener listener) {
        this.context = context;
        this.storage = storage;
        this.listener = listener;
        this.echoProtection = echoProtection;
        this.instruction = instruction;
        this.model = model;
        this.alternative = alternative;
        id = conversation == null ? UUID.randomUUID().toString() : conversation.id();
        startedAt = conversation == null ? System.currentTimeMillis() : conversation.startedAt();
        transcript = new ArrayList<>(history);
        microphoneState = microphoneAllowed ? MediaState.STARTING : MediaState.OFF;
        cameraState = cameraAllowed ? MediaState.STARTING : MediaState.OFF;
        gemini = transport();
        sounds = CallSounds.get(context);
        flashlight = new PhoneFlashlight(context, main, listener::onStateChanged);
    }

    private LiveSession transport() {
        return model.openAi
                ? new OpenAiLive(context, instruction, model.voice, transcript, model.webSearch, this)
                : new GeminiLive(instruction, model.voice, transcript, model.webSearch, this);
    }

    void start() {
        apiKey = model.openAi ? "" : model.key;
        gemini.start(model.key);
    }

    boolean canSwitchModel() { return alternative != null; }

    boolean echoProtection() { return echoProtection; }

    void toggleEchoProtection() {
        echoProtection = !echoProtection;
        sounds.play(echoProtection ? CallSounds.Cue.ENABLE : CallSounds.Cue.DISABLE);
    }

    void switchModel() {
        if (closed || alternative == null) return;
        onReconnecting();
        restoreFlashlight |= flashlightOn();
        stopMicrophone();
        stopCamera();
        gemini.close();
        Model previous = model;
        model = alternative;
        alternative = previous;
        gemini = transport();
        connectionCuePlayed = false;
        if (screenFeed != null) screenToken = gemini.replaceCamera();
        listener.onMediaNotice(R.string.model_switched);
        start();
    }

    boolean wantsMicrophone() {
        return microphoneState == MediaState.STARTING || microphoneState == MediaState.ON;
    }

    boolean wantsCamera() {
        return cameraState == MediaState.STARTING || cameraState == MediaState.ON;
    }

    void setMicrophone(boolean enabled) {
        if (isMediaPaused()) return;
        stopMicrophone();
        microphoneState = enabled ? MediaState.STARTING : MediaState.OFF;
        microphoneEnableCue = enabled;
        if (enabled && connected) startMicrophone();
        if (!enabled) sounds.play(CallSounds.Cue.DISABLE);
        listener.onStateChanged();
    }

    void setCamera(boolean enabled) {
        if (isMediaPaused()) return;
        if (enabled) stopScreenSharing(false);
        stopCamera();
        cameraState = enabled ? MediaState.STARTING : MediaState.OFF;
        cameraEnableCue = enabled;
        if (enabled && connected) startCamera();
        if (!enabled) restoreLight();
        if (!enabled) sounds.play(CallSounds.Cue.DISABLE);
        listener.onStateChanged();
    }

    boolean isMediaPaused() {
        return paused != null;
    }

    void setComposingMessage(boolean composing) {
        if (closed || composingMessage == composing) return;
        composingMessage = composing;
        if (composing) {
            cancelScreenshot("The user is composing a message");
            if (wantsCamera()) {
                restoreFlashlight |= camera != null && camera.lightOn();
                stopCamera();
                cameraState = MediaState.STARTING;
            }
        } else if (connected && wantsCamera() && camera == null) {
            restoreFlashlight |= flashlightOn();
            startCamera();
        }
        updateScreenPause();
        listener.onStateChanged();
    }

    boolean sendText(String message) {
        if (closed || !connected || !gemini.sendText(message)) return false;
        userText.setLength(0);
        userPosition = -1;
        onTranscript(false, message);
        userText.setLength(0);
        userPosition = -1;
        return true;
    }

    void toggleMediaPause() {
        if (closed) return;
        if (isMediaPaused()) {
            resumeInputs();
            return;
        }
        paused = new MediaBeforePause(wantsMicrophone(), wantsCamera(), flashlightOn() || restoreFlashlight);
        cancelScreenshot("The call inputs were paused");
        restoreFlashlight = false;
        GeminiLive.MediaTokens tokens = gemini.pauseInputs();
        microphoneToken = tokens.microphone();
        cameraToken = tokens.camera();
        updateScreenPause();
        microphoneState = MediaState.OFF;
        cameraState = MediaState.OFF;
        microphoneEnableCue = false;
        cameraEnableCue = false;
        releaseMicrophone();
        releaseCamera();
        boolean lightsOff = flashlight.turnOff();
        sounds.play(CallSounds.Cue.SHAKE_OFF);
        listener.onStateChanged();
        listener.onMediaNotice(lightsOff ? R.string.call_media_paused : R.string.call_pause_light_error);
    }

    private void pauseForPhoneCall() {
        if (closed || phoneInterruptionPaused) return;
        phoneInterruptionPaused = true;
        if (speaker != null) {
            speaker.pause();
            speaker.interrupt();
        }
        if (!isMediaPaused()) {
            phoneInterruptionPausedMedia = true;
            toggleMediaPause();
        }
    }

    private void resumeAfterPhoneCall() {
        if (closed || !phoneInterruptionPaused) return;
        phoneInterruptionPaused = false;
        if (speaker != null) speaker.resume();
        if (phoneInterruptionPausedMedia && isMediaPaused()) resumeInputs();
        phoneInterruptionPausedMedia = false;
    }

    private void resumeInputs() {
        MediaBeforePause previous = paused;
        paused = null;
        microphoneState = previous.microphone() ? MediaState.STARTING : MediaState.OFF;
        cameraState = previous.camera() ? MediaState.STARTING : MediaState.OFF;
        restoreFlashlight = previous.flashlight();
        sounds.play(CallSounds.Cue.SHAKE_ON);
        listener.onMediaNotice(R.string.call_media_resumed);
        if (connected && wantsMicrophone()) startMicrophone();
        if (connected && wantsCamera()) startCamera();
        updateScreenPause();
        if (!wantsCamera()) restoreLight();
        listener.onStateChanged();
    }

    private void restoreLight() {
        if (restoreFlashlight && setFlashlight(true, false) != LightResult.APPLIED) {
            listener.onMediaNotice(R.string.light_unavailable);
        }
    }

    boolean flashlightOn() {
        return (camera != null && camera.lightOn()) || (!flashlightUsesCamera() && flashlight.isOn());
    }

    private boolean flashlightUsesCamera() {
        return camera != null && camera.usesCamera(flashlight.cameraId);
    }

    LightResult setFlashlight(boolean enabled) {
        LightResult result = setFlashlight(enabled, true);
        if (!enabled && result == LightResult.APPLIED) {
            // An explicit switch-off takes precedence over automatic lighting for this call.
            automaticLightAllowed = false;
            checkingLight = false;
        }
        return result;
    }

    private LightResult setFlashlight(boolean enabled, boolean cue) {
        if (closed || isMediaPaused()) return LightResult.UNAVAILABLE;
        boolean previous = flashlightOn();
        restoreFlashlight = false;
        boolean applied;
        if (!enabled) {
            boolean cameraOff = camera == null || !camera.lightOn() || camera.setLight(false);
            boolean flashlightOff = flashlightUsesCamera() || flashlight.turnOff();
            applied = cameraOff && flashlightOff;
        } else if (previous) {
            return LightResult.APPLIED;
        } else if (cameraState == MediaState.ON && camera != null && camera.canSetLight()) {
            applied = camera.setLight(true);
        } else {
            applied = !flashlightUsesCamera() && flashlight.setEnabled(true);
        }
        if (cue && previous != flashlightOn()) {
            sounds.play(flashlightOn() ? CallSounds.Cue.ENABLE : CallSounds.Cue.DISABLE);
        }
        listener.onStateChanged();
        return applied ? LightResult.APPLIED : LightResult.UNAVAILABLE;
    }

    @Override
    public GeminiLive.LightStatus lightStatus() {
        boolean rearVideo = connected && !isMediaPaused() && !composingMessage && screenFeed == null && !frontCamera;
        boolean checking = automaticLightAllowed && rearVideo && (cameraState == MediaState.STARTING || checkingLight);
        boolean canOffer = automaticLightAllowed && rearVideo && camera != null && camera.canSetLight() && !checking;
        return new GeminiLive.LightStatus(flashlightOn(), checking, canOffer);
    }

    @Override
    public String onLightRequested(boolean enabled) {
        if (!connected || !microphoneStreaming) return "Live voice input is paused or unavailable";
        return setFlashlight(enabled).error;
    }

    @Override
    public void onCaptureRequested(boolean screenshot, String name, boolean userNamed, Consumer<CallPhoto.Result> complete) {
        if (!canEndByVoice() || composingMessage) {
            complete.accept(CallPhoto.Result.failed("Live capture is paused or unavailable"));
            return;
        }
        if (screenshot && screenFeed == null) {
            if (pendingScreenshot != null || savingPhoto) {
                complete.accept(CallPhoto.Result.failed("An image is already being captured"));
                return;
            }
            pendingScreenshot = new PendingScreenshot(name, userNamed, complete);
            if (!listener.requestScreenshotConsent()) cancelScreenshot("Open Proactiview to allow screen capture");
            return;
        }
        captureImage(screenshot, name, userNamed, complete);
    }

    @Override
    public void onCaptureCancelled() {
        cancelScreenshot("The capture request was cancelled");
    }

    boolean canTakePhoto() {
        return !closed && connected && !composingMessage && cameraState == MediaState.ON && !savingPhoto;
    }

    void takePhoto() {
        captureImage(false, null, false, result -> {
            if (result.error() != null) listener.onMediaNotice(R.string.call_photo_failed);
        });
    }

    void captureCurrentView() {
        if (!isSharingScreen()) {
            takePhoto();
            return;
        }
        captureImage(true, null, false, result -> {
            if (result.error() != null) listener.onMediaNotice(R.string.call_option_unavailable);
        });
    }

    private void captureImage(boolean screenshot, String name, boolean userNamed, Consumer<CallPhoto.Result> complete) {
        if (savingPhoto) {
            complete.accept(CallPhoto.Result.failed("A photo is already being saved"));
            return;
        }
        byte[] screen = screenshot && connected && !isMediaPaused() && screenFeed != null ? screenFeed.latest() : null;
        byte[] frame = screenshot ? screen
                : canTakePhoto() && camera != null ? camera.photoFrame() : null;
        if (frame == null) {
            complete.accept(CallPhoto.Result.failed(screenshot ? "Start screen sharing before taking a screenshot"
                    : "The active camera has no fresh frame"));
            return;
        }
        saveCapture(frame, screenshot, name, userNamed, complete);
    }

    private void saveCapture(byte[] frame, boolean screenshot, String name, boolean userNamed, Consumer<CallPhoto.Result> complete) {
        var preferences = new ApiKeyStore(context).preferences();
        String folder = preferences.getString(CallPhoto.FOLDER_PREFERENCE, "");
        boolean friendly = preferences.getBoolean(CallPhoto.FRIENDLY_PREFERENCE, true);
        boolean dateInName = preferences.getBoolean(CallPhoto.DATE_PREFERENCE, true);
        if (folder.isEmpty() && Build.VERSION.SDK_INT <= 28 && context.checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE)
                != PackageManager.PERMISSION_GRANTED) {
            complete.accept(CallPhoto.Result.failed("Storage permission is required to save photos on this device"));
            return;
        }
        savingPhoto = true;
        Instant capturedAt = Instant.now();
        String fallback = context.getString(screenshot ? R.string.capture_screen_kind : R.string.capture_photo_kind);
        String language = context.getResources().getConfiguration().getLocales().get(0).toLanguageTag();
        String key = apiKey;
        listener.onStateChanged();
        storage.execute(() -> {
            String title = friendly || userNamed ? name : null;
            if (friendly && CallPhoto.cleanName(title, "").isEmpty()) {
                title = CallPhoto.suggestName(key, language, frame);
                if (CallPhoto.cleanName(title, "").isEmpty()) title = fallback;
            }
            CallPhoto.Result result = CallPhoto.save(context, folder, frame, screenshot, title, dateInName, capturedAt);
            main.post(() -> {
                savingPhoto = false;
                if (result.error() == null) sounds.play(CallSounds.Cue.PHOTO);
                if (closed) return;
                listener.onStateChanged();
                if (result.error() == null) listener.onMediaNotice(R.string.capture_saved);
                complete.accept(result);
            });
        });
    }

    boolean canShareScreen() { return !closed && connected && !isMediaPaused() && !composingMessage && pendingScreenshot == null; }

    boolean canCaptureScreenshot() { return canEndByVoice() && pendingScreenshot != null && !isMediaPaused() && !composingMessage; }

    boolean isSharingScreen() { return screenFeed != null; }

    boolean ownsProjection() { return screenFeed != null || screenshotFeed != null; }

    boolean startScreenshot(MediaProjection projection, int width, int height, int density) {
        PendingScreenshot request = pendingScreenshot;
        if (request == null) return false;
        ScreenFeed source = new ScreenFeed(context, projection, density,
                jpeg -> main.post(() -> completeScreenshot(request, jpeg)),
                () -> cancelScreenshot("Android stopped the screen capture"));
        screenshotFeed = source;
        try {
            source.start(width, height);
            main.postDelayed(() -> {
                if (pendingScreenshot == request) cancelScreenshot("The screen did not return an image");
            }, 6000);
            return true;
        } catch (RuntimeException unavailable) {
            cancelScreenshot("The screen capture could not start");
            return false;
        }
    }

    private void completeScreenshot(PendingScreenshot request, byte[] jpeg) {
        if (pendingScreenshot != request || closed) return;
        pendingScreenshot = null;
        releaseScreenshotFeed();
        if (savingPhoto) request.complete().accept(CallPhoto.Result.failed("An image is already being saved"));
        else saveCapture(jpeg, true, request.name(), request.userNamed(), request.complete());
    }

    void cancelScreenshot(String message) {
        PendingScreenshot request = pendingScreenshot;
        pendingScreenshot = null;
        releaseScreenshotFeed();
        if (request != null && !closed) request.complete().accept(CallPhoto.Result.failed(message));
    }

    private void releaseScreenshotFeed() {
        if (screenshotFeed == null) return;
        screenshotFeed.close();
        screenshotFeed = null;
        listener.onScreenSharingStopped();
    }

    boolean startScreenSharing(MediaProjection projection, int width, int height, int density) {
        int generation = ++screenGeneration;
        ScreenFeed source = new ScreenFeed(context, projection, density, jpeg -> {
            if (screenGeneration == generation) gemini.video(screenToken, jpeg);
        }, () -> stopScreenSharing(true));
        try {
            source.start(width, height);
        } catch (RuntimeException unavailable) {
            source.close();
            return false;
        }
        stopCamera();
        cameraState = MediaState.OFF;
        restoreLight();
        screenToken = gemini.replaceCamera();
        screenFeed = source;
        sounds.play(CallSounds.Cue.ENABLE);
        listener.onStateChanged();
        return true;
    }

    private void updateScreenPause() {
        if (screenFeed == null) return;
        boolean suspend = isMediaPaused() || composingMessage;
        if (!suspend) screenToken = gemini.replaceCamera();
        try { screenFeed.setPaused(suspend); }
        catch (RuntimeException error) { stopScreenSharing(false); }
    }

    void stopScreenSharing(boolean cue) {
        if (screenFeed == null) return;
        ++screenGeneration;
        gemini.replaceCamera();
        ScreenFeed source = screenFeed;
        screenFeed = null;
        source.close();
        if (cue) sounds.play(CallSounds.Cue.DISABLE);
        listener.onScreenSharingStopped();
        if (!closed) listener.onStateChanged();
    }

    void setFrontCamera(boolean front) {
        if (frontCamera == front || isMediaPaused()) return;
        frontCamera = front;
        if (wantsCamera() || cameraState == MediaState.ERROR) {
            stopCamera();
            cameraState = MediaState.STARTING;
            cameraEnableCue = true;
            if (connected) startCamera();
        } else {
            sounds.play(CallSounds.Cue.ENABLE);
        }
        listener.onStateChanged();
    }

    private void startMicrophone() {
        LiveSession session = gemini;
        int token = microphoneToken = session.replaceMicrophone();
        CallAudio.Speaker playback = speaker;
        microphone = new CallAudio.Microphone(context, (pcm, length) ->
                (!echoProtection || !playback.mayEcho()) && session.audio(token, pcm, length),
                () -> main.post(() -> {
                    if (closed || session != gemini || token != microphoneToken) return;
                    microphoneState = MediaState.ON;
                    if (microphoneEnableCue) sounds.play(CallSounds.Cue.ENABLE);
                    microphoneEnableCue = false;
                    listener.onStateChanged();
                }),
                () -> main.post(() -> {
                    if (closed || session != gemini || token != microphoneToken) return;
                    microphoneStreaming = true;
                    playConnectionCueWhenReady();
                }),
                () -> main.post(() -> {
                    if (closed || session != gemini || token != microphoneToken) return;
                    stopMicrophone();
                    microphoneState = MediaState.ERROR;
                    microphoneEnableCue = false;
                    listener.onStateChanged();
                }));
        microphone.start();
    }

    private void stopMicrophone() {
        microphoneToken = gemini.replaceMicrophone();
        releaseMicrophone();
    }

    private void releaseMicrophone() {
        microphoneStreaming = false;
        if (microphone != null) {
            microphone.close();
            microphone = null;
        }
    }

    private void startCamera() {
        if (composingMessage) return;
        flashlight.releaseForCamera();
        LiveSession session = gemini;
        int token = cameraToken = session.replaceCamera();
        Runnable unavailable = () -> {
            if (closed || session != gemini || token != cameraToken) return;
            stopCamera();
            cameraState = MediaState.ERROR;
            cameraEnableCue = false;
            restoreLight();
            listener.onStateChanged();
        };
        CameraLowLight lowLight = new CameraLowLight();
        camera = new CameraFeed(context, frontCamera, frame -> {
            if (closed || session != gemini || !connected || token != cameraToken) return;
            checkingLight = false;
            if (automaticLightAllowed && !frontCamera && camera.canSetLight() && !flashlightOn()) {
                CameraLowLight.Decision decision = lowLight.observe(frame.dark(), frame.capturedAt());
                if (decision == CameraLowLight.Decision.HOLD) {
                    checkingLight = true;
                    return;
                }
                if (decision == CameraLowLight.Decision.ENABLE && setFlashlight(true, true) == LightResult.APPLIED) {
                    return;
                }
            }
            session.video(token, frame.jpeg());
        }, () -> {
            if (closed || session != gemini || token != cameraToken) return;
            cameraState = MediaState.ON;
            if (cameraEnableCue) sounds.play(CallSounds.Cue.ENABLE);
            cameraEnableCue = false;
            restoreLight();
            listener.onStateChanged();
        }, unavailable);
        camera.start();
        main.postDelayed(() -> {
            if (cameraState == MediaState.STARTING) unavailable.run();
        }, 8000);
    }

    private void stopCamera() {
        cameraToken = gemini.replaceCamera();
        releaseCamera();
    }

    private void releaseCamera() {
        checkingLight = false;
        if (camera != null) {
            camera.close();
            camera = null;
        }
    }

    @Override
    public void onConnected() {
        connected = true;
        status = R.string.call_connected;
        if (speaker == null) {
            audioRoute = new CommunicationAudio(context,
                    () -> main.post(this::pauseForPhoneCall),
                    () -> main.post(this::resumeAfterPhoneCall));
            speaker = new CallAudio.Speaker(() -> main.post(() -> {
                if (closed) return;
                playbackReady = true;
                playConnectionCueWhenReady();
            }), () -> main.post(() -> {
                if (!closed) listener.onCallEnded(R.string.call_audio_error);
            }));
        }
        wasConnected = true;
        if (microphone == null && wantsMicrophone()) startMicrophone();
        if (camera == null && wantsCamera()) startCamera();
        playConnectionCueWhenReady();
        listener.onStateChanged();
    }

    private void playConnectionCueWhenReady() {
        if (connected && playbackReady && microphoneStreaming && !connectionCuePlayed) {
            connectionCuePlayed = true;
            sounds.play(CallSounds.Cue.CONNECT);
        }
    }

    @Override
    public void onReconnecting() {
        connected = false;
        checkingLight = false;
        cancelScreenshot("The live connection was interrupted");
        status = R.string.call_reconnecting;
        if (speaker != null) speaker.interrupt();
        onTurnComplete();
        listener.onStateChanged();
    }

    @Override
    public void onAudio(byte[] pcm) {
        if (speaker != null && !phoneInterruptionPaused) speaker.play(pcm);
    }

    @Override
    public boolean canEndByVoice() {
        return connected && microphoneStreaming && !closed;
    }

    @Override
    public void onInterrupted() {
        if (speaker != null) speaker.interrupt();
        onTurnComplete();
    }

    @Override
    public void onTranscript(boolean fromGemini, String text) {
        StringBuilder builder = fromGemini ? geminiText : userText;
        builder.append(text);
        String body = builder.toString().trim();
        if (body.isEmpty()) return;

        int position = fromGemini ? geminiPosition : userPosition;
        boolean newEntry = position == -1;
        if (newEntry) {
            position = transcript.size();
            if (fromGemini) geminiPosition = position;
            else userPosition = position;
        }
        int persistedPosition;
        if (newEntry) {
            persistedPosition = transcript.isEmpty() ? 0 : transcript.get(position - 1).position() + 1;
        } else {
            persistedPosition = transcript.get(position).position();
        }
        HistoryStore.Entry entry = new HistoryStore.Entry(persistedPosition, fromGemini, body);
        if (newEntry) transcript.add(entry);
        else transcript.set(position, entry);
        changes.put(persistedPosition, entry);
        listener.onTranscriptChanged();
    }

    @Override
    public void onTurnComplete() {
        userText.setLength(0);
        geminiText.setLength(0);
        userPosition = -1;
        geminiPosition = -1;
    }

    @Override
    public void onEnded(int status) {
        if (status == R.string.call_quota_error && !fallbackUsed && canSwitchModel()) {
            fallbackUsed = true;
            switchModel();
            return;
        }
        listener.onCallEnded(status);
    }

    List<HistoryStore.Entry> transcript() {
        return transcript;
    }

    List<HistoryStore.Entry> takeChanges() {
        List<HistoryStore.Entry> result = new ArrayList<>(changes.values());
        changes.clear();
        return result;
    }

    void close() {
        if (closed) return;
        closed = true;
        main.removeCallbacksAndMessages(null);
        gemini.close();
        cancelScreenshot("The call ended");
        stopScreenSharing(false);
        stopMicrophone();
        stopCamera();
        flashlight.close();
        if (speaker != null) speaker.close();
        if (audioRoute != null) audioRoute.close();
        sounds.cancelPendingConnect();
        if (wasConnected) sounds.play(CallSounds.Cue.DISCONNECT);
    }
}
