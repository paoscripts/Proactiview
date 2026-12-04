package pl.proactivelive.app;

import android.content.Context;
import android.media.AudioDeviceCallback;
import android.media.AudioDeviceInfo;
import android.media.AudioManager;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;

final class CommunicationAudio extends AudioDeviceCallback {
    private final AudioManager audio;
    private boolean closed;
    private boolean routeRequested;
    private boolean previousSpeakerphone;

    @SuppressWarnings("deprecation")
    CommunicationAudio(Context context) {
        audio = context.getSystemService(AudioManager.class);
        if (Build.VERSION.SDK_INT < 31) previousSpeakerphone = audio.isSpeakerphoneOn();
        audio.setMode(AudioManager.MODE_IN_COMMUNICATION);
        updateRoute();
        audio.registerAudioDeviceCallback(this, new Handler(Looper.getMainLooper()));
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
        audio.unregisterAudioDeviceCallback(this);
        if (Build.VERSION.SDK_INT >= 31) {
            if (routeRequested) audio.clearCommunicationDevice();
        } else {
            audio.setSpeakerphoneOn(previousSpeakerphone);
        }
        audio.setMode(AudioManager.MODE_NORMAL);
    }
}
