package pl.proactivelive.app;

final class StartupLowLight {
    private static final long EXPOSURE_SETTLE_MS = 1_000;
    private static final long STARTUP_WINDOW_MS = 5_000;
    private static final int GRID = 12;
    private static final int DARK_LUMA = 35;
    private long firstFrameAt = -1;
    private int darkFrames;
    private boolean finished;

    boolean shouldTurnOn(byte[] luminance, int width, int height, long capturedAt) {
        if (finished) return false;
        if (firstFrameAt < 0) firstFrameAt = capturedAt;
        long elapsed = capturedAt - firstFrameAt;
        if (elapsed < EXPOSURE_SETTLE_MS) return false;
        if (elapsed > STARTUP_WINDOW_MS || !isVeryDark(luminance, width, height)) {
            finished = true;
            return false;
        }
        if (++darkFrames < 2) return false;
        finished = true;
        return true;
    }

    private static boolean isVeryDark(byte[] luminance, int width, int height) {
        int dark = 0;
        for (int row = 0; row < GRID; row++) {
            int rowOffset = ((2 * row + 1) * height / (2 * GRID)) * width;
            for (int column = 0; column < GRID; column++) {
                int x = (2 * column + 1) * width / (2 * GRID);
                if ((luminance[rowOffset + x] & 0xff) <= DARK_LUMA) dark++;
            }
        }
        return dark * 100 >= 94 * GRID * GRID;
    }
}
