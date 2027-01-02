package pl.proactivelive.app;

import android.Manifest;
import android.annotation.SuppressLint;
import android.content.Context;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import android.webkit.JavascriptInterface;
import android.webkit.PermissionRequest;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebView;
import android.webkit.WebViewClient;

import org.json.JSONException;
import org.json.JSONObject;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.TimeUnit;
import okhttp3.Call;
import okhttp3.Callback;
import okhttp3.MediaType;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.RequestBody;
import okhttp3.Response;

// WebView obsługuje wyłącznie media; klucz i negocjacja HTTP pozostają natywne.
final class DuplexRtc {
    interface Listener {
        void connected();
        void microphoneReady();
        void replyMuted();
        void event(JSONObject event) throws JSONException;
        void failed(int status, String code);
    }
    private static final String PAGE = "https://proactiview.invalid/duplex.html";
    private static final String ORIGIN = "https://proactiview.invalid";
    private static final String API = "https://generativelanguage.googleapis.com/v1beta/interactions";
    private static final MediaType JSON = MediaType.get("application/json");
    private static final OkHttpClient HTTP = new OkHttpClient.Builder().followRedirects(false)
            .followSslRedirects(false).callTimeout(20, TimeUnit.SECONDS).build();
    private final Context context;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final Listener listener;
    private final String creation;
    private final Runnable timeout = () -> fail(R.string.call_timeout, "");
    private WebView web;
    private Call request;
    private String key, interaction;
    private boolean closed, ready, negotiating, enabled, paused;

    DuplexRtc(Context context, JSONObject creation, Listener listener) {
        this.context = context;
        this.creation = creation.toString();
        this.listener = listener;
    }

    @SuppressLint("SetJavaScriptEnabled")
    void start(String apiKey) {
        if (closed) return;
        key = apiKey;
        try {
            web = new WebView(context);
            web.getSettings().setJavaScriptEnabled(true);
            web.getSettings().setMediaPlaybackRequiresUserGesture(false);
            web.getSettings().setAllowFileAccess(false);
            web.getSettings().setAllowContentAccess(false);
            web.addJavascriptInterface(new Bridge(), "DuplexMedia");
            web.setWebChromeClient(new WebChromeClient() {
                @Override public void onPermissionRequest(PermissionRequest permission) {
                    main.post(() -> {
                        String[] resources = permission.getResources();
                        if (!closed && enabled && !paused && isMediaOrigin(permission.getOrigin().toString())
                                && resources.length == 1 && PermissionRequest.RESOURCE_AUDIO_CAPTURE.equals(resources[0])
                                && context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
                            permission.grant(new String[]{PermissionRequest.RESOURCE_AUDIO_CAPTURE});
                        } else permission.deny();
                    });
                }
            });
            web.setWebViewClient(new WebViewClient() {
                @Override public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                    return true;
                }
                @Override public WebResourceResponse shouldInterceptRequest(WebView view, WebResourceRequest request) {
                    if (request.isForMainFrame() && "GET".equals(request.getMethod()) && PAGE.equals(request.getUrl().toString())) {
                        try { return new WebResourceResponse("text/html", "UTF-8", mediaPage()); }
                        catch (IOException ignored) { main.post(() -> fail(R.string.call_closed, "")); }
                    }
                    return new WebResourceResponse("text/plain", "UTF-8", new ByteArrayInputStream(new byte[0]));
                }
                @Override public boolean onRenderProcessGone(WebView view, android.webkit.RenderProcessGoneDetail detail) {
                    fail(R.string.call_closed, "");
                    return true;
                }
            });
            web.loadUrl(PAGE);
            armTimeout();
        } catch (RuntimeException error) { fail(R.string.call_closed, ""); }
    }

    private InputStream mediaPage() throws IOException {
        String html = readAsset("DuplexMedia.html");
        String script = readAsset("ReplyPause.js");
        return new ByteArrayInputStream(html.replace("<script>", "<script>\n" + script + "\n")
                .getBytes(StandardCharsets.UTF_8));
    }

    private String readAsset(String name) throws IOException {
        try (InputStream input = context.getAssets().open(name); ByteArrayOutputStream output = new ByteArrayOutputStream()) {
            byte[] buffer = new byte[4096];
            for (int n; (n = input.read(buffer)) != -1;) output.write(buffer, 0, n);
            return new String(output.toByteArray(), StandardCharsets.UTF_8);
        }
    }

    static boolean isMediaOrigin(String value) {
        try {
            java.net.URI actual = java.net.URI.create(value);
            java.net.URI expected = java.net.URI.create(ORIGIN);
            return expected.getScheme().equals(actual.getScheme()) && expected.getHost().equals(actual.getHost())
                    && (actual.getPort() == -1 || actual.getPort() == 443) && actual.getRawUserInfo() == null
                    && actual.getRawQuery() == null && actual.getRawFragment() == null
                    && ("".equals(actual.getRawPath()) || "/".equals(actual.getRawPath()));
        } catch (IllegalArgumentException ignored) { return false; }
    }

    private void armTimeout() { main.removeCallbacks(timeout); main.postDelayed(timeout, 45000); }
    private final class Bridge {
        @JavascriptInterface public void post(String message) {
            main.post(() -> {
                if (closed) return;
                try { receive(new JSONObject(message)); }
                catch (JSONException | IllegalArgumentException error) { fail(R.string.call_api_error, ""); }
            });
        }
    }
    private void receive(JSONObject message) throws JSONException {
        switch (message.getString("kind")) {
            case "loaded" -> post(OpenAiLive.object("kind", "open"));
            case "offer" -> {
                if (negotiating) { fail(R.string.call_api_error, ""); return; }
                negotiating = true;
                String offer = message.getString("sdp");
                if (interaction == null) request(API, creation, "id", id -> {
                    if (id.equals(".") || id.equals("..")) { fail(R.string.call_api_error, ""); return; }
                    interaction = id;
                    exchange(offer);
                });
                else exchange(offer);
            }
            case "ready" -> {
                if (ready) return;
                ready = true;
                negotiating = false;
                main.removeCallbacks(timeout);
                syncAudio();
                listener.connected();
            }
            case "mic-ready" -> { if (ready && enabled && !paused) listener.microphoneReady(); }
            case "reply-muted" -> listener.replyMuted();
            case "event" -> listener.event(message.getJSONObject("event"));
            case "failure" -> fail(R.string.call_closed, "");
        }
    }
    private interface Result { void accept(String value); }
    private void exchange(String offer) {
        request(API + "/" + Uri.encode(interaction, "") + ":webrtc",
                OpenAiLive.object("offer_sdp", offer).toString(), "answer_sdp",
                answer -> post(OpenAiLive.object("kind", "answer", "sdp", answer)));
    }
    private void request(String url, String body, String field, Result result) {
        Request req = new Request.Builder().url(url).header("x-goog-api-key", key)
                .post(RequestBody.create(body, JSON)).build();
        Call call = HTTP.newCall(req);
        request = call;
        call.enqueue(new Callback() {
            @Override public void onFailure(Call c, IOException error) {
                main.post(() -> { if (!closed && request == c) fail(R.string.call_network_error, ""); });
            }
            @Override public void onResponse(Call c, Response response) {
                try (response) {
                    if (!response.isSuccessful()) {
                        int code = response.code();
                        main.post(() -> { if (!closed && request == c) fail(code == 429 || code == 402
                                ? R.string.call_quota_error : code >= 400 && code < 500
                                ? R.string.call_api_error : R.string.call_network_error, "HTTP " + code); });
                        return;
                    }
                    String value = new JSONObject(response.body().string()).getString(field);
                    if (value.isEmpty()) throw new JSONException("Pusta odpowiedź");
                    main.post(() -> { if (!closed && request == c) { request = null; result.accept(value); } });
                } catch (IOException | JSONException | RuntimeException error) {
                    main.post(() -> { if (!closed && request == c) fail(R.string.call_api_error, ""); });
                }
            }
        });
    }
    void reconnect() {
        if (closed || !ready) return;
        ready = false;
        negotiating = false;
        armTimeout();
        post(OpenAiLive.object("kind", "reconnect"));
    }
    void setMic(boolean value) { enabled = value; syncAudio(); }
    void setPaused(boolean value) { paused = value; syncAudio(); }
    void pauseAfterReply(boolean value) { post(OpenAiLive.object("kind", "reply-pause", "paused", value)); }
    private void syncAudio() { post(OpenAiLive.object("kind", "audio", "enabled", enabled, "paused", paused)); }
    void frame(String data) { if (ready) post(OpenAiLive.object("kind", "frame", "data", data)); }
    void stopVideo() { post(OpenAiLive.object("kind", "stopVideo")); }
    boolean send(JSONObject data) {
        if (!ready || closed) return false;
        post(OpenAiLive.object("kind", "send", "data", data.toString()));
        return true;
    }
    private void post(JSONObject command) {
        if (web != null) web.evaluateJavascript("void window.receiveDuplex(" + command + ")", null);
    }
    private void fail(int status, String code) {
        if (closed) return;
        close();
        listener.failed(status, code);
    }
    void close() {
        if (closed) return;
        closed = true;
        ready = false;
        key = null;
        main.removeCallbacks(timeout);
        if (request != null) { request.cancel(); request = null; }
        WebView view = web;
        if (view == null) return;
        post(OpenAiLive.object("kind", "close"));
        web = null;
        main.postDelayed(() -> { view.stopLoading(); view.removeJavascriptInterface("DuplexMedia"); view.destroy(); }, 500);
    }
}
