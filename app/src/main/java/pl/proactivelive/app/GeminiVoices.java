package pl.proactivelive.app;

import android.util.Base64;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.text.Collator;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.TimeUnit;

import okhttp3.Call;
import okhttp3.HttpUrl;
import okhttp3.MediaType;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.RequestBody;
import okhttp3.Response;
import okhttp3.ResponseBody;

final class GeminiVoices {
    private static final String API = "https://generativelanguage.googleapis.com/v1beta/";
    private static final OkHttpClient HTTP = new OkHttpClient.Builder()
            .followRedirects(false)
            .followSslRedirects(false)
            .callTimeout(20, TimeUnit.SECONDS)
            .build();

    record Voice(String id, String label) {}

    static List<Voice> list(String key, Locale locale, VoiceCache cache) throws IOException, JSONException {
        String identity = "catalog:prebuilt:" + locale.toLanguageTag();
        byte[] cached = cache.read(identity);
        if (cached != null) {
            try {
                JSONArray data = new JSONArray(new String(cached, StandardCharsets.UTF_8));
                List<Voice> voices = new ArrayList<>();
                for (int i = 0; i < data.length(); i++) {
                    JSONObject voice = data.getJSONObject(i);
                    String id = voice.getString("id");
                    if (id.isEmpty() || !validVoiceId(id)) throw new JSONException("Invalid voice");
                    voices.add(new Voice(id, voice.getString("label")));
                }
                if (!voices.isEmpty()) return voices;
            } catch (JSONException ignored) { }
        }
        if (key.isEmpty()) return List.of();

        HttpUrl catalog = HttpUrl.get(API + "voices").newBuilder()
                .addQueryParameter("type", "prebuilt")
                .addQueryParameter("page_size", "1000")
                .build();
        Map<String, Voice> matches = new LinkedHashMap<>();
        Set<String> seenTokens = new HashSet<>();
        String token = "";
        do {
            if (Thread.currentThread().isInterrupted()) throw new IOException("Voice listing cancelled");
            HttpUrl url = token.isEmpty() ? catalog : catalog.newBuilder()
                    .addQueryParameter("page_token", token).build();
            Request request = new Request.Builder().url(url).header("x-goog-api-key", key).build();
            try (Response response = HTTP.newCall(request).execute()) {
                token = readPage(responseJson(response), locale, matches);
            }
            if (!token.isEmpty() && !seenTokens.add(token)) throw new IOException("Repeated voice page token");
        } while (!token.isEmpty());

        Collator order = Collator.getInstance(locale);
        List<Voice> voices = new ArrayList<>(matches.values());
        voices.sort((left, right) -> order.compare(left.label(), right.label()));
        if (!voices.isEmpty()) {
            JSONArray data = new JSONArray();
            for (Voice voice : voices) {
                data.put(new JSONObject().put("id", voice.id()).put("label", voice.label()));
            }
            cache.write(identity, data.toString().getBytes(StandardCharsets.UTF_8));
        }
        return voices;
    }

    static String readPage(JSONObject page, Locale locale, Map<String, Voice> matches) {
        JSONArray voices = page.optJSONArray("voices");
        // The API's filter matches an exact BCP-47 tag. Compare primary languages to include every region.
        for (int i = 0; voices != null && i < voices.length(); i++) {
            JSONObject voice = voices.optJSONObject(i);
            if (voice == null || !"prebuilt".equalsIgnoreCase(text(voice, "type", "type"))) continue;
            String id = text(voice, "id", "id");
            if (id.isEmpty() || !validVoiceId(id)) continue;
            String tag = text(voice, "language_code", "languageCode");
            if (!locale.getLanguage().equals(Locale.forLanguageTag(tag).getLanguage()) || tag.isEmpty()) continue;
            String name = text(voice, "display_name", "displayName");
            matches.putIfAbsent(id, new Voice(id, name.isEmpty() ? id : name));
        }
        return text(page, "next_page_token", "nextPageToken");
    }

    static boolean validVoiceId(String id) {
        return id.length() <= 256 && id.equals(id.trim()) && id.chars().noneMatch(Character::isISOControl);
    }

    static Call sample(String key, String voice, String sampleText) throws JSONException {
        JSONObject content = new JSONObject().put("type", "text").put("text", sampleText);
        JSONObject input = new JSONObject().put("type", "user_input").put("content", new JSONArray().put(content));
        JSONArray speakers = new JSONArray().put(new JSONObject().put("voice", voice));
        JSONObject body = new JSONObject()
                .put("model", "gemini-3.8-flash-lite-tts")
                .put("input", new JSONArray().put(input))
                .put("response_format", new JSONObject().put("type", "audio"))
                .put("generation_config", new JSONObject().put("speech_config", speakers));
        Request request = new Request.Builder().url(API + "interactions")
                .header("x-goog-api-key", key)
                .post(RequestBody.create(body.toString(), MediaType.get("application/json")))
                .build();
        return HTTP.newCall(request);
    }

    static byte[] readSample(Response response) throws IOException, JSONException {
        JSONArray steps = responseJson(response).getJSONArray("steps");
        for (int i = steps.length() - 1; i >= 0; i--) {
            JSONObject step = steps.optJSONObject(i);
            if (step == null || !"model_output".equals(step.optString("type"))) continue;
            JSONArray content = step.optJSONArray("content");
            for (int j = content == null ? -1 : content.length() - 1; j >= 0; j--) {
                JSONObject part = content.optJSONObject(j);
                if (part != null && "audio".equals(part.optString("type"))) {
                    String data = part.optString("data");
                    if (!data.isEmpty()) return Base64.decode(data, Base64.DEFAULT);
                }
            }
        }
        throw new IOException("The sample response contained no audio");
    }

    private static JSONObject responseJson(Response response) throws IOException, JSONException {
        ResponseBody body = response.body();
        if (!response.isSuccessful() || body == null) throw new IOException("Gemini HTTP " + response.code());
        return new JSONObject(body.string());
    }

    private static String text(JSONObject object, String field, String alternative) {
        Object value = object.opt(field);
        if (!(value instanceof String)) value = object.opt(alternative);
        return value instanceof String text ? text : "";
    }
}
