package pl.proactivelive.app;

import android.Manifest;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.pm.ServiceInfo;
import android.media.projection.MediaProjection;
import android.media.projection.MediaProjectionManager;
import android.os.Binder;
import android.os.Build;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;

import java.util.List;

public final class CallService extends Service implements ActiveCall.Listener {
    private static final String CHANNEL = "live_conversation";
    private static final String END_ACTION = "pl.proactivelive.app.END_CONVERSATION";
    private static final int NOTIFICATION = 1;

    final class Connection extends Binder {
        CallService service() { return CallService.this; }
    }

    private final Handler main = new Handler(Looper.getMainLooper());
    private final Runnable saveTranscript = () -> {
        saveScheduled = false;
        persist(this.call);
    };
    private ActiveCall call;
    private ActiveCall.Listener observer;
    private ShakeGesture shake;
    private boolean stopShakeAfterResume;
    private boolean saveScheduled;
    private boolean projecting;

    @Override
    public void onCreate() {
        super.onCreate();
        shake = new ShakeGesture(this, () -> {
            if (call == null) return;
            if (call.outsideCallTab()) {
                if (observer != null) observer.onTabGesture();
            } else call.toggleMediaPause();
        });
    }

    @Override
    public IBinder onBind(Intent intent) {
        return new Connection();
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        if (intent != null && END_ACTION.equals(intent.getAction())) {
            if (call == null) stopSelf(startId);
            else endCall(R.string.call_ended);
        }
        return START_NOT_STICKY;
    }

    ActiveCall attach(ActiveCall.Listener listener) {
        observer = listener;
        return call;
    }

    void detach(ActiveCall.Listener listener) {
        if (observer == listener) observer = null;
    }

    ActiveCall begin(java.util.List<ActiveCall.Model> models, boolean echoProtection, boolean keepHistory,
                     HistoryStore.Conversation conversation, List<HistoryStore.Entry> entries) {
        if (call != null) return call;
        boolean microphone = hasPermission(Manifest.permission.RECORD_AUDIO);
        boolean camera = hasPermission(Manifest.permission.CAMERA);
        try {
            // The bound activity calls this while visible, before opening the microphone or camera.
            startForegroundService(new Intent(this, CallService.class));
            promote(microphone, camera);
        } catch (IllegalStateException | SecurityException unavailable) {
            stopSelf();
            return null;
        }
        call = new ActiveCall(this, ((ProactiviewApp) getApplication()).captures, models,
                echoProtection, microphone, camera || glassesEnabled(), keepHistory, conversation, entries, this);
        call.start();
        return call;
    }

    boolean startProjection(int code, Intent consent, int width, int height, int density, boolean screenshot) {
        if (call == null || call.ownsProjection()
                || !(screenshot ? call.canCaptureScreenshot() : call.canShareScreen())) return false;
        MediaProjection projection = null;
        try {
            projecting = true;
            if (!refreshMediaTypes()) return false;
            projection = getSystemService(MediaProjectionManager.class).getMediaProjection(code, consent);
            if (projection == null) return false;
            return screenshot ? call.startScreenshot(projection, width, height, density)
                    : call.startScreenSharing(projection, width, height, density);
        } catch (RuntimeException unavailable) {
            if (projection != null) projection.stop();
            return false;
        } finally {
            if (!call.ownsProjection()) onScreenSharingStopped();
        }
    }

    @Override
    public boolean requestScreenshotConsent() {
        return observer != null && observer.requestScreenshotConsent();
    }

    @Override
    public void onScreenSharingStopped() {
        if (!projecting) return;
        projecting = false;
        if (call != null) refreshMediaTypes();
    }

    private boolean hasPermission(String permission) {
        return checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED;
    }

    boolean glassesEnabled() {
        return Build.VERSION.SDK_INT >= 29 && RayBan.enabled(this);
    }

    boolean refreshMediaTypes() {
        if (call == null) return false;
        try {
            promote(hasPermission(Manifest.permission.RECORD_AUDIO), hasPermission(Manifest.permission.CAMERA));
            return true;
        } catch (IllegalStateException | SecurityException unavailable) {
            return false;
        }
    }

    private void promote(boolean microphone, boolean camera) {
        NotificationManager notifications = getSystemService(NotificationManager.class);
        notifications.createNotificationChannel(new NotificationChannel(CHANNEL,
                getText(R.string.call_heading), NotificationManager.IMPORTANCE_LOW));
        int flags = PendingIntent.FLAG_IMMUTABLE;
        PendingIntent open = PendingIntent.getActivity(this, 0, new Intent(this, MainActivity.class)
                .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP | Intent.FLAG_ACTIVITY_SINGLE_TOP), flags);
        PendingIntent end = PendingIntent.getService(this, 0,
                new Intent(this, CallService.class).setAction(END_ACTION), flags);
        Notification notification = new Notification.Builder(this, CHANNEL)
                .setSmallIcon(R.drawable.ic_call_notification)
                .setContentTitle(getText(R.string.app_name))
                .setContentText(getText(R.string.call_background_notification))
                .setContentIntent(open)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setCategory(Notification.CATEGORY_SERVICE)
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .addAction(new Notification.Action.Builder(null, getText(R.string.call_end), end).build())
                .build();
        if (Build.VERSION.SDK_INT >= 29) {
            int types = ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK;
            if (projecting) types |= ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION;
            if (glassesEnabled()) types |= ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE;
            if (Build.VERSION.SDK_INT >= 30) {
                if (microphone) types |= ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE;
                if (camera) types |= ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA;
            }
            startForeground(NOTIFICATION, notification, types);
        } else {
            startForeground(NOTIFICATION, notification);
        }
    }

    boolean enableShake(ShakeGesture.Sensitivity sensitivity) {
        return shake.start(sensitivity);
    }

    void updateShake(boolean enabled, ShakeGesture.Sensitivity sensitivity) {
        if (call == null) return;
        stopShakeAfterResume = !enabled && call.manuallyPaused();
        shake.stop();
        if (enabled || stopShakeAfterResume) shake.start(sensitivity);
    }

    @Override
    public void onStateChanged() {
        if (stopShakeAfterResume && call != null && !call.isMediaPaused()) {
            stopShakeAfterResume = false;
            shake.stop();
        }
        if (observer != null) observer.onStateChanged();
    }

    @Override
    public void onModelSwitched(String id, int cause, String code) {
        if (observer != null) observer.onModelSwitched(id, cause, code);
    }

    @Override
    public void onMediaNotice(int message) {
        if (observer != null) observer.onMediaNotice(message);
    }

    @Override
    public void onTranscriptChanged() {
        if (call != null && call.keepsHistory() && !saveScheduled) {
            saveScheduled = true;
            main.postDelayed(saveTranscript, 650);
        }
        if (observer != null) observer.onTranscriptChanged();
    }

    private void persist(ActiveCall source) {
        if (source == null || (!source.keepsHistory() && !source.discardChanges())) return;
        List<HistoryStore.Entry> changes = source.takeChanges();
        if (changes.isEmpty() && !source.discardChanges()) return;
        ProactiviewApp app = (ProactiviewApp) getApplication();
        app.storage.execute(() -> {
            try {
                if (source.discardChanges()) app.history.discardChanges(source.id, source.firstNewPosition());
                else app.history.save(source.id, source.startedAt, changes);
            } catch (RuntimeException error) {
                app.record(DiagnosticLog.Event.HISTORY_ERROR);
                main.post(() -> {
                    if (observer != null && (call == null || call == source)) {
                        observer.onMediaNotice(R.string.history_error);
                    }
                });
            }
        });
    }

    @Override
    public void onCallEnded(int status) {
        endCall(status);
    }

    void endCall(int status) {
        if (closeCall()) {
            stopForeground(STOP_FOREGROUND_REMOVE);
            stopSelf();
            if (observer != null) observer.onCallEnded(status);
        }
    }

    private boolean closeCall() {
        if (call == null) return false;
        stopShakeAfterResume = false;
        shake.stop();
        main.removeCallbacks(saveTranscript);
        saveScheduled = false;
        ActiveCall finished = call;
        call = null;
        finished.close();
        persist(finished);
        return true;
    }

    @Override
    public void onDestroy() {
        observer = null;
        closeCall();
        super.onDestroy();
    }
}
