package pl.proactivelive.app;

import android.media.AudioAttributes;
import android.media.MediaDataSource;
import android.media.MediaPlayer;
import android.os.Handler;
import android.os.Looper;

import java.io.IOException;
import java.util.Locale;
import java.util.concurrent.Executor;
import java.util.concurrent.TimeUnit;
import java.util.function.IntConsumer;

import org.json.JSONException;

import okhttp3.Call;
import okhttp3.Callback;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.Response;
import okhttp3.ResponseBody;

final class VoicePreview {
    // These are the demonstrations linked from Firebase's Gemini voice table.
    private static final String DEMOS =
            "https://firebase.google.com/static/docs/ai-logic/audio/voices/chirp3-hd-";
    private static final OkHttpClient HTTP = new OkHttpClient.Builder().callTimeout(20, TimeUnit.SECONDS).build();

    private final Handler main = new Handler(Looper.getMainLooper());
    private final Runnable timeout = () -> finish(R.string.voice_preview_error);
    private final VoiceCache cache;
    private final Executor worker;
    private MediaPlayer player;
    private Call download;
    private IntConsumer onFinished;

    VoicePreview(VoiceCache cache, Executor worker) {
        this.cache = cache;
        this.worker = worker;
    }

    void play(String voice, String key, String sampleText, boolean useDemo, IntConsumer finished) {
        stop();
        MediaPlayer next = new MediaPlayer();
        player = next;
        onFinished = finished;
        next.setAudioAttributes(new AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build());
        next.setOnCompletionListener(ended -> {
            if (player == ended) finish(0);
        });
        next.setOnErrorListener((failed, what, extra) -> {
            if (player == failed) finish(R.string.voice_preview_error);
            return true;
        });
        String demo = useDemo ? demoUrl(voice) : null;
        String identity = demo != null ? "sample:demo:" + demo : "sample:gemini-3.8-flash-lite-tts:" + voice + "\n" + sampleText;
        main.postDelayed(timeout, 25_000);
        worker.execute(() -> {
            byte[] cached = cache.read(identity);
            main.post(() -> {
                if (player != next) return;
                if (cached != null) prepareSample(next, cached, null);
                else if (demo == null && key.isEmpty()) finish(R.string.key_missing);
                else {
                    try {
                        download = demo != null ? HTTP.newCall(new Request.Builder().url(demo).build())
                                : GeminiVoices.sample(key, voice, sampleText);
                        loadSample(next, download, identity, demo != null);
                    } catch (JSONException | IllegalArgumentException error) {
                        finish(R.string.voice_preview_error);
                    }
                }
            });
        });
    }

    private void loadSample(MediaPlayer next, Call request, String identity, boolean demo) {
        request.enqueue(new Callback() {
            @Override
            public void onFailure(Call call, IOException error) {
                main.post(() -> {
                    if (next == player) finish(R.string.voice_preview_error);
                });
            }

            @Override
            public void onResponse(Call call, Response response) {
                try (response) {
                    ResponseBody body = response.body();
                    if (!response.isSuccessful() || body == null) throw new IOException("Voice sample unavailable");
                    byte[] audio = demo ? body.bytes() : GeminiVoices.readSample(response);
                    main.post(() -> prepareSample(next, audio, identity));
                } catch (IOException | JSONException | IllegalArgumentException error) {
                    onFailure(call, new IOException(error));
                }
            }
        });
    }

    private void prepareSample(MediaPlayer next, byte[] audio, String newCacheEntry) {
        if (next != player) return;
        download = null;
        try {
            next.setOnPreparedListener(ready -> {
                if (player != ready) return;
                main.removeCallbacks(timeout);
                if (newCacheEntry != null) worker.execute(() -> cache.write(newCacheEntry, audio));
                try {
                    ready.start();
                } catch (IllegalStateException error) {
                    finish(R.string.voice_preview_error);
                }
            });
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
            finish(R.string.voice_preview_error);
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
        if (player != null) finish(0);
    }

    private void finish(int notice) {
        main.removeCallbacks(timeout);
        if (download != null) {
            download.cancel();
            download = null;
        }
        MediaPlayer previous = player;
        IntConsumer completed = onFinished;
        player = null;
        onFinished = null;
        previous.release();
        completed.accept(notice);
    }
}
