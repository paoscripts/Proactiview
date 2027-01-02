package pl.proactivelive.app;

import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.database.sqlite.SQLiteDatabase;
import android.database.sqlite.SQLiteOpenHelper;

import java.util.ArrayList;
import java.util.List;

final class HistoryStore extends SQLiteOpenHelper {
    record Conversation(String id, long startedAt, String preview, String title, boolean favorite) {}
    record Entry(int position, boolean gemini, String text) {}

    HistoryStore(Context context) {
        super(context.getApplicationContext(), "conversations.db", null, 2);
    }

    @Override
    public void onConfigure(SQLiteDatabase db) {
        db.setForeignKeyConstraintsEnabled(true);
    }

    @Override
    public void onCreate(SQLiteDatabase db) {
        db.execSQL("CREATE TABLE conversations (id TEXT PRIMARY KEY, started_at INTEGER NOT NULL, "
                + "title TEXT, favorite INTEGER NOT NULL DEFAULT 0)");
        db.execSQL("CREATE INDEX conversation_date ON conversations(started_at DESC)");
        db.execSQL("CREATE TABLE entries (conversation_id TEXT NOT NULL, position INTEGER NOT NULL, "
                + "gemini INTEGER NOT NULL, body TEXT NOT NULL, "
                + "PRIMARY KEY(conversation_id, position), "
                + "FOREIGN KEY(conversation_id) REFERENCES conversations(id) ON DELETE CASCADE)");
    }

    @Override
    public void onUpgrade(SQLiteDatabase db, int oldVersion, int newVersion) {
        if (oldVersion < 2) {
            db.execSQL("ALTER TABLE conversations ADD COLUMN title TEXT");
            db.execSQL("ALTER TABLE conversations ADD COLUMN favorite INTEGER NOT NULL DEFAULT 0");
        }
    }

    void save(String id, long startedAt, List<Entry> changes) {
        if (changes.isEmpty()) return;
        SQLiteDatabase db = getWritableDatabase();
        db.beginTransaction();
        try {
            ContentValues conversation = new ContentValues();
            conversation.put("id", id);
            conversation.put("started_at", startedAt);
            db.insertWithOnConflict("conversations", null, conversation, SQLiteDatabase.CONFLICT_IGNORE);
            writeEntries(db, id, changes);
            db.setTransactionSuccessful();
        } finally {
            db.endTransaction();
        }
    }

    void discardChanges(String id, int firstNewPosition) {
        SQLiteDatabase db = getWritableDatabase();
        if (firstNewPosition == 0) {
            db.delete("conversations", "id = ?", new String[]{id});
        } else {
            db.delete("entries", "conversation_id = ? AND position >= ?",
                    new String[]{id, Integer.toString(firstNewPosition)});
        }
    }

    void importConversations(List<PortableBackup.SavedConversation> items) {
        SQLiteDatabase db = getWritableDatabase();
        db.beginTransaction();
        try {
            for (PortableBackup.SavedConversation item : items) {
                ContentValues values = new ContentValues();
                values.put("id", item.id());
                values.put("started_at", item.updatedAt());
                values.put("title", item.name());
                values.put("favorite", item.favorite());
                if (db.insertWithOnConflict("conversations", null, values, SQLiteDatabase.CONFLICT_IGNORE) != -1) {
                    writeEntries(db, item.id(), item.transcript());
                }
            }
            db.setTransactionSuccessful();
        } finally {
            db.endTransaction();
        }
    }

    private void writeEntries(SQLiteDatabase db, String id, List<Entry> changes) {
        for (Entry entry : changes) {
            ContentValues values = new ContentValues();
            values.put("conversation_id", id);
            values.put("position", entry.position());
            values.put("gemini", entry.gemini());
            values.put("body", entry.text());
            db.replaceOrThrow("entries", null, values);
        }
    }

    List<Conversation> conversations(boolean favoritesOnly) {
        List<Conversation> history = new ArrayList<>();
        try (Cursor cursor = getReadableDatabase().rawQuery(
                "SELECT c.id, c.started_at, c.title, c.favorite, "
                        + "(SELECT substr(body, 1, 120) FROM entries WHERE conversation_id = c.id "
                        + "ORDER BY position LIMIT 1) FROM conversations c "
                        + (favoritesOnly ? "WHERE c.favorite = 1 " : "")
                        + "ORDER BY c.started_at DESC, c.id", null)) {
            while (cursor.moveToNext()) {
                history.add(new Conversation(cursor.getString(0), cursor.getLong(1),
                        cursor.getString(4), cursor.getString(2), cursor.getInt(3) != 0));
            }
        }
        return history;
    }

    List<Entry> entries(String id) {
        List<Entry> transcript = new ArrayList<>();
        try (Cursor cursor = getReadableDatabase().rawQuery(
                "SELECT position, gemini, body FROM entries WHERE conversation_id = ? ORDER BY position",
                new String[]{id})) {
            while (cursor.moveToNext()) {
                transcript.add(new Entry(cursor.getInt(0), cursor.getInt(1) != 0, cursor.getString(2)));
            }
        }
        return transcript;
    }

    void rename(String id, String title) {
        ContentValues values = new ContentValues();
        values.put("title", title);
        getWritableDatabase().update("conversations", values, "id = ?", new String[]{id});
    }

    void setFavorites(List<String> ids, boolean favorite) {
        ContentValues values = new ContentValues();
        values.put("favorite", favorite);
        changeConversations(ids, values);
    }

    void delete(List<String> ids) {
        changeConversations(ids, null);
    }

    private void changeConversations(List<String> ids, ContentValues updates) {
        SQLiteDatabase db = getWritableDatabase();
        db.beginTransaction();
        try {
            for (String id : ids) {
                String[] args = {id};
                if (updates == null) db.delete("conversations", "id = ?", args);
                else db.update("conversations", updates, "id = ?", args);
            }
            db.setTransactionSuccessful();
        } finally {
            db.endTransaction();
        }
    }
}
