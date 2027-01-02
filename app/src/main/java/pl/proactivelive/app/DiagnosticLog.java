package pl.proactivelive.app;

import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardOpenOption;
import java.time.Instant;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.time.format.DateTimeParseException;
import java.util.ArrayDeque;
import java.util.Deque;
import java.util.List;
import java.util.Locale;
import java.util.function.Consumer;

/** Dostęp tylko z kolejki zapisu aplikacji. Żadne zdarzenie nie przyjmuje dowolnego tekstu. */
final class DiagnosticLog {
    static final int MAX_BYTES = 1_000_000;
    static final long MAX_AGE_MS = 24 * 60 * 60 * 1000L;
    private static final DateTimeFormatter CLOCK = DateTimeFormatter.ofPattern("HH:mm:ss", Locale.ROOT)
            .withZone(ZoneOffset.UTC);
    private static final DateTimeFormatter PREVIOUS_CLOCK = DateTimeFormatter.ofPattern("HH:mm:ss.SSS", Locale.ROOT)
            .withZone(ZoneOffset.UTC);

    enum Event {
        APP_START, FOREGROUND, BACKGROUND,
        GEMINI_4_LIVE, GEMINI_LIVE_1, GEMINI_LIVE_DUPLEX_1, GPT_LIVE_1_2,
        CONNECTED_MS, FIRST_AUDIO_AFTER_CONNECT_MS, INPUT_TRANSCRIPT_TO_AUDIO_MS, RECONNECTING, SWITCH_MODEL,
        CALL_END, INTERRUPTED, MEDIA_PAUSE, MEDIA_RESUME, PHONE_PAUSE, PHONE_RESUME, TAB_PAUSE, TAB_RESUME,
        MIC_STREAMING, MIC_ERROR, CAMERA_READY, CAMERA_ERROR,
        BACKGROUND_ERROR, AUDIO_ERROR, API_ERROR, TIMEOUT, NETWORK_ERROR, QUOTA_ERROR, CONNECTION_LOST,
        HISTORY_ERROR, KEY_ERROR,
        ECHO_SETTING_ON, ECHO_SETTING_OFF, ECHO_CALL_ON, ECHO_CALL_OFF, ECHO_BYPASS_DUPLEX,
        ECHO_BLOCK_START, ECHO_BLOCK_END, SYSTEM_AEC_ON, SYSTEM_AEC_OFF, SYSTEM_AEC_UNAVAILABLE, SYSTEM_AEC_UNKNOWN,
        MIC_ON, MIC_OFF, CAMERA_ON, CAMERA_OFF, CALL_SEARCH_ON, CALL_SEARCH_OFF,
        GOOGLE_SEARCH_REQUEST, GOOGLE_SEARCH_SOURCES, GOOGLE_SEARCH_VOICE_MISMATCH,
        GOOGLE_SEARCH_TIMEOUT, GOOGLE_SEARCH_ERROR, GOOGLE_SEARCH_CANCELLED,
        DUPLEX_SEARCH_CALL, DUPLEX_SEARCH_RESULT,
        DUPLEX_PLAYBACK_PEAK_MS, DUPLEX_MIC_DURING_REPLY, DUPLEX_MIC_GAP_MS
    }

    // Odrębny stan dla każdego uruchomienia mikrofonu. Nie zapisujemy zdarzenia dla każdej paczki PCM.
    static final class EchoMonitor {
        private final Consumer<Event> record;
        private boolean blocked;

        EchoMonitor(Consumer<Event> record) { this.record = record; }

        void observe(boolean blocked) {
            if (this.blocked == blocked) return;
            this.blocked = blocked;
            record.accept(blocked ? Event.ECHO_BLOCK_START : Event.ECHO_BLOCK_END);
        }
    }

    record Settings(boolean echo, List<String> order, boolean geminiSearch, boolean openAiSearch,
                    boolean shared, boolean duplexSearch, boolean shake, ShakeGesture.Sensitivity sensitivity,
                    boolean linked, boolean friendlyNames, boolean dateTime) {
        private static String yes(boolean value) { return value ? "tak" : "nie"; }

        private String header() {
            StringBuilder models = new StringBuilder();
            for (String id : order) {
                String name = switch (id) {
                    case "gemini" -> "Gemini";
                    case "openai" -> "GPT Live";
                    case "duplex" -> "Duplex";
                    case "live" -> "Gemini Live 1";
                    default -> null;
                };
                if (name == null) continue;
                if (models.length() > 0) models.append(", ");
                models.append(name);
            }
            String motion = !shake ? "wyłączone" : switch (sensitivity) {
                case LOW -> "niska czułość";
                case STANDARD -> "standardowa czułość";
                case HIGH -> "wysoka czułość";
            };
            return "Ustawienia w chwili zgłoszenia\n"
                    + "Dodatkowa ochrona przed echem – " + (echo ? "włączona" : "wyłączona") + "\n"
                    + "Kolejność modeli – " + models + "\n"
                    + "Wyszukiwanie – Gemini " + yes(geminiSearch) + ", GPT Live " + yes(openAiSearch)
                    + ", Duplex " + yes(shared ? geminiSearch : duplexSearch) + (shared ? " (jak Gemini)" : "") + "\n"
                    + "Potrząsanie – " + motion + "\n"
                    + "Wspólna lista działań i menu – " + yes(linked) + "\n"
                    + "Opisowe nazwy zdjęć – " + yes(friendlyNames) + ", data i godzina – " + yes(dateTime) + "\n\n";
        }
    }

    private record Row(long time, String day, String line) {}

    private final File file;
    private final int limit;
    private final Deque<Row> rows = new ArrayDeque<>();
    private int bytes;
    private boolean loaded;

    DiagnosticLog(File file) {
        this(file, MAX_BYTES);
    }

    DiagnosticLog(File file, int limit) {
        this.file = file;
        this.limit = limit;
    }

    private static Row row(long time, Event event, long elapsed) {
        boolean measured = event == Event.CONNECTED_MS || event == Event.FIRST_AUDIO_AFTER_CONNECT_MS
                || event == Event.INPUT_TRANSCRIPT_TO_AUDIO_MS || event == Event.DUPLEX_PLAYBACK_PEAK_MS
                || event == Event.DUPLEX_MIC_GAP_MS;
        String duration = measured ? " " + Math.max(0, Math.min(MAX_AGE_MS, elapsed)) : "";
        Instant at = Instant.ofEpochMilli(time);
        return new Row(time, at.toString().substring(0, 10) + " UTC\n",
                CLOCK.format(at) + " " + event.name() + duration + "\n");
    }

    private void add(Row row) {
        if (rows.isEmpty() || !rows.getLast().day().equals(row.day())) bytes += row.day().length();
        rows.addLast(row);
        bytes += row.line().length();
        while (bytes > limit) removeFirst();
    }

    private void removeFirst() {
        Row old = rows.removeFirst();
        bytes -= old.line().length();
        if (rows.isEmpty() || !old.day().equals(rows.getFirst().day())) bytes -= old.day().length();
    }

    private void read(long now) throws IOException {
        rows.clear();
        bytes = 0;
        if (!file.isFile()) return;
        try (var reader = Files.newBufferedReader(file.toPath(), StandardCharsets.ISO_8859_1)) {
            String date = null;
            for (String line; (line = reader.readLine()) != null;) {
                if (line.endsWith(" UTC")) {
                    date = line.length() == 14 ? line.substring(0, 10) : null;
                    continue;
                }
                String[] parts = line.split(" ", -1);
                if (parts.length != 2 && parts.length != 3) continue;
                try {
                    boolean legacy = parts[0].endsWith("Z");
                    if (!legacy && date == null) continue;
                    long time = Instant.parse(legacy ? parts[0] : date + "T" + parts[0] + "Z").toEpochMilli();
                    if (time <= now - MAX_AGE_MS || time > now || (!rows.isEmpty() && time < rows.getLast().time())) continue;
                    Event code = Event.valueOf(parts[1]);
                    Row safe = row(time, code, parts.length == 3 ? Long.parseLong(parts[2]) : 0);
                    String expected = safe.line();
                    if (legacy || parts[0].length() == 12) {
                        Instant at = Instant.ofEpochMilli(time);
                        String previous = legacy ? at.toString() : PREVIOUS_CLOCK.format(at);
                        expected = previous + expected.substring(expected.indexOf(' '));
                    }
                    if (expected.equals(line + "\n") && (legacy || safe.day().equals(date + " UTC\n"))) add(safe);
                } catch (IllegalArgumentException | DateTimeParseException | ArithmeticException ignored) {
                    // Nie przekazujemy do raportu uszkodzonego lub nieznanego wiersza.
                }
            }
        }
    }

    private byte[] encode(String header) {
        int remaining = limit - header.getBytes(StandardCharsets.UTF_8).length;
        if (remaining < 0) {
            header = "";
            remaining = limit;
        }
        StringBuilder report = new StringBuilder(bytes + header.length()).append(header);
        int pending = bytes;
        String day = null;
        for (Row row : rows) {
            boolean newDay = !row.day().equals(day);
            if (newDay) pending -= row.day().length();
            day = row.day();
            if (pending + row.day().length() <= remaining) {
                if (newDay || report.length() == header.length()) report.append(row.day());
                report.append(row.line());
            }
            pending -= row.line().length();
        }
        return report.toString().getBytes(StandardCharsets.UTF_8);
    }

    private boolean prune(long now) throws IOException {
        if (!loaded || (!rows.isEmpty() && rows.getLast().time() > now)) {
            read(now);
            return true;
        }
        boolean expired = false;
        while (!rows.isEmpty() && rows.getFirst().time() <= now - MAX_AGE_MS) {
            removeFirst();
            expired = true;
        }
        return expired;
    }

    void record(long now, Event code, long elapsed) {
        try {
            boolean rewrite = prune(now);
            Row newest = row(now, code, elapsed);
            String prefix = rows.isEmpty() || !rows.getLast().day().equals(newest.day()) ? newest.day() : "";
            rewrite |= bytes + prefix.length() + newest.line().length() > limit;
            add(newest);
            if (rewrite) Files.write(file.toPath(), encode(""));
            else Files.write(file.toPath(), (prefix + newest.line()).getBytes(StandardCharsets.US_ASCII),
                    StandardOpenOption.CREATE, StandardOpenOption.APPEND);
            loaded = true;
        } catch (IOException | SecurityException ignored) {
            loaded = false;
            // Awaria dziennika nie może blokować rozmowy.
        }
    }

    byte[] report(long now) throws IOException {
        return report(now, null);
    }

    byte[] report(long now, Settings settings) throws IOException {
        boolean rewrite = prune(now);
        if (rewrite) Files.write(file.toPath(), encode(""));
        byte[] report = encode(settings == null ? "" : settings.header());
        loaded = true;
        return report;
    }
}
