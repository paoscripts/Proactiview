package pl.proactivelive.app;

import android.app.Activity;
import android.app.AlertDialog;
import android.appwidget.AppWidgetManager;
import android.content.ActivityNotFoundException;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ActivityInfo;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;
import android.content.pm.ShortcutManager;

final class QuickStart {
    private QuickStart() {}

    static void pinShortcut(Activity activity) {
        ShortcutManager manager = activity.getSystemService(ShortcutManager.class);
        try {
            if (manager != null && manager.isRequestPinShortcutSupported()
                    && manager.requestPinShortcut(ShortcutActivity.conversationShortcut(activity), null)) return;
        } catch (IllegalStateException | SecurityException | IllegalArgumentException ignored) {
            // Ekran główny może odmówić po sprawdzeniu dostępności przypinania.
        }
        explain(activity, R.string.shortcut_pin, activity.getText(R.string.shortcut_pin_error));
    }

    static void pinWidget(Activity activity) {
        AppWidgetManager manager = activity.getSystemService(AppWidgetManager.class);
        try {
            if (manager != null && manager.isRequestPinAppWidgetSupported()
                    && manager.requestPinAppWidget(new ComponentName(activity, ConversationWidget.class), null, null)) return;
        } catch (IllegalStateException | SecurityException | IllegalArgumentException ignored) {
            // Nie każdy ekran główny przyjmuje żądanie z aplikacji.
        }
        explain(activity, R.string.widget_pin, instructions(activity, R.string.widget_manual));
    }

    private static String instructions(Context context, int message) {
        return context.getString(message, context.getString(R.string.start_call), context.getString(R.string.app_name));
    }

    private static Intent tapSettings() {
        // To czynność ustawień Pixela, nie uniwersalny gest Androida.
        return new Intent("com.google.android.settings.gestures.QUICK_TAP_SETTINGS")
                .setPackage("com.android.settings");
    }

    static boolean canConfigureTap(Context context) {
        ResolveInfo result = context.getPackageManager().resolveActivity(tapSettings(),
                PackageManager.MATCH_DEFAULT_ONLY | PackageManager.MATCH_SYSTEM_ONLY);
        ActivityInfo info = result == null ? null : result.activityInfo;
        return info != null && info.enabled && info.exported &&
                (info.permission == null || context.checkSelfPermission(info.permission) == PackageManager.PERMISSION_GRANTED);
    }

    static void configureTap(Activity activity) {
        new AlertDialog.Builder(activity)
                .setTitle(R.string.quick_tap)
                .setMessage(instructions(activity, R.string.quick_tap_help))
                .setNegativeButton(android.R.string.cancel, null)
                .setPositiveButton(R.string.settings, (dialog, which) -> {
                    try {
                        activity.startActivity(tapSettings());
                    } catch (ActivityNotFoundException | SecurityException error) {
                        explain(activity, R.string.quick_tap, activity.getText(R.string.call_option_unavailable));
                    }
                }).show();
    }

    private static void explain(Activity activity, int title, CharSequence message) {
        new AlertDialog.Builder(activity).setTitle(title).setMessage(message)
                .setPositiveButton(R.string.close, null).show();
    }
}
