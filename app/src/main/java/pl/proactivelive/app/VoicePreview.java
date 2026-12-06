package pl.proactivelive.app;

import android.media.AudioAttributes;
import android.media.MediaDataSource;
import android.media.MediaPlayer;
import android.os.Handler;
import android.os.Looper;

import java.io.IOException;
import java.util.Locale;
import java.util.function.Consumer;

import org.json.JSONException;

import okhttp3.Call;
import okhttp3.Callback;
import okhttp3.Response;

final class VoicePreview {
    // These are the demonstrations linked from Firebase's Gemini voice table.
    private static final String DEMOS =
            "https://firebase.google.com/static/docs/ai-logic/audio/voices/chirp3-hd-";

    private final Handler main = new Handler(Looper.getMainLooper());
    private final Runnable timeout = () -> finish(true);
    private MediaPlayer player;
    private Call download;
    private Consumer<Boolean> onFinished;

    void play(String voice, String key, String sampleText, boolean useDemo, Consumer<Boolean> finished) {
        stop();
        MediaPlayer next = new MediaPlayer();
        player = next;
        onFinished = finished;
        next.setAudioAttributes(new AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build());
        next.setOnPreparedListener(ready -> {
            if (player != ready) return;
            main.removeCallbacks(timeout);
            try {
                ready.start();
            } catch (IllegalStateException error) {
                finish(true);
            }
        });
        next.setOnCompletionListener(ended -> {
            if (player == ended) finish(false);
        });
        next.setOnErrorListener((failed, what, extra) -> {
            if (player == failed) finish(true);
            return true;
        });
        try {
            if (useDemo) {
                next.setDataSource(demoUrl(voice));
                next.prepareAsync();
            } else {
                loadSample(next, key, voice, sampleText);
            }
            main.postDelayed(timeout, 25_000);
        } catch (IOException | JSONException | RuntimeException error) {
            finish(true);
        }
    }

    private void loadSample(MediaPlayer next, String key, String voice, String sampleText) throws JSONException {
        download = GeminiVoices.sample(key, voice, sampleText);
        download.enqueue(new Callback() {
            @Override
            public void onFailure(Call call, IOException error) {
                main.post(() -> {
                    if (next == player) finish(true);
                });
            }

            @Override
            public void onResponse(Call call, Response response) {
                try (response) {
                    byte[] audio = GeminiVoices.readSample(response);
                    main.post(() -> prepareSample(next, audio));
                } catch (IOException | JSONException | IllegalArgumentException error) {
                    onFailure(call, new IOException(error));
                }
            }
        });
    }

    private void prepareSample(MediaPlayer next, byte[] audio) {
        if (next != player) return;
        download = null;
        try {
            next.setDataSource(new MediaDataSource() {
                @Override
                public int readAt(long position, byte[] buffer, int offset, int size) {
                    if (position >= audio.length) return -1;
                    int count = Math.min(size, audio.length - (int) position);
                    System.arraycopy(audio, (int) position, buffer, offset, count);
                    return count;
                }

                @Override
                public long getSize() { return audio.length; }

                @Override
                public void close() {}
            });
            next.prepareAsync();
        } catch (RuntimeException error) {
            finish(true);
        }
    }

    private String demoUrl(String voice) {
        String file = switch (voice) {
            case "" -> "zephyr";
            case "Aoede" -> "aoeda";
            default -> voice.toLowerCase(Locale.ROOT);
        };
        return DEMOS + file + ".wav";
    }

    void stop() {
        if (player != null) finish(false);
    }

    private void finish(boolean failed) {
        main.removeCallbacks(timeout);
        if (download != null) {
            download.cancel();
            download = null;
        }
        MediaPlayer previous = player;
        Consumer<Boolean> completed = onFinished;
        player = null;
        onFinished = null;
        previous.release();
        completed.accept(failed);
    }
}
