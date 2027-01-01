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
import java.util.HashSet;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;

record PortableBackup(String apiKey, String voice, boolean echoProtection, String language,
        String windowsCameraId, Map<String, String> prompts, List<SavedConversation> conversations,
        Boolean friendlyCaptureNames, Boolean captureNameDateTime, Boolean allowGoogleSearch,
        String openAiApiKey, String liveProvider, String openAiVoice, Boolean allowOpenAiSearch,
        CallShortcuts callShortcutsMobile, String openAiSystemInstruction, List<String> modelOrder,
        Boolean duplexUseGemini, String duplexApiKey, String duplexSystemInstruction, Boolean allowDuplexSearch, String duplexVoice,
        Boolean saveHistory, Boolean liveUseGemini, String liveApiKey, String liveSystemInstruction,
        Boolean allowLiveSearch, String liveVoice) {
    record CallShortcuts(String firstAction, String secondAction, String firstMessage, String secondMessage) {}

    PortableBackup(String apiKey, String voice, boolean echoProtection, String language,
            String windowsCameraId, Map<String, String> prompts, List<SavedConversation> conversations,
            Boolean friendlyCaptureNames, Boolean captureNameDateTime, Boolean allowGoogleSearch) {
        this(apiKey, voice, echoProtection, language, windowsCameraId, prompts, conversations,
                friendlyCaptureNames, captureNameDateTime, allowGoogleSearch, null, null, null, null, null, null, null,
                null, null, null, null, null, null, null, null, null, null, null);
    }
    private static final String FORMAT = "Proactiview";
    private static final int MAX_BYTES = 32 * 1024 * 1024;
    private static final Set<String> LANGUAGES = Set.of(
            "af", "ak", "am", "ar", "as", "az", "be", "bg", "bn", "bs", "ca", "ceb", "cs", "cy", "da", "de",
            "el", "en", "es", "et", "eu", "fa", "fi", "fil", "fo", "fr", "fy", "ga", "gl", "gu", "ha", "he",
            "hi", "hr", "hu", "hy", "id", "is", "it", "ja", "ka", "kk", "km", "kn", "ko", "ku", "lt", "lv",
            "mi", "mk", "ml", "mn", "mr", "ms", "mt", "my", "nb", "ne", "nl", "om", "or", "pa", "pl", "ps",
            "pt", "pt-PT", "qu", "rm", "ro", "ru", "rw", "sd", "si", "sk", "sl", "so", "sq", "sr", "st",
            "sv", "sw", "ta", "te", "tg", "th", "tk", "tn", "tr", "uk", "ur", "uz", "vi", "wo", "yo",
            "zh-Hans", "zh-Hant");

    record SavedConversation(String id, long updatedAt, String name, boolean favorite,
            List<HistoryStore.Entry> transcript) {}

    void write(OutputStream output) throws IOException, JSONException {
        JSONObject settings = new JSONObject()
                .put("voice", voice).put("echoProtection", echoProtection)
                .put("language", language).put("windowsCameraId", windowsCameraId)
                .put("prompts", new JSONObject(prompts));
        if (apiKey != null) settings.put("apiKey", apiKey);
        if (openAiApiKey != null) settings.put("openAiApiKey", openAiApiKey);
        if (liveProvider != null) settings.put("liveProvider", liveProvider);
        if (openAiVoice != null) settings.put("openAiVoice", openAiVoice);
        if (allowOpenAiSearch != null) settings.put("allowOpenAiSearch", allowOpenAiSearch);
        if (modelOrder != null) settings.put("modelOrder", new JSONArray(modelOrder));
        if (duplexUseGemini != null) settings.put("duplexUseGemini", duplexUseGemini);
        if (duplexApiKey != null) settings.put("duplexApiKey", duplexApiKey);
        if (duplexSystemInstruction != null) settings.put("duplexSystemInstruction", duplexSystemInstruction);
        if (duplexVoice != null) settings.put("duplexVoice", duplexVoice);
        if (allowDuplexSearch != null) settings.put("allowDuplexSearch", allowDuplexSearch);
        if (saveHistory != null) settings.put("saveHistory", saveHistory);
        if (liveUseGemini != null) settings.put("liveUseGemini", liveUseGemini);
        if (liveApiKey != null) settings.put("liveApiKey", liveApiKey);
        if (liveSystemInstruction != null) settings.put("liveSystemInstruction", liveSystemInstruction);
        if (liveVoice != null) settings.put("liveVoice", liveVoice);
        if (allowLiveSearch != null) settings.put("allowLiveSearch", allowLiveSearch);
        if (openAiSystemInstruction != null) settings.put("openAiSystemInstruction", openAiSystemInstruction);
        if (friendlyCaptureNames != null) settings.put("friendlyCaptureNames", friendlyCaptureNames);
        if (captureNameDateTime != null) settings.put("captureNameDateTime", captureNameDateTime);
        if (allowGoogleSearch != null) settings.put("allowGoogleSearch", allowGoogleSearch);
        if (callShortcutsMobile != null) settings.put("callShortcutsMobile", new JSONObject()
                .put("firstAction", callShortcutsMobile.firstAction())
                .put("secondAction", callShortcutsMobile.secondAction())
                .put("firstMessage", callShortcutsMobile.firstMessage())
                .put("secondMessage", callShortcutsMobile.secondMessage()));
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
        String language = string(settings, "language");
        if (!supportsLanguage(language)) throw new JSONException("Invalid language");
        JSONObject savedPrompts = settings.getJSONObject("prompts");
        Map<String, String> prompts = new LinkedHashMap<>();
        for (Iterator<String> names = savedPrompts.keys(); names.hasNext();) {
            String name = names.next();
            String normalized = languageResource(name);
            if (!LANGUAGES.contains(normalized)) throw new JSONException("Invalid prompt language");
            String prompt = string(savedPrompts, name);
            if (name.equals(normalized)) prompts.put(normalized, prompt);
            else prompts.putIfAbsent(normalized, prompt);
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
        return new PortableBackup(settings.has("apiKey") ? string(settings, "apiKey") : null, string(settings, "voice"),
                bool(settings, "echoProtection"), language, string(settings, "windowsCameraId"), prompts, conversations,
                settings.has("friendlyCaptureNames") ? bool(settings, "friendlyCaptureNames") : null,
                settings.has("captureNameDateTime") ? bool(settings, "captureNameDateTime") : null,
                settings.has("allowGoogleSearch") ? bool(settings, "allowGoogleSearch") : null,
                settings.has("openAiApiKey") ? string(settings, "openAiApiKey") : null,
                settings.has("liveProvider") ? string(settings, "liveProvider") : null,
                settings.has("openAiVoice") ? string(settings, "openAiVoice") : null,
                settings.has("allowOpenAiSearch") ? bool(settings, "allowOpenAiSearch") : null,
                readCallShortcuts(settings.optJSONObject("callShortcutsMobile")),
                settings.has("openAiSystemInstruction") ? string(settings, "openAiSystemInstruction") : null,
                readOrder(settings.optJSONArray("modelOrder")),
                settings.has("duplexUseGemini") ? bool(settings, "duplexUseGemini") : null,
                settings.has("duplexApiKey") ? string(settings, "duplexApiKey") : null,
                settings.has("duplexSystemInstruction") ? string(settings, "duplexSystemInstruction") : null,
                settings.has("allowDuplexSearch") ? bool(settings, "allowDuplexSearch") : null,
                settings.has("duplexVoice") ? string(settings, "duplexVoice") : null,
                settings.has("saveHistory") ? bool(settings, "saveHistory") : null,
                settings.has("liveUseGemini") ? bool(settings, "liveUseGemini") : null,
                settings.has("liveApiKey") ? string(settings, "liveApiKey") : null,
                settings.has("liveSystemInstruction") ? string(settings, "liveSystemInstruction") : null,
                settings.has("allowLiveSearch") ? bool(settings, "allowLiveSearch") : null,
                settings.has("liveVoice") ? string(settings, "liveVoice") : null);
    }

    private static List<String> readOrder(JSONArray array) throws JSONException {
        if (array == null) return null;
        List<String> result = new ArrayList<>();
        for (int i = 0; i < array.length(); i++) {
            String id = array.getString(i);
            if (List.of("gemini", "openai", "duplex", "live").contains(id) && !result.contains(id)) result.add(id);
        }
        return result;
    }

    private static CallShortcuts readCallShortcuts(JSONObject settings) throws JSONException {
        if (settings == null) return null;
        String firstAction = string(settings, "firstAction"), secondAction = string(settings, "secondAction");
        String firstMessage = string(settings, "firstMessage"), secondMessage = string(settings, "secondMessage");
        if (firstMessage.length() > 4000 || secondMessage.length() > 4000)
            throw new JSONException("Invalid shortcut message");
        return new CallShortcuts(firstAction, secondAction, firstMessage, secondMessage);
    }

    static boolean supportsLanguage(String language) {
        return language.isEmpty() || LANGUAGES.contains(languageResource(language));
    }

    private static String languageResource(String language) {
        return switch (language) {
            case "pt-BR" -> "pt";
            case "no" -> "nb";
            case "in" -> "id";
            case "iw" -> "he";
            case "en-US", "en-GB", "en-AU", "en-IN", "en-NG", "en-SG" -> "en";
            default -> language;
        };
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
