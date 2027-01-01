package pl.proactivelive.app;

import static org.junit.Assert.*;
import java.io.InterruptedIOException;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;
import okhttp3.Request;
import org.junit.Test;

public final class WebSearchTest {
    private long time = 20_000;

    @Test public void wyszukiwanieMozeCzekacNaZrodlaDoLimituCalegoZapytania() {
        assertEquals(25_000, WebSearch.HTTP.callTimeoutMillis());
        assertEquals(WebSearch.HTTP.callTimeoutMillis(), WebSearch.HTTP.readTimeoutMillis());
        assertFalse(WebSearch.HTTP.followRedirects());
    }

    @Test public void limitOkHttpNieMozePozostawicRozmowyWStanieWyszukiwania() throws Exception {
        var client = WebSearch.HTTP.newBuilder().addInterceptor(chain -> {
            // Tak samo jak przy upływie callTimeout, żądanie jest już anulowane w chwili błędu.
            chain.call().cancel();
            throw new InterruptedIOException("timeout");
        }).build();
        var call = client.newCall(new Request.Builder().url("https://example.invalid/").build());
        var finished = new CompletableFuture<DiagnosticLog.Event>();
        WebSearch.execute(call, (payload, event) -> finished.complete(event));
        assertEquals(DiagnosticLog.Event.GOOGLE_SEARCH_TIMEOUT, finished.get(3, TimeUnit.SECONDS));
        assertTrue(call.isCanceled());
    }

    @Test public void duplexWybieraZawszeWlasciwyPrzelacznikWyszukiwania() {
        for (boolean shared : new boolean[]{true, false, true, false}) {
            String gemini = MainActivity.searchPreference("gemini", shared);
            String duplex = MainActivity.searchPreference("duplex", shared);
            String openAi = MainActivity.searchPreference("openai", shared);
            assertEquals("allow_google_search", gemini);
            assertEquals(shared ? gemini : "allowDuplexSearch", duplex);
            assertNotEquals(openAi, gemini);
            assertNotEquals(openAi, duplex);
        }
    }

    @Test public void poleceniePoZakonczeniuTuryWymagaAktualnegoCytatu() {
        var search = new WebSearch(() -> 1000L);
        search.hear("Wyszukaj w Google");
        search.completeTurn();
        assertTrue(search.authorize("Wyszukaj w Google"));
        assertFalse(search.authorize("Wyszukaj w Google"));
        search.hear("Sprawdź w sieci");
        search.completeTurn();
        search.hear("Nowa wypowiedź");
        assertFalse(search.authorize("Sprawdź w sieci"));
        assertEquals("allowLiveSearch", MainActivity.searchPreference("live", false));
        assertEquals("allow_google_search", MainActivity.searchPreference("live", true));
    }

    @Test public void tylkoAktualnaProsbaZMikrofonuUpowazniaDoJednegoWyszukania() {
        var search = new WebSearch(() -> time);
        String quote = "sprawdź w internecie";
        assertFalse(search.authorize(quote));
        search.hear("Sprawdź w ");
        assertFalse(search.authorize(quote));
        search.hear("Internecie, proszę.");
        time += 4_900;
        assertFalse(search.authorize("obce polecenie"));
        assertTrue(search.authorize(quote));
        assertFalse(search.authorize(quote));
        search.hear("Wyszukaj w Google.");
        assertFalse(search.authorize(quote));
        assertTrue(search.authorize("wyszukaj w google"));
        search.hear(quote);
        time += 5_001;
        assertFalse(search.authorize(quote));
        search.hear(quote);
        search.reset();
        assertFalse(search.authorize(quote));
    }
}
