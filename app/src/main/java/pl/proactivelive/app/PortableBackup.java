package pl.proactivelive.app;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashSet;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;

record PortableBackup(String apiKey, String voice, boolean echoProtection, String language,
        String windowsCameraId, Map<String, String> prompts, List<SavedConversation> conversations,
        Double speechSpeed, Boolean waitForCompleteSpeech) {
    private static final String FORMAT = "Proactiview";
    private static final int MAX_BYTES = 32 * 1024 * 1024;
    private static final Set<String> LANGUAGES = new HashSet<>(Arrays.asList(
            "ar", "bn", "de", "en", "es", "fr", "hi", "id", "ja", "pl", "pt", "ru", "ur", "zh-Hans"));

    record SavedConversation(String id, long updatedAt, String name, boolean favorite,
            List<HistoryStore.Entry> transcript) {}

    void write(OutputStream output) throws IOException, JSONException {
        JSONObject settings = new JSONObject()
                .put("apiKey", apiKey).put("voice", voice).put("echoProtection", echoProtection)
                .put("language", language).put("windowsCameraId", windowsCameraId)
                .put("prompts", new JSONObject(prompts));
        if (speechSpeed != null) settings.put("speechSpeed", speechSpeed.doubleValue());
        if (waitForCompleteSpeech != null) settings.put("waitForCompleteSpeech", waitForCompleteSpeech.booleanValue());
        JSONArray items = new JSONArray();
        for (SavedConversation conversation : conversations) {
            JSONArray transcript = new JSONArray();
            for (HistoryStore.Entry line : conversation.transcript()) {
                transcript.put(new JSONObject().put("gemini", line.gemini()).put("text", line.text()));
            }
            items.put(new JSONObject().put("id", conversation.id()).put("updatedAt", conversation.updatedAt())
                    .put("name", conversation.name()).put("favorite", conversation.favorite())
                    .put("transcript", transcript));
        }
        byte[] bytes = new JSONObject().put("format", FORMAT).put("version", 1)
                .put("settings", settings).put("conversations", items).toString().getBytes(StandardCharsets.UTF_8);
        if (bytes.length > MAX_BYTES) throw new IOException("Backup too large");
        output.write(bytes);
    }

    static PortableBackup read(InputStream input) throws IOException, JSONException {
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        byte[] buffer = new byte[8192];
        int count;
        while ((count = input.read(buffer)) != -1) {
            if (count > MAX_BYTES - bytes.size()) throw new IOException("Backup too large");
            bytes.write(buffer, 0, count);
        }
        JSONObject root = new JSONObject(new String(bytes.toByteArray(), StandardCharsets.UTF_8));
        if (!FORMAT.equals(string(root, "format")) || number(root, "version") != 1) {
            throw new JSONException("Unsupported backup version");
        }
        JSONObject settings = root.getJSONObject("settings");
        Double speed = null;
        if (!settings.isNull("speechSpeed")) {
            if (!(settings.get("speechSpeed") instanceof Number value) || !Double.isFinite(value.doubleValue())
                    || value.doubleValue() < 1 || value.doubleValue() > 4) {
                throw new JSONException("Invalid speech speed");
            }
            speed = value.doubleValue();
        }
        Boolean waitForSpeech = settings.isNull("waitForCompleteSpeech") ? null : bool(settings, "waitForCompleteSpeech");
        String language = string(settings, "language");
        if (!supportsLanguage(language)) throw new JSONException("Invalid language");
        JSONObject savedPrompts = settings.getJSONObject("prompts");
        Map<String, String> prompts = new LinkedHashMap<>();
        for (Iterator<String> names = savedPrompts.keys(); names.hasNext();) {
            String name = names.next();
            if (!LANGUAGES.contains(name)) throw new JSONException("Invalid prompt language");
            prompts.put(name, string(savedPrompts, name));
        }
        Set<String> seen = new HashSet<>();
        List<SavedConversation> conversations = new ArrayList<>();
        JSONArray items = root.getJSONArray("conversations");
        for (int i = 0; i < items.length(); i++) {
            JSONObject item = items.getJSONObject(i);
            String rawId = string(item, "id");
            String id = UUID.fromString(rawId).toString();
            if (!id.equalsIgnoreCase(rawId) || id.equals("00000000-0000-0000-0000-000000000000")
                    || !seen.add(id)) throw new JSONException("Invalid conversation ID");
            long updatedAt = number(item, "updatedAt");
            if (updatedAt < -62135596800000L || updatedAt > 253402300799999L) {
                throw new JSONException("Invalid conversation date");
            }
            JSONArray lines = item.getJSONArray("transcript");
            List<HistoryStore.Entry> transcript = new ArrayList<>();
            for (int j = 0; j < lines.length(); j++) {
                JSONObject line = lines.getJSONObject(j);
                transcript.add(new HistoryStore.Entry(j, bool(line, "gemini"), string(line, "text")));
            }
            conversations.add(new SavedConversation(id, updatedAt, string(item, "name"),
                    bool(item, "favorite"), transcript));
        }
        return new PortableBackup(string(settings, "apiKey"), string(settings, "voice"),
                bool(settings, "echoProtection"), language, string(settings, "windowsCameraId"), prompts, conversations,
                speed, waitForSpeech);
    }

    static boolean supportsLanguage(String language) {
        return language.isEmpty() || LANGUAGES.contains(language);
    }

    private static String string(JSONObject object, String name) throws JSONException {
        if (object.get(name) instanceof String value) return value;
        throw new JSONException("Invalid string");
    }

    private static boolean bool(JSONObject object, String name) throws JSONException {
        if (object.get(name) instanceof Boolean value) return value;
        throw new JSONException("Invalid boolean");
    }

    private static long number(JSONObject object, String name) throws JSONException {
        Object value = object.get(name);
        if (value instanceof Integer || value instanceof Long) return ((Number) value).longValue();
        throw new JSONException("Invalid number");
    }
}
