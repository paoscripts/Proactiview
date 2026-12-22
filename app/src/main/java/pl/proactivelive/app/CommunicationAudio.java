package pl.proactivelive.app;

import android.content.Context;
import android.media.AudioDeviceCallback;
import android.media.AudioDeviceInfo;
import android.media.AudioManager;
import android.media.AudioFocusRequest;
import android.media.AudioAttributes;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;

final class CommunicationAudio extends AudioDeviceCallback {
    private final AudioManager audio;
    private boolean closed;
    private boolean routeRequested;
    private boolean previousSpeakerphone;
    private final Runnable interrupted;
    private final Runnable resumed;
    private final AudioManager.OnAudioFocusChangeListener focusListener;
    private AudioManager.OnModeChangedListener modeListener;
    private AudioFocusRequest focusRequest;
    private boolean focusInterrupted;
    private boolean phoneModeActive;
    private boolean interruptionReported;

    @SuppressWarnings("deprecation")
    CommunicationAudio(Context context, Runnable interrupted, Runnable resumed) {
        audio = context.getSystemService(AudioManager.class);
        this.interrupted = interrupted;
        this.resumed = resumed;
        focusListener = change -> {
            if (change == AudioManager.AUDIOFOCUS_GAIN) setFocusInterrupted(false);
            else if (change == AudioManager.AUDIOFOCUS_LOSS
                    || change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT
                    || change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK) setFocusInterrupted(true);
        };
        if (Build.VERSION.SDK_INT >= 26) {
            AudioAttributes attributes = new AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build();
            focusRequest = new AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                    .setAudioAttributes(attributes)
                    .setOnAudioFocusChangeListener(focusListener)
                    .setWillPauseWhenDucked(true)
                    .build();
            audio.requestAudioFocus(focusRequest);
        } else {
            audio.requestAudioFocus(focusListener, AudioManager.STREAM_VOICE_CALL,
                    AudioManager.AUDIOFOCUS_GAIN_TRANSIENT);
        }
        if (Build.VERSION.SDK_INT < 31) previousSpeakerphone = audio.isSpeakerphoneOn();
        audio.setMode(AudioManager.MODE_IN_COMMUNICATION);
        if (Build.VERSION.SDK_INT >= 31) {
            modeListener = this::onAudioModeChanged;
            audio.addOnModeChangedListener(context.getMainExecutor(), modeListener);
        }
        updateRoute();
        audio.registerAudioDeviceCallback(this, new Handler(Looper.getMainLooper()));
    }

    private void setFocusInterrupted(boolean value) {
        focusInterrupted = value;
        updateInterruption();
    }

    private void onAudioModeChanged(int mode) {
        phoneModeActive = isPhoneMode(mode);
        updateInterruption();
    }

    private void updateInterruption() {
        if (closed) return;
        boolean shouldInterrupt = focusInterrupted || phoneModeActive;
        if (shouldInterrupt == interruptionReported) return;
        interruptionReported = shouldInterrupt;
        if (shouldInterrupt) interrupted.run();
        else resumed.run();
    }

    static boolean isPhoneMode(int mode) {
        return mode == AudioManager.MODE_RINGTONE || mode == AudioManager.MODE_IN_CALL;
    }

    @Override
    public void onAudioDevicesAdded(AudioDeviceInfo[] devices) {
        updateRoute();
    }

    @Override
    public void onAudioDevicesRemoved(AudioDeviceInfo[] devices) {
        updateRoute();
    }

    @SuppressWarnings("deprecation")
    private void updateRoute() {
        if (closed) return;
        if (Build.VERSION.SDK_INT >= 31) {
            AudioDeviceInfo current = audio.getCommunicationDevice();
            if (current != null && isExternal(current)) return;
            AudioDeviceInfo speaker = null;
            for (AudioDeviceInfo device : audio.getAvailableCommunicationDevices()) {
                if (isExternal(device)) {
                    if (audio.setCommunicationDevice(device)) {
                        routeRequested = true;
                        return;
                    }
                } else if (device.getType() == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER) {
                    speaker = device;
                }
            }
            if (speaker != null && (current == null || current.getId() != speaker.getId())) {
                routeRequested |= audio.setCommunicationDevice(speaker);
            }
        } else {
            boolean useSpeaker = true;
            for (AudioDeviceInfo device : audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS)) {
                if (isExternal(device)) {
                    useSpeaker = false;
                    break;
                }
            }
            audio.setSpeakerphoneOn(useSpeaker);
        }
    }

    private boolean isExternal(AudioDeviceInfo device) {
        int type = device.getType();
        if (Build.VERSION.SDK_INT >= 31 && (type == AudioDeviceInfo.TYPE_BLE_HEADSET
                || type == AudioDeviceInfo.TYPE_BLE_SPEAKER)) return true;
        if (Build.VERSION.SDK_INT >= 28 && type == AudioDeviceInfo.TYPE_HEARING_AID) return true;
        return type == AudioDeviceInfo.TYPE_WIRED_HEADSET || type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES
                || type == AudioDeviceInfo.TYPE_USB_HEADSET || type == AudioDeviceInfo.TYPE_USB_DEVICE
                || type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO || type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP;
    }

    @SuppressWarnings("deprecation")
    void close() {
        closed = true;
        if (Build.VERSION.SDK_INT >= 31 && modeListener != null) {
            audio.removeOnModeChangedListener(modeListener);
        }
        if (Build.VERSION.SDK_INT >= 26 && focusRequest != null) audio.abandonAudioFocusRequest(focusRequest);
        else audio.abandonAudioFocus(focusListener);
        audio.unregisterAudioDeviceCallback(this);
        if (Build.VERSION.SDK_INT >= 31) {
            if (routeRequested) audio.clearCommunicationDevice();
        } else {
            audio.setSpeakerphoneOn(previousSpeakerphone);
        }
        audio.setMode(AudioManager.MODE_NORMAL);
    }
}
