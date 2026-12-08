package pl.proactivelive.app;

import android.content.ContentResolver;
import android.content.ContentValues;
import android.content.Context;
import android.media.MediaScannerConnection;
import android.net.Uri;
import android.os.Build;
import android.os.Environment;
import android.provider.MediaStore;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.time.Instant;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.util.Locale;
import java.util.UUID;

final class CallPhoto {
    static final String LOCATION = "Pictures/Proactiview";
    private static final String MIME_TYPE = "image/jpeg";
    private static final DateTimeFormatter FILE_TIME = DateTimeFormatter.ofPattern("uuuuMMdd-HHmmss", Locale.ROOT)
            .withZone(ZoneOffset.UTC);

    record Result(String fileName, String error) {
        static Result failed(String error) { return new Result(null, error); }
    }

    private CallPhoto() {}

    static Result save(Context context, byte[] jpeg) {
        String fileName = "Proactiview-" + FILE_TIME.format(Instant.now()) + "-"
                + UUID.randomUUID().toString().substring(0, 8) + ".jpg";
        try {
            if (Build.VERSION.SDK_INT >= 29) saveToMediaStore(context.getContentResolver(), fileName, jpeg);
            else saveLegacy(context, fileName, jpeg);
            return new Result(fileName, null);
        } catch (IOException | RuntimeException error) {
            return Result.failed("The device could not save the photo in Pictures/Proactiview");
        }
    }

    private static void saveToMediaStore(ContentResolver resolver, String fileName, byte[] jpeg) throws IOException {
        ContentValues values = new ContentValues();
        values.put(MediaStore.Images.Media.DISPLAY_NAME, fileName);
        values.put(MediaStore.Images.Media.MIME_TYPE, MIME_TYPE);
        values.put(MediaStore.Images.Media.RELATIVE_PATH, LOCATION);
        values.put(MediaStore.Images.Media.IS_PENDING, 1);
        Uri file = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values);
        if (file == null) throw new IOException("Photo destination unavailable");
        boolean saved = false;
        try {
            try (OutputStream output = resolver.openOutputStream(file)) {
                if (output == null) throw new IOException("Photo output unavailable");
                output.write(jpeg);
            }
            values.clear();
            values.put(MediaStore.Images.Media.IS_PENDING, 0);
            saved = resolver.update(file, values, null, null) == 1;
            if (!saved) throw new IOException("Could not publish photo");
        } finally {
            if (!saved) resolver.delete(file, null, null);
        }
    }

    @SuppressWarnings("deprecation")
    private static void saveLegacy(Context context, String fileName, byte[] jpeg) throws IOException {
        File directory = new File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES),
                "Proactiview");
        if (!directory.mkdirs() && !directory.isDirectory()) throw new IOException("Photo folder unavailable");
        File file = new File(directory, fileName);
        File temp = File.createTempFile("Proactiview-", ".tmp", directory);
        try {
            try (FileOutputStream output = new FileOutputStream(temp)) {
                output.write(jpeg);
            }
            if (!temp.renameTo(file)) throw new IOException("Could not publish photo");
        } finally {
            if (temp.exists()) temp.delete();
        }
        MediaScannerConnection.scanFile(context, new String[]{file.getPath()}, new String[]{MIME_TYPE}, null);
    }
}
