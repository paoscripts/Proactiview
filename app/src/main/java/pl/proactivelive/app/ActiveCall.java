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

    private record MediaBeforePause(boolean microphone, boolean camera, boolean cameraLight, boolean flashlight) {}
    private record PendingScreenshot(String name, boolean userNamed, Consumer<CallPhoto.Result> complete) {}

    enum LightResult {
        APPLIED(0, null),
        CAMERA_INACTIVE(R.string.camera_light_without_camera, "The camera is not sharing video"),
        NO_CAMERA_LIGHT(R.string.camera_light_missing, "The selected camera has no available light"),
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
    private final GeminiLive gemini;
    private final CallSounds sounds;
    private final PhoneFlashlight flashlight;
    private final boolean echoProtection;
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
    private boolean restoreCameraLight;
    private boolean restoreFlashlight;
    private boolean savingPhoto;

    ActiveCall(Context context, ExecutorService storage, String instruction, String voiceName,
               boolean echoProtection, boolean microphoneAllowed,
               boolean cameraAllowed, HistoryStore.Conversation conversation,
               List<HistoryStore.Entry> history, Listener listener) {
        this.context = context;
        this.storage = storage;
        this.listener = listener;
        this.echoProtection = echoProtection;
        id = conversation == null ? UUID.randomUUID().toString() : conversation.id();
        startedAt = conversation == null ? System.currentTimeMillis() : conversation.startedAt();
        transcript = new ArrayList<>(history);
        microphoneState = microphoneAllowed ? MediaState.STARTING : MediaState.OFF;
        cameraState = cameraAllowed ? MediaState.STARTING : MediaState.OFF;
        gemini = new GeminiLive(instruction, voiceName, history, this);
        sounds = CallSounds.get(context);
        flashlight = new PhoneFlashlight(context, main, listener::onStateChanged);
    }

    void start(String key) {
        apiKey = key;
        gemini.start(key);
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
        restoreCameraLight = false;
        stopCamera();
        cameraState = enabled ? MediaState.STARTING : MediaState.OFF;
        cameraEnableCue = enabled;
        if (enabled && connected) startCamera();
        if (!enabled) restoreLights();
        if (!enabled) sounds.play(CallSounds.Cue.DISABLE);
        listener.onStateChanged();
    }

    boolean isMediaPaused() {
        return paused != null;
    }

    void toggleMediaPause() {
        if (closed) return;
        if (isMediaPaused()) {
            resumeInputs();
            return;
        }
        paused = new MediaBeforePause(wantsMicrophone(), wantsCamera(), cameraLightOn() || restoreCameraLight,
                restoreFlashlight || (!flashlightUsesCamera() && flashlight.isOn()));
        cancelScreenshot("The call inputs were paused");
        restoreCameraLight = false;
        restoreFlashlight = false;
        if (screenFeed != null) {
            try { screenFeed.setPaused(true); }
            catch (RuntimeException error) { stopScreenSharing(false); }
        }
        GeminiLive.MediaTokens tokens = gemini.pauseInputs();
        microphoneToken = tokens.microphone();
        cameraToken = tokens.camera();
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

    private void resumeInputs() {
        MediaBeforePause previous = paused;
        paused = null;
        microphoneState = previous.microphone() ? MediaState.STARTING : MediaState.OFF;
        cameraState = previous.camera() ? MediaState.STARTING : MediaState.OFF;
        restoreCameraLight = previous.cameraLight();
        restoreFlashlight = previous.flashlight();
        sounds.play(CallSounds.Cue.SHAKE_ON);
        listener.onMediaNotice(R.string.call_media_resumed);
        if (connected && wantsMicrophone()) startMicrophone();
        if (connected && wantsCamera()) startCamera();
        if (screenFeed != null) {
            screenToken = gemini.replaceCamera();
            try { screenFeed.setPaused(false); }
            catch (RuntimeException error) { stopScreenSharing(false); }
        }
        if (!wantsCamera()) restoreLights();
        listener.onStateChanged();
    }

    private void restoreLights() {
        boolean cameraLight = restoreCameraLight;
        boolean torch = restoreFlashlight;
        restoreCameraLight = false;
        restoreFlashlight = false;
        boolean cameraRestored = !cameraLight || setLight(false, true, false) == LightResult.APPLIED;
        boolean torchRestored = !torch || setLight(true, true, false) == LightResult.APPLIED;
        if (!cameraRestored || !torchRestored) listener.onMediaNotice(R.string.light_unavailable);
    }

    boolean cameraLightOn() {
        return camera != null && camera.lightOn();
    }

    boolean flashlightOn() {
        return flashlightUsesCamera() ? cameraLightOn() : flashlight.isOn();
    }

    private boolean flashlightUsesCamera() {
        return camera != null && camera.usesCamera(flashlight.cameraId);
    }

    LightResult setLight(boolean useFlashlight, boolean enabled) {
        return setLight(useFlashlight, enabled, true);
    }

    private LightResult setLight(boolean useFlashlight, boolean enabled, boolean cue) {
        if (closed || isMediaPaused()) return LightResult.UNAVAILABLE;
        boolean previous = useFlashlight ? flashlightOn() : cameraLightOn();
        if (useFlashlight) restoreFlashlight = false;
        else restoreCameraLight = false;
        boolean applied;
        if (useFlashlight && !flashlightUsesCamera()) {
            applied = flashlight.setEnabled(enabled);
        } else {
            if (cameraState != MediaState.ON) return LightResult.CAMERA_INACTIVE;
            if (camera == null || !camera.canSetLight()) return LightResult.NO_CAMERA_LIGHT;
            applied = camera.setLight(enabled);
        }
        if (!applied) return LightResult.UNAVAILABLE;
        if (cue && previous != enabled) sounds.play(enabled ? CallSounds.Cue.ENABLE : CallSounds.Cue.DISABLE);
        listener.onStateChanged();
        return LightResult.APPLIED;
    }

    @Override
    public String onLightRequested(boolean flashlight, boolean enabled) {
        if (!connected || !microphoneStreaming) return "Live voice input is paused or unavailable";
        return setLight(flashlight, enabled).error;
    }

    @Override
    public void onCaptureRequested(boolean screenshot, String name, boolean userNamed, Consumer<CallPhoto.Result> complete) {
        if (!canEndByVoice()) {
            complete.accept(CallPhoto.Result.failed("Live voice input is paused or unavailable"));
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
        return !closed && connected && cameraState == MediaState.ON && !savingPhoto;
    }

    void takePhoto() {
        captureImage(false, null, false, result -> {
            if (result.error() != null) listener.onMediaNotice(R.string.call_photo_failed);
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

    boolean canShareScreen() { return !closed && connected && !isMediaPaused() && pendingScreenshot == null; }

    boolean canCaptureScreenshot() { return canEndByVoice() && pendingScreenshot != null && !isMediaPaused(); }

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
        restoreCameraLight = false;
        stopCamera();
        cameraState = MediaState.OFF;
        screenToken = gemini.replaceCamera();
        screenFeed = source;
        sounds.play(CallSounds.Cue.ENABLE);
        listener.onStateChanged();
        return true;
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
        int token = microphoneToken = gemini.replaceMicrophone();
        CallAudio.Speaker playback = speaker;
        microphone = new CallAudio.Microphone(context, (pcm, length) ->
                (!echoProtection || !playback.mayEcho()) && gemini.audio(token, pcm, length),
                () -> main.post(() -> {
                    if (closed || token != microphoneToken) return;
                    microphoneState = MediaState.ON;
                    if (microphoneEnableCue) sounds.play(CallSounds.Cue.ENABLE);
                    microphoneEnableCue = false;
                    listener.onStateChanged();
                }),
                () -> main.post(() -> {
                    if (closed || token != microphoneToken) return;
                    microphoneStreaming = true;
                    playConnectionCueWhenReady();
                }),
                () -> main.post(() -> {
                    if (closed || token != microphoneToken) return;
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
        flashlight.releaseForCamera();
        int token = cameraToken = gemini.replaceCamera();
        Runnable unavailable = () -> {
            if (closed || token != cameraToken) return;
            stopCamera();
            cameraState = MediaState.ERROR;
            cameraEnableCue = false;
            restoreLights();
            listener.onStateChanged();
        };
        camera = new CameraFeed(context, frontCamera, jpeg -> gemini.video(token, jpeg), () -> {
            if (closed || token != cameraToken) return;
            cameraState = MediaState.ON;
            if (cameraEnableCue) sounds.play(CallSounds.Cue.ENABLE);
            cameraEnableCue = false;
            restoreLights();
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
            audioRoute = new CommunicationAudio(context);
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
        cancelScreenshot("The live connection was interrupted");
        status = R.string.call_reconnecting;
        if (speaker != null) speaker.interrupt();
        onTurnComplete();
        listener.onStateChanged();
    }

    @Override
    public void onAudio(byte[] pcm) {
        if (speaker != null) speaker.play(pcm);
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
