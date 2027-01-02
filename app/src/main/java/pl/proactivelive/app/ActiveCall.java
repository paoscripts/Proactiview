package pl.proactivelive.app;

import android.content.Context;
import android.media.projection.MediaProjection;
import android.Manifest;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;

import pl.proactivelive.app.DiagnosticLog.Event;

import java.util.ArrayList;
import java.time.Instant;
import java.util.List;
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
        void onModelSwitched(String id, int cause, String code);
        void onTranscriptChanged();
        void onCallEnded(int status);
        default void onScreenSharingStopped() { }
        default boolean requestScreenshotConsent() { return false; }
        default void onTabGesture() { }
    }

    final String id;
    final String sessionId = UUID.randomUUID().toString();
    final long startedAt;
    private final Context context;
    private final ProactiviewApp app;
    private long connectionStart;
    private long awaitingFirstAudio = -1;
    private long lastInputTranscript = -1;
    private final ExecutorService storage;
    private final Listener listener;
    private final Handler main = new Handler(Looper.getMainLooper());
    record Model(String id, String key, String voice, boolean webSearch, String instruction) {}
    private volatile LiveSession gemini;
    private List<Model> models;
    private Model model;
    private Model previousModel;
    private boolean refreshingModel;
    private boolean savedEchoProtection;
    boolean visitedSettings;
    boolean transcriptExpanded;
    private int modelIndex;
    private int attempts = 1;
    private boolean sessionReady;
    private boolean modelSwitchPending;
    private int switchCause;
    private String duplexError;
    private final CallSounds sounds;
    private final PhoneFlashlight flashlight;
    private volatile boolean echoProtection;
    private final List<HistoryStore.Entry> transcript;
    private CallChanges changes;
    private final int firstNewPosition;
    private boolean discardChanges;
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
    private final ResponsePause responsePause = new ResponsePause();
    private final CallSounds.ReadyCue readyCue = new CallSounds.ReadyCue();
    private boolean microphoneEnableCue;
    private boolean cameraEnableCue;
    private int microphoneToken;
    private int cameraToken;
    private CallAudio.Microphone microphone;
    private CallAudio.Speaker speaker;
    private CommunicationAudio audioRoute;
    private CameraFeed camera;
    private GlassesFeed glasses;
    private boolean usingGlasses;
    private boolean foreground = true;
    private ScreenFeed screenFeed;
    private ScreenFeed screenshotFeed;
    private PendingScreenshot pendingScreenshot;
    private volatile int screenGeneration;
    private volatile int screenToken;
    private String apiKey;
    private MediaBeforePause paused;
    private final CallInterruptions interruptions = new CallInterruptions();
    private volatile boolean browsing;
    private boolean composingMessage;
    private boolean restoreFlashlight;
    private boolean automaticLightAllowed = true;
    private boolean checkingLight;
    private boolean savingPhoto;

    ActiveCall(Context context, ExecutorService storage, List<Model> models,
               boolean echoProtection, boolean microphoneAllowed,
               boolean cameraAllowed, boolean keepHistory, HistoryStore.Conversation conversation,
               List<HistoryStore.Entry> history, Listener listener) {
        this.context = context;
        app = (ProactiviewApp) context.getApplicationContext();
        this.storage = storage;
        this.listener = listener;
        this.echoProtection = echoProtection;
        savedEchoProtection = echoProtection;
        app.record(echoProtection ? Event.ECHO_SETTING_ON : Event.ECHO_SETTING_OFF);
        this.models = List.copyOf(models);
        this.model = models.get(0);
        id = conversation == null ? UUID.randomUUID().toString() : conversation.id();
        startedAt = conversation == null ? System.currentTimeMillis() : conversation.startedAt();
        transcript = new ArrayList<>(history);
        firstNewPosition = history.isEmpty() ? 0 : history.get(history.size() - 1).position() + 1;
        changes = new CallChanges(keepHistory);
        microphoneState = microphoneAllowed ? MediaState.STARTING : MediaState.OFF;
        cameraState = cameraAllowed ? MediaState.STARTING : MediaState.OFF;
        gemini = transport();
        sounds = CallSounds.get(context);
        flashlight = new PhoneFlashlight(context, main, listener::onStateChanged);
    }

    private LiveSession transport() {
        return switch (model.id) {
            case "openai" -> new OpenAiLive(context, model.instruction, model.voice, transcript, model.webSearch, this);
            case "duplex" -> new DuplexLive(context, model, transcript, this);
            default -> new GeminiLive(model.instruction, model.voice, transcript, model.webSearch, this, model.id.equals("live"));
        };
    }

    void start() {
        sessionReady = false;
        gemini.setInterrupted(interruptions.active());
        connectionStart = SystemClock.elapsedRealtime();
        app.record(switch (model.id) {
            case "openai" -> Event.GPT_LIVE_1_2;
            case "duplex" -> Event.GEMINI_LIVE_DUPLEX_1;
            case "live" -> Event.GEMINI_LIVE_1;
            default -> Event.GEMINI_4_LIVE;
        });
        app.record(echoProtection ? Event.ECHO_CALL_ON : Event.ECHO_CALL_OFF);
        if (usesDuplex()) app.record(Event.ECHO_BYPASS_DUPLEX);
        app.record(model.webSearch ? Event.CALL_SEARCH_ON : Event.CALL_SEARCH_OFF);
        apiKey = model.id.equals("openai") ? "" : model.key;
        gemini.start(model.key);
    }

    boolean usesDuplex() { return model.id.equals("duplex"); }

    String modelId() { return model.id; }

    boolean keepsHistory() { return changes.keepsHistory(); }

    void reverseHistoryChoice() {
        discardChanges = keepsHistory();
        changes = new CallChanges(!discardChanges);
        if (!discardChanges) {
            for (HistoryStore.Entry entry : transcript) {
                if (entry.position() >= firstNewPosition) changes.update(entry);
            }
        }
    }

    boolean discardChanges() { return discardChanges; }
    int firstNewPosition() { return firstNewPosition; }

    boolean canSwitchModel() { return models.size() > (modelIndex < 0 ? 0 : 1); }

    boolean echoProtection() { return echoProtection; }

    void toggleEchoProtection() {
        echoProtection = !echoProtection;
        app.record(echoProtection ? Event.ECHO_CALL_ON : Event.ECHO_CALL_OFF);
        sounds.play(echoProtection ? CallSounds.Cue.ENABLE : CallSounds.Cue.DISABLE);
    }

    void switchModel() { switchModel(0); }

    private void switchModel(int cause) {
        if (closed || !canSwitchModel() || (cause == 0 && isMediaPaused() && !manuallyPaused())) return;
        app.record(Event.SWITCH_MODEL);
        modelIndex = (modelIndex + 1) % models.size();
        replaceSession(models.get(modelIndex), cause, true);
    }

    private void replaceSession(Model next, int cause, boolean switching) {
        onReconnecting();
        restoreFlashlight |= flashlightOn();
        stopMicrophone();
        stopCamera();
        duplexError = gemini instanceof DuplexLive duplex && cause != 0 ? duplex.errorCode() : null;
        switchCause = cause;
        modelSwitchPending = switching;
        gemini.close();
        model = next;
        gemini = transport();
        if (switching) readyCue.expectConnection();
        else readyCue.expectResume();
        if (screenFeed != null) screenToken = gemini.replaceCamera();
        start();
        listener.onStateChanged();
    }

    boolean wantsMicrophone() {
        return microphoneState == MediaState.STARTING || microphoneState == MediaState.ON;
    }

    boolean wantsCamera() {
        return cameraState == MediaState.STARTING || cameraState == MediaState.ON;
    }

    boolean usingGlasses() {
        return usingGlasses;
    }

    void setForeground(boolean visible) {
        foreground = visible;
        if (visible && glasses != null && !usingGlasses && camera == null && wantsCamera() && connected) {
            startPhoneCamera(true);
        }
    }

    void setMicrophone(boolean enabled) {
        if (isMediaPaused()) return;
        stopMicrophone();
        microphoneState = enabled ? MediaState.STARTING : MediaState.OFF;
        app.record(enabled ? Event.MIC_ON : Event.MIC_OFF);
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
        app.record(enabled ? Event.CAMERA_ON : Event.CAMERA_OFF);
        cameraEnableCue = enabled;
        if (enabled && connected) startCamera();
        if (!enabled) restoreLight();
        if (!enabled) sounds.play(CallSounds.Cue.DISABLE);
        listener.onStateChanged();
    }

    boolean isMediaPaused() {
        return paused != null;
    }

    boolean manuallyPaused() {
        return isMediaPaused() && !interruptions.ownsPause();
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
        if (closed || !connected || isMediaPaused() || !gemini.sendText(message)) return false;
        userText.setLength(0);
        userPosition = -1;
        onTranscript(false, message);
        userText.setLength(0);
        userPosition = -1;
        return true;
    }

    void toggleMediaPause() {
        if (closed || interruptions.active()) return;
        if (isMediaPaused()) {
            resumeInputs();
            return;
        }
        pauseInputs(true);
    }

    private void pauseInputs(boolean manual) {
        paused = new MediaBeforePause(wantsMicrophone(), wantsCamera(), flashlightOn() || restoreFlashlight);
        responsePause.pause(SystemClock.elapsedRealtime());
        app.record(Event.MEDIA_PAUSE);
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
        if (manual || !lightsOff) listener.onMediaNotice(lightsOff ? R.string.call_media_paused : R.string.call_pause_light_error);
    }

    private void pauseForPhoneCall() {
        interrupt(CallInterruptions.Reason.PHONE);
        if (!closed && browsing) listener.onStateChanged();
    }

    boolean outsideCallTab() { return browsing; }
    boolean canToggleInTab() { return !closed && browsing && interruptions.canToggleMedia(); }

    void pauseForTab() {
        browsing = true;
        interrupt(CallInterruptions.Reason.TAB);
    }

    private void interrupt(CallInterruptions.Reason reason) {
        if (closed || !interruptions.first(reason, isMediaPaused())) return;
        app.record(reason == CallInterruptions.Reason.TAB ? Event.TAB_PAUSE : Event.PHONE_PAUSE);
        gemini.setInterrupted(true);
        responsePause.endReply();
        if (speaker != null) {
            speaker.pause();
            speaker.interrupt();
        }
        if (!isMediaPaused()) pauseInputs(false);
    }

    private void resumeAfterPhoneCall() {
        resumeAfter(CallInterruptions.Reason.PHONE);
        if (!closed && browsing) listener.onStateChanged();
    }

    void resumeFromTab(List<Model> updated, boolean echoSetting, boolean stayInTab) {
        if (closed || !browsing || (stayInTab && !canToggleInTab())) return;
        if (updated != null) {
            models = List.copyOf(updated);
            modelIndex = indexOfModel(models, model.id);
        }
        if (savedEchoProtection != echoSetting) {
            savedEchoProtection = echoSetting;
            echoProtection = echoSetting;
            app.record(echoProtection ? Event.ECHO_CALL_ON : Event.ECHO_CALL_OFF);
        }
        if (!isMediaPaused() && modelIndex >= 0 && !model.equals(models.get(modelIndex))) {
            interrupt(CallInterruptions.Reason.TAB);
        }
        boolean alreadyResumed = !isMediaPaused();
        browsing = stayInTab;
        if (!stayInTab) visitedSettings = false;
        resumeAfter(CallInterruptions.Reason.TAB);
        // Jawny gest może też cofnąć wcześniejszą ręczną pauzę. Sam powrót nie może.
        if (stayInTab && isMediaPaused() && !interruptions.active()) resumeInputs();
        if (!stayInTab && alreadyResumed && screenFeed != null) updateScreenPause();
    }

    static int indexOfModel(List<Model> available, String id) {
        for (int i = 0; i < available.size(); ++i) {
            if (available.get(i).id.equals(id)) return i;
        }
        return -1;
    }

    private void resumeAfter(CallInterruptions.Reason reason) {
        if (closed || !interruptions.last(reason)) return;
        app.record(reason == CallInterruptions.Reason.TAB ? Event.TAB_RESUME : Event.PHONE_RESUME);
        if (speaker != null) speaker.resume();
        if (!interruptions.shouldResumeInputs()) gemini.setInterrupted(false);
        if (interruptions.shouldResumeInputs() && isMediaPaused()) resumeInputs();
    }

    private void resumeInputs() {
        app.record(Event.MEDIA_RESUME);
        MediaBeforePause previous = paused;
        paused = null;
        responsePause.resume();
        if (gemini instanceof DuplexLive duplex) duplex.resumePlayback();
        microphoneState = previous.microphone() ? MediaState.STARTING : MediaState.OFF;
        cameraState = previous.camera() ? MediaState.STARTING : MediaState.OFF;
        restoreFlashlight = previous.flashlight();
        // Po usunięciu klucza bieżące połączenie może nadal działać, ale nie
        // wykorzystujemy usuniętego klucza do otwarcia kolejnej sesji.
        Model updated = modelIndex < 0 ? model : models.get(modelIndex);
        if (!updated.equals(model)) {
            refreshingModel = true;
            previousModel = model.key.equals(updated.key)
                    ? new Model(model.id, model.key, model.voice, model.webSearch && updated.webSearch, model.instruction)
                    : null;
            attempts = 1;
            replaceSession(updated, 0, false);
            updateScreenPause();
            return;
        }
        gemini.setInterrupted(false);
        readyCue.expectResume();
        playConnectionCueWhenReady();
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
        if (closed || isMediaPaused() || (usingGlasses && enabled)) return LightResult.UNAVAILABLE;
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
        boolean rearVideo = connected && !isMediaPaused() && !composingMessage && screenFeed == null && !frontCamera && !usingGlasses;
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
        if (!canEndByVoice() || composingMessage || (screenshot && browsing)) {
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
        byte[] frame = screenshot ? screen : !canTakePhoto() ? null
                : Build.VERSION.SDK_INT >= 29 && usingGlasses ? glasses.photoFrame()
                : camera != null ? camera.photoFrame() : null;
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
            if (screenGeneration == generation && !browsing) gemini.video(screenToken, jpeg);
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
        boolean suspend = browsing || isMediaPaused() || composingMessage;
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
        if (frontCamera == front || isMediaPaused() || usingGlasses) return;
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
        if (session instanceof DuplexLive duplex) {
            microphoneToken = duplex.replaceMicrophone();
            duplex.setMic(true);
            return;
        }
        startNativeMicrophone(session);
    }

    @Override public void onDuplexMicrophoneReady() {
        if (closed || !connected || !usesDuplex() || !wantsMicrophone()) return;
        microphoneState = MediaState.ON;
        microphoneStreaming = true;
        app.record(Event.MIC_STREAMING);
        if (microphoneEnableCue) sounds.play(CallSounds.Cue.ENABLE);
        microphoneEnableCue = false;
        playConnectionCueWhenReady();
        listener.onStateChanged();
    }

    private void startNativeMicrophone(LiveSession session) {
        int token = microphoneToken = session.replaceMicrophone();
        CallAudio.Speaker playback = speaker;
        var monitor = new DiagnosticLog.EchoMonitor(app::record);
        microphone = new CallAudio.Microphone(context, (pcm, length) -> {
                    boolean blocked = echoProtection && playback.mayEcho();
                    monitor.observe(blocked);
                    return !blocked && session.audio(token, pcm, length);
                },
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
                    app.record(Event.MIC_STREAMING);
                    playConnectionCueWhenReady();
                }),
                () -> main.post(() -> {
                    if (closed || session != gemini || token != microphoneToken) return;
                    stopMicrophone();
                    microphoneState = MediaState.ERROR;
                    app.record(Event.MIC_ERROR);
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
        if (gemini instanceof DuplexLive duplex) duplex.setMic(false);
        microphoneStreaming = false;
        if (microphone != null) {
            microphone.close();
            microphone = null;
        }
    }

    private void startCamera() {
        if (composingMessage) return;
        if (Build.VERSION.SDK_INT >= 29 && RayBan.enabled(context)) {
            LiveSession session = gemini;
            glasses = new GlassesFeed(jpeg -> {
                if (closed || session != gemini || !connected || glasses == null || !wantsCamera()) return;
                if (!usingGlasses) {
                    if (camera != null) {
                        camera.close();
                        camera = null;
                    }
                    checkingLight = false;
                    restoreFlashlight = false;
                    flashlight.turnOff();
                    usingGlasses = true;
                    cameraToken = session.replaceCamera();
                    cameraReady();
                }
                session.video(cameraToken, jpeg);
            }, () -> {
                if (closed || session != gemini || glasses == null || !wantsCamera()) return;
                if (usingGlasses) {
                    usingGlasses = false;
                    cameraToken = session.replaceCamera();
                    cameraState = MediaState.STARTING;
                    listener.onStateChanged();
                    if (foreground) startPhoneCamera(true);
                } else if (camera == null) {
                    cameraState = MediaState.ERROR;
                    listener.onStateChanged();
                    listener.onMediaNotice(R.string.rayban_unavailable);
                }
            });
            glasses.start();
        }
        startPhoneCamera(false);
    }

    private void startPhoneCamera(boolean fallback) {
        if (context.checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            if (fallback) {
                cameraState = MediaState.ERROR;
                listener.onStateChanged();
                listener.onMediaNotice(R.string.rayban_unavailable);
            }
            return;
        }
        flashlight.releaseForCamera();
        LiveSession session = gemini;
        int token = cameraToken = session.replaceCamera();
        Runnable unavailable = () -> {
            if (closed || session != gemini || token != cameraToken) return;
            if (glasses != null && !fallback) {
                if (camera != null) camera.close();
                camera = null;
                checkingLight = false;
                return;
            }
            stopCamera();
            cameraState = MediaState.ERROR;
            app.record(Event.CAMERA_ERROR);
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
            cameraReady();
            if (fallback) listener.onMediaNotice(R.string.rayban_fallback);
        }, unavailable);
        camera.start();
        main.postDelayed(() -> {
            if (cameraState == MediaState.STARTING) unavailable.run();
        }, 8000);
    }

    private void cameraReady() {
        cameraState = MediaState.ON;
        app.record(Event.CAMERA_READY);
        if (cameraEnableCue) sounds.play(CallSounds.Cue.ENABLE);
        cameraEnableCue = false;
        if (!usingGlasses) restoreLight();
        listener.onStateChanged();
    }

    private void stopCamera() {
        cameraToken = gemini.replaceCamera();
        releaseCamera();
    }

    private void releaseCamera() {
        checkingLight = false;
        if (Build.VERSION.SDK_INT >= 29 && glasses != null) {
            glasses.close();
            glasses = null;
            usingGlasses = false;
        }
        if (camera != null) {
            camera.close();
            camera = null;
        }
    }

    @Override
    public void onConnected() {
        awaitingFirstAudio = SystemClock.elapsedRealtime();
        app.record(Event.CONNECTED_MS, awaitingFirstAudio - connectionStart);
        sessionReady = true;
        previousModel = null;
        refreshingModel = false;
        attempts = 1;
        connected = true;
        status = R.string.call_connected;
        if (speaker == null) {
            audioRoute = new CommunicationAudio(context,
                    () -> main.post(this::pauseForPhoneCall),
                    () -> main.post(this::resumeAfterPhoneCall),
                    duck -> main.post(() -> {
                        if (!closed && speaker != null) speaker.setDucked(duck);
                    }));
            speaker = new CallAudio.Speaker(app, () -> main.post(() -> {
                if (closed) return;
                playbackReady = true;
                playConnectionCueWhenReady();
            }), () -> main.post(() -> {
                if (!closed) {
                    app.record(Event.AUDIO_ERROR);
                    listener.onCallEnded(R.string.call_audio_error);
                }
            }));
        }
        wasConnected = true;
        if (interruptions.active()) speaker.pause();
        if (microphone == null && wantsMicrophone()) startMicrophone();
        if (gemini instanceof DuplexLive duplex && isMediaPaused()) duplex.pauseInputs();
        if (camera == null && glasses == null && wantsCamera()) startCamera();
        playConnectionCueWhenReady();
        listener.onStateChanged();
        if (modelSwitchPending) {
            modelSwitchPending = false;
            listener.onModelSwitched(model.id, switchCause, duplexError);
        }
    }

    private void playConnectionCueWhenReady() {
        if (closed || isMediaPaused() || !connected) return;
        CallSounds.Cue cue = readyCue.take(playbackReady, wantsMicrophone(), microphoneStreaming);
        if (cue != null) sounds.play(cue);
    }

    @Override
    public void onSearchEvent(Event event) {
        if (!closed) app.record(event);
    }

    @Override
    public void onReconnecting() {
        responsePause.endReply();
        connectionStart = SystemClock.elapsedRealtime();
        awaitingFirstAudio = -1;
        app.record(Event.RECONNECTING);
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
        if (interruptions.active() || !responsePause.accept(pcm, SystemClock.elapsedRealtime())) return;
        if (awaitingFirstAudio != -1 && pcm.length > 0) {
            app.record(Event.FIRST_AUDIO_AFTER_CONNECT_MS, SystemClock.elapsedRealtime() - awaitingFirstAudio);
            awaitingFirstAudio = -1;
        }
        if (lastInputTranscript != -1 && pcm.length > 0) {
            app.record(Event.INPUT_TRANSCRIPT_TO_AUDIO_MS, SystemClock.elapsedRealtime() - lastInputTranscript);
            lastInputTranscript = -1;
        }
        if (speaker != null && !interruptions.active()) speaker.play(pcm, usesDuplex());
    }

    @Override
    public boolean canEndByVoice() {
        return connected && microphoneStreaming && !closed && !isMediaPaused();
    }

    @Override
    public String duplexCommand(String text) {
        String spoken = normalizeCommand(text);
        if (spoken.isEmpty()) return null;
        if (spoken.equals(normalizeCommand(context.getString(R.string.call_end)))
                || spoken.equals("rozłącz się") || spoken.equals("zakończ połączenie")
                || spoken.equals("hang up") || spoken.equals("end the call")) return "end_call";
        if (spoken.equals(normalizeCommand(context.getString(R.string.flashlight_enable)))
                || spoken.equals("turn on the flashlight") || spoken.equals("włącz latarkę") || spoken.equals("włącz flesz") || spoken.equals("włącz flash")) return "light_on";
        if (spoken.equals(normalizeCommand(context.getString(R.string.flashlight_disable)))
                || spoken.equals("turn off the flashlight") || spoken.equals("wyłącz latarkę") || spoken.equals("wyłącz flesz") || spoken.equals("wyłącz flash")) return "light_off";
        if (spoken.equals(normalizeCommand(context.getString(R.string.call_photo)))) return "take_photo";
        return null;
    }

    private static String normalizeCommand(String text) {
        return text.trim().toLowerCase(java.util.Locale.ROOT).replaceAll("[.!?…]+$", "").trim();
    }

    @Override
    public void onInterrupted() {
        responsePause.endReply();
        app.record(Event.INTERRUPTED);
        if (speaker != null) speaker.interrupt();
        onTurnComplete();
    }

    @Override
    public void onTranscript(boolean fromGemini, String text) {
        if (interruptions.active()) return;
        if (isMediaPaused() && (!fromGemini || !responsePause.acceptsReply())) return;
        StringBuilder builder = fromGemini ? geminiText : userText;
        builder.append(text);
        String body = builder.toString().trim();
        if (body.isEmpty()) return;
        if (!fromGemini) lastInputTranscript = SystemClock.elapsedRealtime();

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
        changes.update(entry);
        listener.onTranscriptChanged();
    }

    @Override
    public void onTurnComplete() {
        if (!usesDuplex()) responsePause.endReply();
        lastInputTranscript = -1;
        userText.setLength(0);
        geminiText.setLength(0);
        userPosition = -1;
        geminiPosition = -1;
    }

    @Override
    public void onReplyFinished() {
        responsePause.endReply();
    }

    @Override
    public void onEnded(int status) {
        if (status == R.string.call_api_error) app.record(Event.API_ERROR);
        else if (status == R.string.call_timeout) app.record(Event.TIMEOUT);
        else if (status == R.string.call_network_error) app.record(Event.NETWORK_ERROR);
        else if (status == R.string.call_closed) app.record(Event.CONNECTION_LOST);
        else if (status == R.string.call_quota_error) app.record(Event.QUOTA_ERROR);
        boolean failed = status == R.string.call_api_error || status == R.string.call_timeout
                || status == R.string.call_network_error || status == R.string.call_closed
                || status == R.string.call_quota_error;
        if (failed && refreshingModel && previousModel != null) {
            Model rollback = previousModel;
            previousModel = null;
            listener.onMediaNotice(status);
            replaceSession(rollback, 0, false);
            return;
        }
        if (failed && !sessionReady && !wasConnected && usesDuplex()) {
            listener.onCallEnded(status == R.string.call_quota_error
                    ? R.string.duplex_start_quota : R.string.duplex_start_error);
            return;
        }
        if (failed && !refreshingModel && (!sessionReady || status == R.string.call_quota_error) && attempts < models.size()) {
            attempts++;
            switchModel(status);
            return;
        }
        listener.onCallEnded(status);
    }

    List<HistoryStore.Entry> transcript() {
        return transcript;
    }

    List<HistoryStore.Entry> takeChanges() {
        return changes.take();
    }

    void close() {
        if (closed) return;
        app.record(Event.CALL_END);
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
