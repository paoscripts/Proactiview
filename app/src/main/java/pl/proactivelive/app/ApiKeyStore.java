package pl.proactivelive.app;

import android.content.Context;
import android.content.SharedPreferences;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.Base64;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.KeyStore;

import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

final class ApiKeyStore {
    private static final String PROVIDER = "AndroidKeyStore";
    private static final String ALIAS = "gemini_api_key";
    private static final String CIPHER = "AES/GCM/NoPadding";
    private static final String VALUE = "ciphertext";
    private static final String IV = "iv";

    private final SharedPreferences preferences;

    ApiKeyStore(Context context) {
        preferences = context.getSharedPreferences("private_settings", Context.MODE_PRIVATE);
    }

    SharedPreferences preferences() {
        return preferences;
    }

    boolean hasKey() {
        return preferences.contains(VALUE);
    }

    String read() throws GeneralSecurityException, IOException {
        if (!hasKey()) return null;
        KeyStore store = loadKeyStore();
        SecretKey key = (SecretKey) store.getKey(ALIAS, null);
        if (key == null) throw new GeneralSecurityException("Key unavailable");
        Cipher cipher = Cipher.getInstance(CIPHER);
        cipher.init(Cipher.DECRYPT_MODE, key, new GCMParameterSpec(128,
                Base64.decode(preferences.getString(IV, ""), Base64.DEFAULT)));
        byte[] plain = cipher.doFinal(
                Base64.decode(preferences.getString(VALUE, ""), Base64.DEFAULT));
        return new String(plain, StandardCharsets.UTF_8);
    }

    void update(SharedPreferences.Editor editor, String value) throws GeneralSecurityException, IOException {
        if (value.isEmpty()) {
            editor.remove(IV).remove(VALUE);
            return;
        }
        KeyStore store = loadKeyStore();
        SecretKey key = (SecretKey) store.getKey(ALIAS, null);
        Cipher cipher = Cipher.getInstance(CIPHER);
        if (key == null) {
            key = generateKey();
        }
        try {
            cipher.init(Cipher.ENCRYPT_MODE, key);
        } catch (java.security.InvalidKeyException error) {
            store.deleteEntry(ALIAS);
            cipher.init(Cipher.ENCRYPT_MODE, generateKey());
        }
        byte[] encrypted = cipher.doFinal(value.getBytes(StandardCharsets.UTF_8));
        editor.putString(IV, Base64.encodeToString(cipher.getIV(), Base64.NO_WRAP))
                .putString(VALUE, Base64.encodeToString(encrypted, Base64.NO_WRAP));
    }

    private KeyStore loadKeyStore() throws GeneralSecurityException, IOException {
        KeyStore store = KeyStore.getInstance(PROVIDER);
        store.load(null);
        return store;
    }

    private SecretKey generateKey() throws GeneralSecurityException {
        KeyGenerator generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, PROVIDER);
        generator.init(new KeyGenParameterSpec.Builder(ALIAS,
                KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build());
        return generator.generateKey();
    }
}
