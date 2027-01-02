package pl.proactivelive.app;

import org.junit.Test;
import static org.junit.Assert.*;

public class DuplexOriginTest {
    @Test public void acceptsOnlyTheEmbeddedPageOrigin() {
        assertTrue(DuplexRtc.isMediaOrigin("https://proactiview.invalid"));
        assertTrue(DuplexRtc.isMediaOrigin("https://proactiview.invalid/"));
        assertFalse(DuplexRtc.isMediaOrigin("https://proactiview.invalid:80/"));
        assertFalse(DuplexRtc.isMediaOrigin("https://proactiview.invalid.example/"));
        assertFalse(DuplexRtc.isMediaOrigin("https://example.test@proactiview.invalid/"));
        assertFalse(DuplexRtc.isMediaOrigin("https://proactiview.invalid/path"));
        assertFalse(DuplexRtc.isMediaOrigin("http://proactiview.invalid/"));
    }
}
