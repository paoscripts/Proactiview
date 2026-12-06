package pl.proactivelive.app;

import android.content.Context;
import android.hardware.camera2.CameraAccessException;
import android.hardware.camera2.CameraCharacteristics;
import android.hardware.camera2.CameraManager;
import android.os.Handler;

final class PhoneFlashlight {
    private final CameraManager manager;
    private final Runnable changed;
    final String cameraId;
    private boolean enabled;
    private boolean owned;
    private boolean registered;

    PhoneFlashlight(Context context, Handler main, Runnable changed) {
        manager = context.getSystemService(CameraManager.class);
        this.changed = changed;
        cameraId = findFlash();
        if (cameraId != null) {
            try {
                manager.registerTorchCallback(callback, main);
                registered = true;
            } catch (RuntimeException ignored) {
                // setTorchMode can still report whether a manual change succeeds.
            }
        }
    }

    private String findFlash() {
        if (manager == null) return null;
        String fallback = null;
        try {
            for (String id : manager.getCameraIdList()) {
                CameraCharacteristics info = manager.getCameraCharacteristics(id);
                if (!Boolean.TRUE.equals(info.get(CameraCharacteristics.FLASH_INFO_AVAILABLE))) continue;
                if (Integer.valueOf(CameraCharacteristics.LENS_FACING_BACK)
                        .equals(info.get(CameraCharacteristics.LENS_FACING))) return id;
                if (fallback == null) fallback = id;
            }
        } catch (CameraAccessException | RuntimeException ignored) {
            // Keep any flash already discovered.
        }
        return fallback;
    }

    private final CameraManager.TorchCallback callback = new CameraManager.TorchCallback() {
        @Override
        public void onTorchModeChanged(String id, boolean on) {
            if (!registered || !id.equals(cameraId)) return;
            enabled = on;
            changed.run();
        }

        @Override
        public void onTorchModeUnavailable(String id) {
            onTorchModeChanged(id, false);
        }
    };

    boolean isOn() {
        return enabled;
    }

    boolean setEnabled(boolean on) {
        if (cameraId == null) return false;
        try {
            manager.setTorchMode(cameraId, on);
            enabled = on;
            owned = on;
            return true;
        } catch (CameraAccessException | RuntimeException error) {
            return false;
        }
    }

    boolean turnOff() {
        return (!enabled && !owned) || setEnabled(false);
    }

    void releaseForCamera() {
        if (owned) setEnabled(false);
    }

    void close() {
        if (registered) {
            registered = false;
            manager.unregisterTorchCallback(callback);
        }
        turnOff();
    }
}
