package pl.proactivelive.app;

import android.media.AudioAttributes;
import android.media.MediaPlayer;
import android.os.Handler;
import android.os.Looper;

import java.io.IOException;
import java.util.Locale;
import java.util.function.Consumer;

final class VoicePreview {
    // These are the demonstrations linked from Firebase's Gemini voice table.
    private static final String DEMOS =
            "https://firebase.google.com/static/docs/ai-logic/audio/voices/chirp3-hd-";

    private final Handler main = new Handler(Looper.getMainLooper());
    private final Runnable timeout = () -> finish(true);
    private MediaPlayer player;
    private Consumer<Boolean> onFinished;

    boolean isActive() {
        return player != null;
    }

    void play(String voice, Consumer<Boolean> finished) {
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
            next.setDataSource(demoUrl(voice));
            next.prepareAsync();
            main.postDelayed(timeout, 15_000);
        } catch (IOException | RuntimeException error) {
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
        if (isActive()) finish(false);
    }

    private void finish(boolean failed) {
        main.removeCallbacks(timeout);
        MediaPlayer previous = player;
        Consumer<Boolean> completed = onFinished;
        player = null;
        onFinished = null;
        previous.release();
        completed.accept(failed);
    }
}
