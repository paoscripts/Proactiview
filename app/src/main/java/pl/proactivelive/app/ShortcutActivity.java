package pl.proactivelive.app;

import android.app.Activity;
import android.content.Intent;
import android.content.Context;
import android.content.pm.ShortcutInfo;
import android.graphics.drawable.Icon;
import android.os.Bundle;

public final class ShortcutActivity extends Activity {
    static Intent conversationIntent(Context context) {
        return new Intent(Intent.ACTION_VIEW, null, context, ShortcutActivity.class);
    }

    static ShortcutInfo conversationShortcut(Context context) {
        return new ShortcutInfo.Builder(context, "start_call")
                .setShortLabel(context.getString(R.string.shortcut_short))
                .setLongLabel(context.getString(R.string.start_call))
                .setIcon(Icon.createWithResource(context, R.drawable.ic_app))
                .setIntent(conversationIntent(context))
                .build();
    }

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        String action = getIntent().getAction();
        if (Intent.ACTION_CREATE_SHORTCUT.equals(action)) {
            ShortcutInfo info = conversationShortcut(this);
            Intent result = new Intent().putExtra(Intent.EXTRA_SHORTCUT_INTENT, info.getIntent())
                    .putExtra(Intent.EXTRA_SHORTCUT_NAME, info.getShortLabel().toString())
                    .putExtra(Intent.EXTRA_SHORTCUT_ICON_RESOURCE,
                            Intent.ShortcutIconResource.fromContext(this, R.drawable.ic_app));
            setResult(RESULT_OK, result);
        } else if (Intent.ACTION_VIEW.equals(action)) {
            startActivity(MainActivity.shortcutIntent(this)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TOP
                            | Intent.FLAG_ACTIVITY_SINGLE_TOP));
        }
        finish();
    }
}
