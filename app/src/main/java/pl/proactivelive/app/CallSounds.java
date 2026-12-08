package pl.proactivelive.app;

import android.content.Context;
import android.content.res.AssetFileDescriptor;
import android.content.res.AssetManager;
import android.media.AudioAttributes;
import android.media.MediaPlayer;
import android.util.Log;

import java.io.IOException;
import java.util.ArrayDeque;

final class CallSounds {
    enum Cue {
        CONNECT("connect.ogg"),
        DISCONNECT("disconnect.ogg"),
        ENABLE("new-enable.ogg"),
        DISABLE("new-disable.ogg"),
        SHAKE_OFF("shakeoff.ogg"),
        SHAKE_ON("shakeon.ogg"),
        PHOTO("Photo.ogg");

        final String asset;

        Cue(String asset) {
            this.asset = asset;
        }
    }

    private static CallSounds instance;

    static CallSounds get(Context context) {
        // A disconnect cue can still be playing when the activity closes.
        if (instance == null) instance = new CallSounds(context.getApplicationContext().getAssets());
        return instance;
    }

    private final AssetManager assets;
    private final ArrayDeque<Cue> pending = new ArrayDeque<>();
    private MediaPlayer player;
    private Cue current;
    private boolean playing;

    private CallSounds(AssetManager assets) {
        this.assets = assets;
    }

    void play(Cue cue) {
        pending.addLast(cue);
        if (player == null) playNext();
    }

    void cancelPendingConnect() {
        pending.remove(Cue.CONNECT);
        pending.removeIf(cue -> cue == Cue.SHAKE_OFF || cue == Cue.SHAKE_ON);
        if (current == Cue.CONNECT && !playing) finish(player);
    }

    private void playNext() {
        Cue cue = pending.pollFirst();
        if (cue == null) return;
        MediaPlayer next = new MediaPlayer();
        player = next;
        current = cue;
        next.setAudioAttributes(new AudioAttributes.Builder()
                .setUsage(cue == Cue.DISCONNECT ? AudioAttributes.USAGE_MEDIA
                        : AudioAttributes.USAGE_VOICE_COMMUNICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build());
        next.setOnPreparedListener(ready -> {
            if (player != ready) return;
            try {
                ready.start();
                playing = true;
            } catch (IllegalStateException error) {
                finish(ready);
            }
        });
        next.setOnCompletionListener(this::finish);
        next.setOnErrorListener((failed, what, extra) -> {
            finish(failed);
            return true;
        });
        try (AssetFileDescriptor asset = assets.openFd(cue.asset)) {
            next.setDataSource(asset.getFileDescriptor(), asset.getStartOffset(), asset.getLength());
            next.prepareAsync();
        } catch (IOException | RuntimeException error) {
            Log.w("CallSounds", "Could not play " + cue.asset, error);
            finish(next);
        }
    }

    private void finish(MediaPlayer finished) {
        if (player != finished) return;
        player = null;
        current = null;
        playing = false;
        finished.release();
        playNext();
    }
}
