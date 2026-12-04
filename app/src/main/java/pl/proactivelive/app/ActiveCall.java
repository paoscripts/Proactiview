package pl.proactivelive.app;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;

final class ActiveCall implements GeminiLive.Listener {
    enum MediaState { OFF, STARTING, ON, ERROR }

    interface Listener {
        void onStateChanged();
        void onTranscriptChanged();
        void onCallEnded(int status);
    }

    final String id;
    final long startedAt;
    private final Context context;
    private final Listener listener;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final GeminiLive gemini;
    private final CallSounds sounds;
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

    ActiveCall(Context context, String instruction, String voiceName, boolean echoProtection, boolean microphoneAllowed,
               boolean cameraAllowed, HistoryStore.Conversation conversation,
               List<HistoryStore.Entry> history, Listener listener) {
        this.context = context;
        this.listener = listener;
        this.echoProtection = echoProtection;
        id = conversation == null ? UUID.randomUUID().toString() : conversation.id();
        startedAt = conversation == null ? System.currentTimeMillis() : conversation.startedAt();
        transcript = new ArrayList<>(history);
        microphoneState = microphoneAllowed ? MediaState.STARTING : MediaState.OFF;
        cameraState = cameraAllowed ? MediaState.STARTING : MediaState.OFF;
        gemini = new GeminiLive(instruction, voiceName, history, this);
        sounds = CallSounds.get(context);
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
        stopMicrophone();
        microphoneState = enabled ? MediaState.STARTING : MediaState.OFF;
        microphoneEnableCue = enabled;
        if (enabled && connected) startMicrophone();
        if (!enabled) sounds.play(CallSounds.Cue.DISABLE);
        listener.onStateChanged();
    }

    void setCamera(boolean enabled) {
        stopCamera();
        cameraState = enabled ? MediaState.STARTING : MediaState.OFF;
        cameraEnableCue = enabled;
        if (enabled && connected) startCamera();
        if (!enabled) sounds.play(CallSounds.Cue.DISABLE);
        listener.onStateChanged();
    }

    void setFrontCamera(boolean front) {
        if (frontCamera == front) return;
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
        microphoneStreaming = false;
        if (microphone != null) {
            microphone.close();
            microphone = null;
        }
    }

    private void startCamera() {
        int token = cameraToken = gemini.replaceCamera();
        Runnable unavailable = () -> {
            if (closed || token != cameraToken) return;
            stopCamera();
            cameraState = MediaState.ERROR;
            cameraEnableCue = false;
            listener.onStateChanged();
        };
        camera = new CameraFeed(context, frontCamera, jpeg -> gemini.video(token, jpeg), () -> {
            if (closed || token != cameraToken) return;
            cameraState = MediaState.ON;
            if (cameraEnableCue) sounds.play(CallSounds.Cue.ENABLE);
            cameraEnableCue = false;
            listener.onStateChanged();
        }, unavailable);
        camera.start();
        main.postDelayed(() -> {
            if (cameraState == MediaState.STARTING) unavailable.run();
        }, 8000);
    }

    private void stopCamera() {
        cameraToken = gemini.replaceCamera();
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
        onTurnComplete();
        listener.onStateChanged();
    }

    @Override
    public void onAudio(byte[] pcm) {
        if (speaker != null) speaker.play(pcm);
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
        if (speaker != null) speaker.close();
        if (audioRoute != null) audioRoute.close();
        sounds.cancelPendingConnect();
        if (wasConnected) sounds.play(CallSounds.Cue.DISCONNECT);
    }
}
