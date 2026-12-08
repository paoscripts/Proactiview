package pl.proactivelive.app;

import android.content.Context;
import android.Manifest;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.ExecutorService;
import java.util.function.Consumer;

final class ActiveCall implements GeminiLive.Listener {
    enum MediaState { OFF, STARTING, ON, ERROR }

    private record MediaBeforePause(boolean microphone, boolean camera, boolean cameraLight, boolean flashlight) {}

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
    }

    final String id;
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
        restoreCameraLight = false;
        restoreFlashlight = false;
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
        if (!wantsCamera()) restoreLights();
        listener.onStateChanged();
    }

    private void restoreLights() {
        boolean cameraLight = restoreCameraLight;
        boolean torch = restoreFlashlight;
        restoreCameraLight = false;
        restoreFlashlight = false;
        boolean cameraRestored = !cameraLight || setLight(false, true) == LightResult.APPLIED;
        boolean torchRestored = !torch || setLight(true, true) == LightResult.APPLIED;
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
        if (closed || isMediaPaused()) return LightResult.UNAVAILABLE;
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
        listener.onStateChanged();
        return LightResult.APPLIED;
    }

    @Override
    public String onLightRequested(boolean flashlight, boolean enabled) {
        if (!connected || !microphoneStreaming) return "Live voice input is paused or unavailable";
        return setLight(flashlight, enabled).error;
    }

    @Override
    public void onPhotoRequested(Consumer<CallPhoto.Result> complete) {
        if (!canEndByVoice()) {
            complete.accept(CallPhoto.Result.failed("Live voice input is paused or unavailable"));
            return;
        }
        capturePhoto(complete);
    }

    boolean canTakePhoto() {
        return !closed && connected && cameraState == MediaState.ON && !savingPhoto;
    }

    void takePhoto() {
        capturePhoto(result -> {
            if (result.error() != null) listener.onMediaNotice(R.string.call_photo_failed);
        });
    }

    private void capturePhoto(Consumer<CallPhoto.Result> complete) {
        if (savingPhoto) {
            complete.accept(CallPhoto.Result.failed("A photo is already being saved"));
            return;
        }
        if (Build.VERSION.SDK_INT <= 28 && context.checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE)
                != PackageManager.PERMISSION_GRANTED) {
            complete.accept(CallPhoto.Result.failed("Storage permission is required to save photos on this device"));
            return;
        }
        byte[] frame = canTakePhoto() && camera != null ? camera.photoFrame() : null;
        if (frame == null) {
            complete.accept(CallPhoto.Result.failed("A fresh frame from the active camera is unavailable"));
            return;
        }
        savingPhoto = true;
        listener.onStateChanged();
        storage.execute(() -> {
            CallPhoto.Result result = CallPhoto.save(context, frame);
            main.post(() -> {
                savingPhoto = false;
                if (result.error() == null) sounds.play(CallSounds.Cue.PHOTO);
                if (closed) return;
                listener.onStateChanged();
                if (result.error() == null) listener.onMediaNotice(R.string.call_photo_saved);
                complete.accept(result);
            });
        });
    }

    void setFrontCamera(boolean front) {
        if (frontCamera == front || isMediaPaused()) return;
        frontCamera = front;
        if (wantsCamera() || cameraState == MediaState.ERROR) {
            stopCamera();
            cameraState = MediaState.STARTING;
            if (connected) startCamera();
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
        stopMicrophone();
        stopCamera();
        flashlight.close();
        if (speaker != null) speaker.close();
        if (audioRoute != null) audioRoute.close();
        sounds.cancelPendingConnect();
        if (wasConnected) sounds.play(CallSounds.Cue.DISCONNECT);
    }
}
