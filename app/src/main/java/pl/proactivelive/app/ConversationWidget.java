package pl.proactivelive.app;

import android.app.PendingIntent;
import android.appwidget.AppWidgetManager;
import android.appwidget.AppWidgetProvider;
import android.content.Context;
import android.content.Intent;
import android.widget.RemoteViews;

public final class ConversationWidget extends AppWidgetProvider {
    @Override
    public void onUpdate(Context context, AppWidgetManager manager, int[] ids) {
        // Po restarcie procesu to ShortcutActivity tworzy aktualne żądanie dla MainActivity.
        Intent conversation = ShortcutActivity.conversationIntent(context).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        PendingIntent start = PendingIntent.getActivity(context, 0, conversation, PendingIntent.FLAG_IMMUTABLE);
        RemoteViews views = new RemoteViews(context.getPackageName(), R.layout.conversation_widget);
        views.setOnClickPendingIntent(R.id.widget_start, start);
        manager.updateAppWidget(ids, views);
    }
}
