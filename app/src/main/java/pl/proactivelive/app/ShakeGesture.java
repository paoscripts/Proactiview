package pl.proactivelive.app;

import android.content.Context;
import android.hardware.Sensor;
import android.hardware.SensorEvent;
import android.hardware.SensorEventListener;
import android.hardware.SensorManager;

final class ShakeGesture implements SensorEventListener {
    enum Sensitivity {
        LOW(9.0), STANDARD(6.5), HIGH(4.5);

        final double threshold;

        Sensitivity(double threshold) {
            this.threshold = threshold;
        }

        static Sensitivity fromPreference(int index) {
            Sensitivity[] choices = values();
            return index >= 0 && index < choices.length ? choices[index] : STANDARD;
        }
    }

    private static final long MIN_GAP_NS = 60_000_000L;
    private static final long MAX_GAP_NS = 650_000_000L;
    private static final long QUIET_GAP_NS = 400_000_000L;
    private static final double OPPOSING_DOT = -0.4;

    private final SensorManager sensors;
    private final Runnable detected;
    private final float[] gravity = new float[3];
    private final float[] motion = new float[3];
    private final float[] reference = new float[3];
    private Sensitivity sensitivity = Sensitivity.STANDARD;
    private boolean listening;
    private boolean gravityKnown;
    private long firstPeak = -1;
    private double referenceMagnitude;
    private long settlingSince = -1;

    ShakeGesture(Context context, Runnable detected) {
        sensors = context.getSystemService(SensorManager.class);
        this.detected = detected;
    }

    boolean start(Sensitivity sensitivity) {
        if (sensors == null || listening) return listening;
        this.sensitivity = sensitivity;
        Sensor linear = sensors.getDefaultSensor(Sensor.TYPE_LINEAR_ACCELERATION);
        if (linear != null) listening = sensors.registerListener(this, linear, SensorManager.SENSOR_DELAY_GAME);
        if (!listening) {
            Sensor raw = sensors.getDefaultSensor(Sensor.TYPE_ACCELEROMETER);
            if (raw != null) listening = sensors.registerListener(this, raw, SensorManager.SENSOR_DELAY_GAME);
        }
        return listening;
    }

    void stop() {
        if (listening) sensors.unregisterListener(this);
        listening = false;
        gravityKnown = false;
        firstPeak = -1;
        settlingSince = -1;
    }

    @Override
    public void onSensorChanged(SensorEvent event) {
        if (!listening) return;
        boolean raw = event.sensor.getType() == Sensor.TYPE_ACCELEROMETER;
        double squared = 0;
        for (int axis = 0; axis < gravity.length; axis++) {
            float acceleration = event.values[axis];
            if (raw) {
                gravity[axis] = gravityKnown ? 0.9f * gravity[axis] + 0.1f * acceleration : acceleration;
                acceleration -= gravity[axis];
            }
            motion[axis] = acceleration;
            squared += acceleration * acceleration;
        }
        gravityKnown = true;
        if (isShake(Math.sqrt(squared), event.timestamp)) detected.run();
    }

    private boolean isShake(double acceleration, long timestamp) {
        double threshold = sensitivity.threshold;
        if (settlingSince >= 0) {
            if (acceleration > threshold * 0.6) settlingSince = timestamp;
            else if (timestamp - settlingSince >= QUIET_GAP_NS) settlingSince = -1;
            return false;
        }
        if (acceleration < threshold) return false;

        long gap = timestamp - firstPeak;
        if (firstPeak < 0 || gap > MAX_GAP_NS) {
            System.arraycopy(motion, 0, reference, 0, motion.length);
            firstPeak = timestamp;
            referenceMagnitude = acceleration;
            return false;
        }
        double dot = 0;
        for (int axis = 0; axis < motion.length; axis++) dot += motion[axis] * reference[axis];
        // A reversal distinguishes a deliberate shake from a single bump or sustained movement.
        if (gap >= MIN_GAP_NS && dot <= OPPOSING_DOT * acceleration * referenceMagnitude) {
            firstPeak = -1;
            settlingSince = timestamp;
            return true;
        }
        return false;
    }

    @Override
    public void onAccuracyChanged(Sensor sensor, int accuracy) {}
}
