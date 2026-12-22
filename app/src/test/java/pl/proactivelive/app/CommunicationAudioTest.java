package pl.proactivelive.app;

import android.media.AudioManager;

import org.junit.Test;

import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

public class CommunicationAudioTest {
    @Test
    public void wykrywaTrybyPolaczeniaTelefonicznego() {
        assertTrue(CommunicationAudio.isPhoneMode(AudioManager.MODE_RINGTONE));
        assertTrue(CommunicationAudio.isPhoneMode(AudioManager.MODE_IN_CALL));
    }

    @Test
    public void nieMyliTrybuAplikacjiZPolaczeniemTelefonicznym() {
        assertFalse(CommunicationAudio.isPhoneMode(AudioManager.MODE_NORMAL));
        assertFalse(CommunicationAudio.isPhoneMode(AudioManager.MODE_IN_COMMUNICATION));
    }
}
