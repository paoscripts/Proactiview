package pl.proactivelive.app;

import android.graphics.Bitmap;
import android.graphics.PixelFormat;
import android.content.Context;
import android.hardware.display.DisplayManager;
import android.hardware.display.VirtualDisplay;
import android.media.Image;
import android.media.ImageReader;
import android.media.projection.MediaProjection;
import android.os.Handler;
import android.os.Build;
import android.os.HandlerThread;
import android.os.Looper;
import android.os.SystemClock;
import android.util.DisplayMetrics;
import android.view.Display;

import java.io.ByteArrayOutputStream;
import java.nio.ByteBuffer;
import java.util.function.Consumer;

final class ScreenFeed {
    private final MediaProjection projection;
    private final DisplayManager displays;
    private final int density;
    private final Runnable stopped;
    private final Consumer<byte[]> send;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final HandlerThread encoder = new HandlerThread("screen-encoder");
    private final Handler worker;
    private final MediaProjection.Callback callback = new MediaProjection.Callback() {
        @Override public void onStop() { if (!closed) stopped.run(); }
        @Override public void onCapturedContentResize(int width, int height) {
            resizeOrStop(width, height);
        }
    };
    private final DisplayManager.DisplayListener rotation = new DisplayManager.DisplayListener() {
        @Override public void onDisplayAdded(int id) { }
        @Override public void onDisplayRemoved(int id) { }
        @Override @SuppressWarnings("deprecation") public void onDisplayChanged(int id) {
            if (id != Display.DEFAULT_DISPLAY) return;
            Display screen = displays.getDisplay(id);
            if (screen == null) return;
            DisplayMetrics size = new DisplayMetrics();
            screen.getRealMetrics(size);
            resizeOrStop(size.widthPixels, size.heightPixels);
        }
    };
    private VirtualDisplay display;
    private volatile ImageReader reader;
    private volatile byte[] latest;
    private volatile boolean paused;
    private volatile boolean closed;
    private volatile int generation;
    private long nextFrameAt;

    ScreenFeed(Context context, MediaProjection projection, int density, Consumer<byte[]> send, Runnable stopped) {
        this.projection = projection;
        displays = context.getSystemService(DisplayManager.class);
        this.density = density;
        this.send = send;
        this.stopped = stopped;
        encoder.start();
        worker = new Handler(encoder.getLooper());
    }

    void start(int width, int height) {
        projection.registerCallback(callback, main);
        reader = createReader(width, height);
        display = projection.createVirtualDisplay("Proactiview", reader.getWidth(), reader.getHeight(), density,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR, reader.getSurface(), null, main);
        if (display == null) throw new IllegalStateException("Screen capture unavailable");
        if (Build.VERSION.SDK_INT < 34) displays.registerDisplayListener(rotation, main);
    }

    private ImageReader createReader(int width, int height) {
        double scale = Math.min(1, 1280d / Math.max(width, height));
        ImageReader replacement = ImageReader.newInstance(Math.max(1, (int) Math.round(width * scale)),
                Math.max(1, (int) Math.round(height * scale)), PixelFormat.RGBA_8888, 2);
        replacement.setOnImageAvailableListener(this::onImage, worker);
        return replacement;
    }

    private void resize(int width, int height) {
        ImageReader old = reader;
        ImageReader replacement = createReader(width, height);
        if (old.getWidth() == replacement.getWidth() && old.getHeight() == replacement.getHeight()) {
            replacement.close();
            return;
        }
        generation++;
        reader = replacement;
        latest = null;
        try {
            display.resize(replacement.getWidth(), replacement.getHeight(), density);
            if (!paused) display.setSurface(replacement.getSurface());
        } finally {
            worker.post(old::close);
        }
    }

    private void resizeOrStop(int width, int height) {
        if (closed || display == null || width <= 0 || height <= 0) return;
        try { resize(width, height); }
        catch (RuntimeException error) { stopped.run(); }
    }

    void setPaused(boolean value) {
        if (closed || paused == value) {
            return;
        }
        paused = value;
        generation++;
        latest = null;
        display.setSurface(value ? null : reader.getSurface());
    }

    byte[] latest() {
        return closed || paused ? null : latest;
    }

    private void onImage(ImageReader source) {
        if (closed || source != reader) return;
        int started = generation;
        try (Image image = source.acquireLatestImage()) {
            long now = SystemClock.elapsedRealtime();
            if (image == null || paused || now < nextFrameAt) return;
            nextFrameAt = now + 1000;
            Image.Plane plane = image.getPlanes()[0];
            int width = image.getWidth();
            int height = image.getHeight();
            int strideWidth = plane.getRowStride() / plane.getPixelStride();
            Bitmap padded = Bitmap.createBitmap(strideWidth, height, Bitmap.Config.ARGB_8888);
            Bitmap frame = padded;
            try {
                ByteBuffer pixels = plane.getBuffer();
                int expected = padded.getByteCount();
                if (pixels.remaining() < expected) {
                    // Some producers omit padding after the final row.
                    ByteBuffer paddedPixels = ByteBuffer.allocateDirect(expected);
                    paddedPixels.put(pixels).position(0);
                    pixels = paddedPixels;
                }
                padded.copyPixelsFromBuffer(pixels);
                if (strideWidth != width) frame = Bitmap.createBitmap(padded, 0, 0, width, height);
                ByteArrayOutputStream output = new ByteArrayOutputStream();
                if (!frame.compress(Bitmap.CompressFormat.JPEG, 85, output)) return;
                if (closed || paused || reader != source || generation != started) return;
                byte[] jpeg = output.toByteArray();
                latest = jpeg;
                send.accept(jpeg);
            } finally {
                if (frame != padded) frame.recycle();
                padded.recycle();
            }
        } catch (RuntimeException error) {
            main.post(() -> { if (!closed && reader == source) stopped.run(); });
        }
    }

    void close() {
        if (closed) return;
        closed = true;
        latest = null;
        if (display != null) display.release();
        if (Build.VERSION.SDK_INT < 34) displays.unregisterDisplayListener(rotation);
        projection.unregisterCallback(callback);
        projection.stop();
        ImageReader old = reader;
        reader = null;
        if (old != null) worker.post(old::close);
        encoder.quitSafely();
    }
}
