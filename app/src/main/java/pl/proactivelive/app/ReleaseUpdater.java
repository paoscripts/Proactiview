package pl.proactivelive.app;

import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;

import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.security.DigestInputStream;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.time.Instant;
import java.time.format.DateTimeParseException;
import java.util.concurrent.Executors;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.TimeUnit;
import java.util.function.Consumer;
import java.util.regex.Pattern;

import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.Response;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

final class ReleaseUpdater {
    static final String APK_MIME = "application/vnd.android.package-archive";
    static final String ASSET_NAME = "Proactiview-Android.apk";
    private static final String REPOSITORY = "paoscripts/Proactiview";
    private static final String RELEASES = "https://api.github.com/repos/" + REPOSITORY + "/releases";
    private static final long MAX_BYTES = 128L * 1024 * 1024;
    private static final Pattern VERSION = Pattern.compile("[0-9]{1,6}(\\.[0-9]{1,6}){1,2}");
    private static final OkHttpClient HTTP = new OkHttpClient.Builder().connectTimeout(15, TimeUnit.SECONDS)
            .followSslRedirects(false).build();
    private static final ExecutorService WORKER = Executors.newSingleThreadExecutor();
    private static final char[] HEX = "0123456789abcdef".toCharArray();

    record Download(String version, String address, long size, String digest) {}

    private ReleaseUpdater() {}

    static void check(Context context, Consumer<Download> ready) {
        Context app = context.getApplicationContext();
        if ((app.getApplicationInfo().flags & ApplicationInfo.FLAG_DEBUGGABLE) == 0) return;
        WORKER.execute(() -> {
            try {
                Download download = latest(app);
                if (download == null) return;
                File target = updateFile(app);
                if (!verified(target, download)) fetch(download, target);
                new Handler(Looper.getMainLooper()).post(() -> ready.accept(download));
            } catch (Exception ignored) {
                // Checking for an update must not delay starting a conversation.
            }
        });
    }

    @SuppressWarnings("deprecation")
    private static Download latest(Context app) throws Exception {
        String current = app.getPackageManager().getPackageInfo(app.getPackageName(), 0).versionName;
        JSONObject release = releaseMetadata("/latest");
        if (release == null) return null;
        String version = versionFromTag(release, current);
        if (version == null) return null;
        Instant installedPublished = null;
        if (!version.equals(current) && compareVersions(version, current) == 0) {
            installedPublished = publishedAt(releaseMetadata("/tags/v" + current));
        }
        return readRelease(release, current, installedPublished);
    }

    private static JSONObject releaseMetadata(String path) throws IOException, JSONException {
        Request request = new Request.Builder().url(RELEASES + path)
                .header("User-Agent", "Proactiview-Updater").header("Accept", "application/vnd.github+json").build();
        try (Response response = HTTP.newCall(request).execute()) {
            if (!response.isSuccessful() || response.body() == null) return null;
            return new JSONObject(response.body().string());
        }
    }

    static Download readRelease(JSONObject release, String current) throws JSONException {
        return readRelease(release, current, null);
    }

    static Download readRelease(JSONObject release, String current, Instant installedPublished) throws JSONException {
        String version = versionFromTag(release, current);
        if (version == null || version.equals(current)) return null;
        int order = compareVersions(version, current);
        Instant latestPublished = publishedAt(release);
        if (order < 0 || (order == 0 && (installedPublished == null || latestPublished == null
                || !latestPublished.isAfter(installedPublished)))) return null;
        JSONArray assets = release.getJSONArray("assets");
        for (int i = 0; i < assets.length(); i++) {
            JSONObject asset = assets.getJSONObject(i);
            if (!ASSET_NAME.equals(asset.optString("name"))) continue;
            String url = "https://github.com/" + REPOSITORY + "/releases/download/v" + version + "/" + ASSET_NAME;
            long size = asset.optLong("size");
            String digest = asset.optString("digest");
            if (size <= 0 || size > MAX_BYTES || !digest.matches("sha256:[0-9a-fA-F]{64}")
                    || !url.equals(asset.optString("browser_download_url"))) return null;
            return new Download(version, url, size, digest.substring(7));
        }
        return null;
    }

    private static String versionFromTag(JSONObject release, String current) {
        if (release.optBoolean("draft") || release.optBoolean("prerelease") || current == null
                || !VERSION.matcher(current).matches()) return null;
        String tag = release.optString("tag_name");
        return tag.startsWith("v") && VERSION.matcher(tag.substring(1)).matches() ? tag.substring(1) : null;
    }

    private static Instant publishedAt(JSONObject release) {
        if (release == null) return null;
        try { return Instant.parse(release.optString("published_at")); }
        catch (DateTimeParseException error) { return null; }
    }

    private static int compareVersions(String first, String second) {
        String[] left = first.split("\\."), right = second.split("\\.");
        for (int i = 0; i < 3; i++) {
            int order = Integer.compare(i < left.length ? Integer.parseInt(left[i]) : 0,
                    i < right.length ? Integer.parseInt(right[i]) : 0);
            if (order != 0) return order;
        }
        return 0;
    }

    static File updateFile(Context context) {
        return new File(new File(context.getCacheDir(), "updates"), ASSET_NAME);
    }

    static Uri updateUri(Context context) {
        return new Uri.Builder().scheme("content").authority(context.getPackageName() + ".updates")
                .appendPath(ASSET_NAME).build();
    }

    static boolean verified(File file, Download download) throws IOException, NoSuchAlgorithmException {
        if (!file.isFile() || file.length() != download.size()) return false;
        MessageDigest sha256 = MessageDigest.getInstance("SHA-256");
        try (InputStream input = new DigestInputStream(Files.newInputStream(file.toPath()), sha256)) {
            byte[] buffer = new byte[64 * 1024];
            while (input.read(buffer) != -1) { }
        }
        StringBuilder digest = new StringBuilder(64);
        for (byte value : sha256.digest()) digest.append(HEX[(value & 0xff) >>> 4]).append(HEX[value & 0x0f]);
        return download.digest().equalsIgnoreCase(digest.toString());
    }

    private static void fetch(Download download, File target) throws IOException, NoSuchAlgorithmException {
        File directory = target.getParentFile();
        if (!directory.mkdirs() && !directory.isDirectory()) throw new IOException("Update folder unavailable");
        File temporary = File.createTempFile("update-", ".part", directory);
        try {
            var call = HTTP.newCall(new Request.Builder().url(download.address()).header("User-Agent", "Proactiview-Updater").build());
            call.timeout().timeout(5, TimeUnit.MINUTES);
            try (Response response = call.execute()) {
                if (!response.isSuccessful() || response.body() == null || !response.request().url().isHttps()) {
                    throw new IOException("Update download failed");
                }
                try (InputStream source = response.body().byteStream(); OutputStream output = Files.newOutputStream(temporary.toPath())) {
                    byte[] buffer = new byte[64 * 1024];
                    long remaining = download.size();
                    int count;
                    while ((count = source.read(buffer)) != -1) {
                        if (count > remaining) throw new IOException("Unexpected update size");
                        output.write(buffer, 0, count);
                        remaining -= count;
                    }
                }
            }
            if (!verified(temporary, download)) throw new IOException("Update checksum mismatch");
            Files.move(temporary.toPath(), target.toPath(), StandardCopyOption.REPLACE_EXISTING);
        } finally {
            Files.deleteIfExists(temporary.toPath());
        }
    }
}
