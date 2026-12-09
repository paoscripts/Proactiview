package pl.proactivelive.app;

import android.annotation.SuppressLint;
import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.ImageFormat;
import android.graphics.Matrix;
import android.graphics.Rect;
import android.graphics.YuvImage;
import android.hardware.camera2.CameraAccessException;
import android.hardware.camera2.CameraCaptureSession;
import android.hardware.camera2.CameraCharacteristics;
import android.hardware.camera2.CameraDevice;
import android.hardware.camera2.CameraManager;
import android.hardware.camera2.CaptureRequest;
import android.hardware.camera2.params.StreamConfigurationMap;
import android.hardware.display.DisplayManager;
import android.media.Image;
import android.media.ImageReader;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.Looper;
import android.os.SystemClock;
import android.util.Size;
import android.view.Display;
import android.view.Surface;

import java.io.ByteArrayOutputStream;
import java.nio.ByteBuffer;
import java.util.Arrays;
import java.util.Collections;
import java.util.Comparator;
import java.util.function.Consumer;

final class CameraFeed {
    private static final long FRAME_INTERVAL_MS = 1000;
    private static final long MAX_PHOTO_AGE_MS = 3000;

    private record Frame(long capturedAt, byte[] jpeg) {}

    private final CameraManager manager;
    private final DisplayManager displays;
    private final boolean front;
    private final Consumer<byte[]> frames;
    private final Runnable started;
    private final Runnable failed;
    private final Runnable initiallyDark;
    private final StartupLowLight startupLowLight;
    private final Handler main = new Handler(Looper.getMainLooper());
    private volatile boolean closed;
    private volatile Frame latestFrame;
    private HandlerThread encoder;
    private Handler encoderHandler;
    private ImageReader images;
    private CameraDevice device;
    private CameraCaptureSession session;
    private CaptureRequest.Builder request;
    private String cameraId;
    private boolean flashAvailable;
    private boolean lightOn;
    private long nextFrameAt;
    private boolean receivedFrame;
    private int sensorOrientation;
    private boolean continuousFocus;

    CameraFeed(Context context, boolean front, Consumer<byte[]> frames, Runnable started, Runnable failed,
               Runnable initiallyDark) {
        manager = context.getSystemService(CameraManager.class);
        displays = context.getSystemService(DisplayManager.class);
        this.front = front;
        this.frames = frames;
        this.started = started;
        this.failed = failed;
        this.initiallyDark = initiallyDark;
        startupLowLight = initiallyDark == null ? null : new StartupLowLight();
    }

    @SuppressLint("MissingPermission")
    void start() {
        try {
            if (manager != null) {
                for (String id : manager.getCameraIdList()) {
                    CameraCharacteristics info = manager.getCameraCharacteristics(id);
                    Integer facing = info.get(CameraCharacteristics.LENS_FACING);
                    int wanted = front ? CameraCharacteristics.LENS_FACING_FRONT
                            : CameraCharacteristics.LENS_FACING_BACK;
                    if (facing != null && facing == wanted && prepareReader(info)) {
                        cameraId = id;
                        flashAvailable = Boolean.TRUE.equals(info.get(CameraCharacteristics.FLASH_INFO_AVAILABLE));
                        manager.openCamera(id, deviceCallback, main);
                        return;
                    }
                }
            }
        } catch (CameraAccessException | RuntimeException error) {
            fail();
            return;
        }
        fail();
    }

    private boolean prepareReader(CameraCharacteristics info) {
        StreamConfigurationMap map = info.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP);
        Size[] sizes = map == null ? null : map.getOutputSizes(ImageFormat.YUV_420_888);
        if (sizes == null || sizes.length == 0) return false;
        Size size = Arrays.stream(sizes)
                .min(Comparator.comparingLong(candidate ->
                        Math.abs((long) candidate.getWidth() * candidate.getHeight() - 640 * 480)))
                .orElse(sizes[0]);
        Integer angle = info.get(CameraCharacteristics.SENSOR_ORIENTATION);
        sensorOrientation = angle == null ? 0 : angle;
        int[] focusModes = info.get(CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES);
        continuousFocus = focusModes != null && Arrays.stream(focusModes)
                .anyMatch(mode -> mode == CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_VIDEO);

        encoder = new HandlerThread("Gemini camera frames");
        encoder.start();
        encoderHandler = new Handler(encoder.getLooper());
        images = ImageReader.newInstance(size.getWidth(), size.getHeight(), ImageFormat.YUV_420_888, 3);
        images.setOnImageAvailableListener(this::onImage, encoderHandler);
        return true;
    }

    private final CameraDevice.StateCallback deviceCallback = new CameraDevice.StateCallback() {
        @Override
        public void onOpened(CameraDevice opened) {
            if (closed) {
                opened.close();
                return;
            }
            device = opened;
            try {
                opened.createCaptureSession(Collections.singletonList(images.getSurface()), sessionCallback, main);
            } catch (CameraAccessException | RuntimeException error) {
                fail();
            }
        }

        @Override
        public void onDisconnected(CameraDevice disconnected) {
            disconnected.close();
            fail();
        }

        @Override
        public void onError(CameraDevice broken, int error) {
            broken.close();
            fail();
        }
    };

    private final CameraCaptureSession.StateCallback sessionCallback =
            new CameraCaptureSession.StateCallback() {
        @Override
        public void onConfigured(CameraCaptureSession configured) {
            if (closed) {
                configured.close();
                return;
            }
            session = configured;
            try {
                request = device.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW);
                request.addTarget(images.getSurface());
                if (continuousFocus) {
                    request.set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_VIDEO);
                }
                if (flashAvailable) {
                    request.set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON);
                    request.set(CaptureRequest.FLASH_MODE, CaptureRequest.FLASH_MODE_OFF);
                }
                configured.setRepeatingRequest(request.build(), null, main);
            } catch (CameraAccessException | RuntimeException error) {
                fail();
            }
        }

        @Override
        public void onConfigureFailed(CameraCaptureSession configured) {
            configured.close();
            fail();
        }
    };

    boolean usesCamera(String id) {
        return id != null && id.equals(cameraId);
    }

    boolean canSetLight() {
        return !closed && flashAvailable && request != null;
    }

    boolean lightOn() {
        return lightOn;
    }

    boolean setLight(boolean enabled) {
        if (!canSetLight()) return false;
        if (lightOn == enabled) return true;
        try {
            request.set(CaptureRequest.FLASH_MODE,
                    enabled ? CaptureRequest.FLASH_MODE_TORCH : CaptureRequest.FLASH_MODE_OFF);
            session.setRepeatingRequest(request.build(), null, main);
            lightOn = enabled;
            return true;
        } catch (CameraAccessException | RuntimeException error) {
            return false;
        }
    }

    private void onImage(ImageReader reader) {
        if (closed) return;
        try (Image image = reader.acquireLatestImage()) {
            long now = SystemClock.elapsedRealtime();
            if (image == null || now < nextFrameAt) return;
            nextFrameAt = now + FRAME_INTERVAL_MS;
            byte[] jpeg = encode(image, now);
            if (!closed) {
                latestFrame = new Frame(now, jpeg);
                frames.accept(jpeg);
                if (!receivedFrame) {
                    receivedFrame = true;
                    main.post(started);
                }
            }
        } catch (RuntimeException error) {
            main.post(this::fail);
        }
    }

    private byte[] encode(Image image, long capturedAt) {
        int width = image.getWidth();
        int height = image.getHeight();
        byte[] nv21 = new byte[width * height * 3 / 2];
        Image.Plane[] planes = image.getPlanes();
        copyPlane(planes[0], width, height, nv21, 0, 1);
        if (startupLowLight != null && startupLowLight.shouldTurnOn(nv21, width, height, capturedAt)) {
            main.post(initiallyDark);
        }
        copyPlane(planes[2], width / 2, height / 2, nv21, width * height, 2);
        copyPlane(planes[1], width / 2, height / 2, nv21, width * height + 1, 2);
        ByteArrayOutputStream jpeg = new ByteArrayOutputStream();
        YuvImage yuv = new YuvImage(nv21, ImageFormat.NV21, width, height, null);
        if (!yuv.compressToJpeg(new Rect(0, 0, width, height), 80, jpeg)) {
            throw new IllegalStateException("Frame conversion failed");
        }

        Display display = displays.getDisplay(Display.DEFAULT_DISPLAY);
        int degrees = switch (display == null ? Surface.ROTATION_0 : display.getRotation()) {
            case Surface.ROTATION_0 -> 0;
            case Surface.ROTATION_90 -> 90;
            case Surface.ROTATION_180 -> 180;
            case Surface.ROTATION_270 -> 270;
            default -> 0;
        };
        int rotation = (sensorOrientation + (front ? degrees : -degrees) + 360) % 360;
        byte[] encoded = jpeg.toByteArray();
        if (rotation == 0) return encoded;
        Bitmap bitmap = BitmapFactory.decodeByteArray(encoded, 0, encoded.length);
        if (bitmap == null) throw new IllegalStateException("Frame decoding failed");
        Matrix transform = new Matrix();
        transform.postRotate(rotation);
        Bitmap upright = Bitmap.createBitmap(bitmap, 0, 0, width, height, transform, true);
        try {
            jpeg.reset();
            if (!upright.compress(Bitmap.CompressFormat.JPEG, 80, jpeg)) {
                throw new IllegalStateException("Frame encoding failed");
            }
            return jpeg.toByteArray();
        } finally {
            if (upright != bitmap) upright.recycle();
            bitmap.recycle();
        }
    }

    private static void copyPlane(Image.Plane plane, int width, int height,
                                  byte[] output, int offset, int step) {
        ByteBuffer data = plane.getBuffer();
        int rowStart = data.position();
        int rowStride = plane.getRowStride();
        int pixelStride = plane.getPixelStride();
        for (int row = 0; row < height; row++, rowStart += rowStride) {
            if (step == 1 && pixelStride == 1) {
                data.position(rowStart);
                data.get(output, offset, width);
                offset += width;
                continue;
            }
            for (int column = 0; column < width; column++, offset += step) {
                output[offset] = data.get(rowStart + column * pixelStride);
            }
        }
    }

    void close() {
        if (closed) return;
        closed = true;
        latestFrame = null;
        if (session != null) session.close();
        if (device != null) device.close();
        if (encoderHandler != null) {
            encoderHandler.post(() -> {
                if (images != null) images.close();
                encoder.quitSafely();
            });
        }
    }

    byte[] photoFrame() {
        Frame frame = latestFrame;
        return closed || frame == null || SystemClock.elapsedRealtime() - frame.capturedAt() > MAX_PHOTO_AGE_MS
                ? null : frame.jpeg();
    }

    private void fail() {
        if (!closed) {
            close();
            failed.run();
        }
    }
}
