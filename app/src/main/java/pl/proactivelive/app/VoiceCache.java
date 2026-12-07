package pl.proactivelive.app;

import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.AtomicMoveNotSupportedException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.concurrent.TimeUnit;

final class VoiceCache {
    private static final long RETENTION_MS = TimeUnit.DAYS.toMillis(7);
    private static final int MAX_ENTRY_SIZE = 8 * 1024 * 1024;
    private final File directory;

    VoiceCache(File directory) {
        this.directory = directory;
    }

    synchronized byte[] read(String identity) {
        try {
            removeExpired();
            File file = fileFor(identity);
            return file.isFile() && file.length() > 0 && file.length() <= MAX_ENTRY_SIZE
                    ? Files.readAllBytes(file.toPath()) : null;
        } catch (IOException | SecurityException error) {
            return null;
        }
    }

    synchronized void write(String identity, byte[] bytes) {
        if (bytes.length == 0 || bytes.length > MAX_ENTRY_SIZE) return;
        try {
            Files.createDirectories(directory.toPath());
            removeExpired();
            Path file = fileFor(identity).toPath();
            Path temporary = Files.createTempFile(directory.toPath(), "sample-", ".tmp");
            try {
                Files.write(temporary, bytes);
                try {
                    Files.move(temporary, file, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
                } catch (AtomicMoveNotSupportedException ignored) {
                    Files.move(temporary, file, StandardCopyOption.REPLACE_EXISTING);
                }
            } finally {
                Files.deleteIfExists(temporary);
            }
        } catch (IOException | SecurityException ignored) {
            // Samples can still be played when the cache is unavailable.
        }
    }

    private void removeExpired() throws IOException {
        File[] entries = directory.listFiles((parent, name) -> name.endsWith(".cache"));
        if (entries == null) return;
        long cutoff = System.currentTimeMillis() - RETENTION_MS;
        for (File entry : entries) {
            if (entry.isFile() && entry.lastModified() <= cutoff) Files.deleteIfExists(entry.toPath());
        }
    }

    private File fileFor(String identity) {
        try {
            byte[] digest = MessageDigest.getInstance("SHA-256").digest(identity.getBytes(StandardCharsets.UTF_8));
            char[] hex = "0123456789abcdef".toCharArray();
            StringBuilder name = new StringBuilder(digest.length * 2);
            for (byte value : digest) name.append(hex[(value & 255) >>> 4]).append(hex[value & 15]);
            return new File(directory, name + ".cache");
        } catch (NoSuchAlgorithmException error) {
            throw new IllegalStateException(error);
        }
    }
}
