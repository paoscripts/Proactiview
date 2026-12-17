package pl.proactivelive.app;

import android.Manifest;
import android.app.Activity;
import android.app.AlertDialog;
import android.app.Dialog;
import android.app.LocaleManager;
import android.content.ActivityNotFoundException;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.ServiceConnection;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.content.pm.ShortcutManager;
import android.content.res.ColorStateList;
import android.content.res.TypedArray;
import android.graphics.Color;
import android.graphics.Insets;
import android.graphics.Rect;
import android.graphics.Typeface;
import android.media.AudioManager;
import android.media.projection.MediaProjectionManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.LocaleList;
import android.os.SystemClock;
import android.provider.DocumentsContract;
import android.text.InputType;
import android.text.SpannableString;
import android.text.Spanned;
import android.text.method.LinkMovementMethod;
import android.text.style.URLSpan;
import android.util.DisplayMetrics;
import android.view.Gravity;
import android.view.View;
import android.view.Window;
import android.view.WindowInsets;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputMethodManager;
import android.widget.ArrayAdapter;
import android.widget.Button;
import android.widget.CheckBox;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ListView;
import android.widget.RadioButton;
import android.widget.RadioGroup;
import android.widget.ScrollView;
import android.widget.Switch;
import android.widget.TextView;
import android.widget.Toast;
import android.widget.Toolbar;
import android.window.OnBackInvokedDispatcher;

import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Date;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.function.BooleanSupplier;
import java.util.function.Consumer;
import java.util.function.Supplier;
import java.util.regex.Pattern;

public final class MainActivity extends Activity implements ActiveCall.Listener {
    private static final String AUTHOR_EMAIL = "paulinagajoch@gmail.com";
    private static final String SHORTCUT_EXTRA = "pl.proactivelive.app.shortcut";
    private static final String SHORTCUT_TOKEN = UUID.randomUUID().toString();
    private static final String VOICE_PREFERENCE = "voice";
    private static final String ECHO_PROTECTION_PREFERENCE = "echo_protection";
    private static final String ALLOW_GOOGLE_SEARCH = "allow_google_search";
    private static final String SETTINGS_MIGRATED = "app_settings_migrated";
    private static final String WELCOME_COMPLETE = "welcome_complete";
    private static final String SHAKE_HINT_SHOWN = "shake_hint_shown";
    private static final String SHAKE_ENABLED = "shake_enabled";
    private static final String SHAKE_SENSITIVITY = "shake_sensitivity";
    private static final String PORTABLE_LANGUAGE = "portable_language";
    private static final String WINDOWS_CAMERA = "windows_camera";
    private static final String PROMPT_PREFERENCE_PREFIX = "system_prompt_";
    private static final Pattern KEY_BOUNDARY = Pattern.compile("^[\\p{Z}\\s\\p{Cf}]+|[\\p{Z}\\s\\p{Cf}]+$");
    private static final Pattern KEY_FORMAT = Pattern.compile("[A-Za-z0-9._~-]+");
    private static final List<String> VOICE_DEMOS = List.of("", "Aoede", "Charon", "Fenrir", "Kore", "Leda",
            "Orus", "Puck", "Zephyr");
    private static final int CALL_PERMISSIONS = 1;
    private static final int MICROPHONE_PERMISSION = 2;
    private static final int CAMERA_PERMISSION = 3;
    private static final int IMPORT_BACKUP = 4;
    private static final int EXPORT_BACKUP = 5;
    private static final int EXPORT_BACKUP_WITH_KEY = 6;
    private static final int CHOOSE_CAPTURE_FOLDER = 7;
    private static final int SCREEN_SHARE_PERMISSION = 8;
    private static final int INK = 0xff172d25;
    private static final int SECONDARY_INK = 0xff3d5148;
    private static final int PRIMARY = 0xff165b42;
    private static final int SUBTLE = 0xffe6efe9;
    private static final int DANGER = 0xff952c36;

    private enum Screen { HOME, WELCOME, SETTINGS, CALL, HISTORY, CONVERSATION, HELP, WHATS_NEW }
    private enum ButtonStyle { PRIMARY, SECONDARY, DANGER }

    private record SettingsValues(String voice, String instruction, boolean echoProtection,
                                  boolean allowGoogleSearch, boolean shakeEnabled, int sensitivity) {}
    private record HistoryAction(int id, int label, Runnable handler) {}
    private record CallOption(int id, int actionLabel, int menuLabel, boolean enabled, Runnable action) {}
    private record TranscriptView(View root, TextView text) {}

    private final Handler main = new Handler(Looper.getMainLooper());
    private ExecutorService storage;
    private final ExecutorService voiceRequests = Executors.newSingleThreadExecutor();
    private final Runnable refreshTranscript = () -> {
        refreshScheduled = false;
        renderLiveTranscript();
    };
    private final List<TranscriptView> liveRows = new ArrayList<>();
    private VoiceCache voiceCache;
    private VoicePreview voicePreview;
    private ContentReportClient contentReports;
    private final Set<String> selectedConversations = new LinkedHashSet<>();

    private ApiKeyStore keys;
    private SharedPreferences preferences;
    private HistoryStore history;
    private Screen screen;
    private LinearLayout page;
    private ScrollView scroll;
    private LinearLayout content;
    private TextView notice;
    private ActiveCall call;
    private CallService callService;
    private boolean boundCallService;
    private boolean restoreCallTranscript;
    private String screenShareRequest;
    private boolean screenshotRequest;
    private Intent pendingScreenConsent;
    private String captureFolderDraft;
    private TextView captureFolderPath;
    private ReleaseUpdater.Download downloadedUpdate;
    private long checkedForUpdateAt = -1;
    private Button updateButton;
    private String installedVersion = "";
    private boolean releaseNotesPending;
    private boolean automaticReleaseNotes;
    private AlertDialog callControlsMenu;
    private AlertDialog messageComposer;
    private EditText messageField;
    private String restoreMessageDraft;
    private String restoreMessageSession;
    private final Map<Integer, Button> callMenuButtons = new LinkedHashMap<>();
    private final ServiceConnection callServiceConnection = new ServiceConnection() {
        @Override
        public void onServiceConnected(ComponentName name, IBinder binder) {
            if (destroyed) return;
            callService = ((CallService.Connection) binder).service();
            call = callService.attach(MainActivity.this);
            if (call != null) {
                showCall();
                if (restoreCallTranscript) toggleTranscript(false);
                if (call.sessionId.equals(restoreMessageSession)) showMessageComposer(restoreMessageDraft);
                else call.setComposingMessage(false);
            }
            restoreMessageDraft = null;
            restoreMessageSession = null;
            restoreCallTranscript = false;
            applyScreenConsent();
            processShortcut();
        }

        @Override
        public void onServiceDisconnected(ComponentName name) {
            callService = null;
            if (call != null) onCallEnded(R.string.call_closed);
        }
    };
    private HistoryStore.Conversation pendingConversation;
    private List<HistoryStore.Conversation> historyItems = Collections.emptyList();
    private boolean favoritesOnly;
    private boolean selectingHistory;
    private boolean historyBusy;
    private boolean backupBusy;
    private boolean settingsSaving;
    private BooleanSupplier settingsDirty;
    private final Map<String, String> promptDrafts = new LinkedHashMap<>();
    private Runnable capturePromptDraft;
    private Consumer<Boolean> saveSettings;
    private AlertDialog settingsConfirmation;
    private Dialog voicePicker;
    private boolean visible;
    private boolean destroyed;
    private boolean pendingShortcut;
    private boolean starting;
    private boolean awaitingCallPermissions;
    private boolean callPermissionsReady;
    private boolean startAfterKey;
    private boolean refreshScheduled;
    private int screenGeneration;
    private int homeNotice;

    private Button microphoneButton;
    private Button cameraButton;
    private Button callOptions;
    private RadioButton rearLens;
    private RadioButton frontLens;
    private Button transcriptButton;
    private LinearLayout transcriptPanel;

    static Intent shortcutIntent(Context context) {
        return new Intent(context, MainActivity.class).putExtra(SHORTCUT_EXTRA, SHORTCUT_TOKEN);
    }

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        keys = new ApiKeyStore(this);
        voiceCache = new VoiceCache(new File(getCacheDir(), "voices"));
        voicePreview = new VoicePreview(voiceCache, voiceRequests);
        contentReports = new ContentReportClient(main);
        preferences = keys.preferences();
        migrateSettings();
        readInstalledVersion();
        ProactiviewApp app = (ProactiviewApp) getApplication();
        history = app.history;
        storage = app.storage;
        restoreCallTranscript = state != null && state.getBoolean("callTranscriptExpanded");
        restoreMessageDraft = state == null ? null : state.getString("callMessageDraft");
        restoreMessageSession = state == null ? null : state.getString("callMessageSession");
        screenShareRequest = state == null ? null : state.getString("screenShareRequest");
        screenshotRequest = state != null && state.getBoolean("screenshotRequest");
        boundCallService = bindService(new Intent(this, CallService.class), callServiceConnection, BIND_AUTO_CREATE);
        setVolumeControlStream(AudioManager.STREAM_MUSIC);
        if (Build.VERSION.SDK_INT >= 30) getWindow().setDecorFitsSystemWindows(false);
        if (Build.VERSION.SDK_INT >= 33) {
            getOnBackInvokedDispatcher().registerOnBackInvokedCallback(
                    OnBackInvokedDispatcher.PRIORITY_DEFAULT, this::goBack);
        }
        readShortcut(getIntent());
        if (state != null && !pendingShortcut) {
            String savedScreen = state.getString("screen");
            if (Screen.WELCOME.name().equals(savedScreen) && needsWelcome()) {
                showWelcome(state.getBoolean("startAfterKey"), 0);
                return;
            }
            if (Screen.SETTINGS.name().equals(savedScreen)) {
                captureFolderDraft = state.getString("captureFolderDraft");
                Bundle drafts = state.getBundle("promptDrafts");
                if (drafts != null) {
                    for (String language : drafts.keySet()) {
                        String draft = drafts.getString(language);
                        if (draft != null && !language.isEmpty() && PortableBackup.supportsLanguage(language)) {
                            promptDrafts.put(language, draft);
                        }
                    }
                }
                String conversationId = state.getString("pendingConversationId");
                if (conversationId != null) {
                    pendingConversation = new HistoryStore.Conversation(
                            conversationId, state.getLong("pendingConversationDate"), null, null, false);
                }
                showSettings(state.getBoolean("startAfterKey"), 0);
                return;
            }
            if (Screen.HISTORY.name().equals(savedScreen) || Screen.CONVERSATION.name().equals(savedScreen)) {
                showHistory(state.getBoolean("favoritesOnly"), 0);
                return;
            }
            if (Screen.HELP.name().equals(savedScreen)) {
                showHelp();
                return;
            }
            if (Screen.WHATS_NEW.name().equals(savedScreen)) {
                showWhatsNew(state.getBoolean("automaticReleaseNotes"));
                return;
            }
        }
        showInitialPage(0);
    }

    private void migrateSettings() {
        if (preferences.getBoolean(SETTINGS_MIGRATED, false)) return;
        SharedPreferences previous = getSharedPreferences("app_settings", MODE_PRIVATE);
        SharedPreferences.Editor editor = preferences.edit();
        previous.getAll().forEach((name, value) -> {
            if (value instanceof String text
                    && (VOICE_PREFERENCE.equals(name) || name.startsWith(PROMPT_PREFERENCE_PREFIX))) {
                editor.putString(name, text);
            } else if (ECHO_PROTECTION_PREFERENCE.equals(name) && value instanceof Boolean enabled) {
                editor.putBoolean(name, enabled);
            }
        });
        editor.putBoolean(SETTINGS_MIGRATED, true).apply();
    }

    @SuppressWarnings("deprecation")
    private void readInstalledVersion() {
        try {
            var installed = getPackageManager().getPackageInfo(getPackageName(), 0);
            installedVersion = installed.versionName;
            String previous = preferences.getString("last_run_version", null);
            releaseNotesPending = previous == null ? installed.lastUpdateTime > installed.firstInstallTime
                    : !installedVersion.equals(previous);
            if (previous == null && !releaseNotesPending) {
                preferences.edit().putString("last_run_version", installedVersion).apply();
            }
        } catch (PackageManager.NameNotFoundException ignored) { }
    }

    @Override
    protected void onStart() {
        super.onStart();
        visible = true;
        if (call != null) renderLiveTranscript();
    }

    @Override
    protected void onPostResume() {
        super.onPostResume();
        checkForUpdate();
        applyScreenConsent();
        if (callPermissionsReady) connect();
        processShortcut();
    }

    private void checkForUpdate() {
        if (BuildConfig.PLAY_DISTRIBUTION) return;
        long now = SystemClock.elapsedRealtime();
        if (checkedForUpdateAt >= 0 && now - checkedForUpdateAt < 15 * 60_000) return;
        checkedForUpdateAt = now;
        ReleaseUpdater.check(this, update -> {
            if (destroyed) return;
            downloadedUpdate = update;
            updateUpdateButton();
        });
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        setIntent(intent);
        readShortcut(intent);
        getWindow().getDecorView().post(this::processShortcut);
    }

    private void readShortcut(Intent intent) {
        if (intent != null && SHORTCUT_TOKEN.equals(intent.getStringExtra(SHORTCUT_EXTRA))) {
            intent.removeExtra(SHORTCUT_EXTRA);
            pendingShortcut = true;
        }
    }

    private void processShortcut() {
        if (visible && callService != null && pendingShortcut && !settingsSaving && !backupBusy
                && settingsConfirmation == null) {
            pendingShortcut = false;
            if (screen == Screen.SETTINGS) leaveSettings(true);
            else requestCall();
        }
    }

    @Override
    protected void onSaveInstanceState(Bundle state) {
        super.onSaveInstanceState(state);
        state.putString("screen", screen.name());
        state.putBoolean("startAfterKey", startAfterKey);
        state.putBoolean("favoritesOnly", favoritesOnly);
        state.putBoolean("automaticReleaseNotes", automaticReleaseNotes);
        state.putString("screenShareRequest", screenShareRequest);
        state.putBoolean("screenshotRequest", screenshotRequest);
        if (screen == Screen.CALL) {
            state.putBoolean("callTranscriptExpanded", transcriptPanel.getVisibility() == View.VISIBLE);
            if (messageField != null && call != null) {
                state.putString("callMessageDraft", messageField.getText().toString());
                state.putString("callMessageSession", call.sessionId);
            }
        }
        if (screen == Screen.SETTINGS && capturePromptDraft != null) {
            state.putString("captureFolderDraft", captureFolderDraft);
            capturePromptDraft.run();
            Bundle drafts = new Bundle();
            promptDrafts.forEach(drafts::putString);
            state.putBundle("promptDrafts", drafts);
        }
        if (screen == Screen.SETTINGS && startAfterKey && pendingConversation != null) {
            state.putString("pendingConversationId", pendingConversation.id());
            state.putLong("pendingConversationDate", pendingConversation.startedAt());
        }
    }

    @Override
    protected void onStop() {
        visible = false;
        if (!awaitingCallPermissions && !callPermissionsReady) starting = false;
        voicePreview.stop();
        super.onStop();
    }

    @Override
    protected void onDestroy() {
        destroyed = true;
        if (settingsConfirmation != null) settingsConfirmation.dismiss();
        if (voicePicker != null) voicePicker.dismiss();
        if (callControlsMenu != null) callControlsMenu.dismiss();
        if (messageComposer != null) messageComposer.dismiss();
        if (callService != null) callService.detach(this);
        if (boundCallService) unbindService(callServiceConnection);
        main.removeCallbacksAndMessages(null);
        voiceRequests.shutdownNow();
        super.onDestroy();
    }

    @Override
    @android.annotation.SuppressLint("GestureBackNavigation")
    @SuppressWarnings("deprecation")
    public void onBackPressed() {
        goBack();
    }

    private void goBack() {
        if (backupBusy) return;
        switch (screen) {
            case HOME, WELCOME -> finish();
            case SETTINGS -> leaveSettings(false);
            case HISTORY -> {
                if (selectingHistory) showHistory(favoritesOnly, 0);
                else showHome(0);
            }
            case CONVERSATION -> showHistory(favoritesOnly, 0);
            case CALL -> finishCall(R.string.call_ended);
            case HELP -> showHome(0);
            case WHATS_NEW -> leaveWhatsNew();
        }
    }

    private void leaveSettings(boolean startFromShortcut) {
        if (backupBusy || settingsSaving || settingsConfirmation != null) return;
        if (voicePicker != null) voicePicker.dismiss();
        Runnable leave = () -> {
            showHome(0);
            if (startFromShortcut) requestCall();
        };
        if (!settingsDirty.getAsBoolean()) {
            leave.run();
            return;
        }
        AlertDialog confirm = new AlertDialog.Builder(this)
                .setTitle(R.string.settings_unsaved)
                .setPositiveButton(R.string.save, (dialog, which) -> saveSettings.accept(startFromShortcut))
                .setNegativeButton(R.string.settings_discard, (dialog, which) -> leave.run())
                .setNeutralButton(R.string.cancel, null)
                .create();
        settingsConfirmation = confirm;
        confirm.setOnDismissListener(dialog -> {
            if (settingsConfirmation == confirm) settingsConfirmation = null;
        });
        confirm.show();
    }

    private boolean needsWelcome() {
        return !keys.hasKey() && !preferences.getBoolean(WELCOME_COMPLETE, false);
    }

    private void showInitialPage(int message) {
        if (releaseNotesPending && !pendingShortcut) showWhatsNew(true);
        else if (needsWelcome()) showWelcome(false, message);
        else showHome(message);
    }

    private void showWelcome(boolean continueToCall, int message) {
        startAfterKey = continueToCall;
        screen(Screen.WELCOME, R.string.welcome_title, false);
        if (message != 0) setNotice(message);
        add(content, label(R.string.welcome_description, 17), 0);
        EditText key = keyEditor();
        add(content, key, 18);
        addKeyActions(button(R.string.key_paste, ButtonStyle.SECONDARY, () -> pasteKey(key)));
        Button save = button(R.string.save, ButtonStyle.PRIMARY, null);
        save.setOnClickListener(view -> {
            if (backupBusy) return;
            String value = normalizeKey(key.getText());
            if (!KEY_FORMAT.matcher(value).matches()) {
                key.setError(getText(value.isEmpty() ? R.string.key_missing : R.string.key_invalid));
                key.requestFocus();
                return;
            }
            save.setEnabled(false);
            load(() -> {
                SharedPreferences.Editor editor = preferences.edit().putBoolean(WELCOME_COMPLETE, true);
                keys.update(editor, value);
                if (!editor.commit()) throw new IOException("Could not save credentials");
                return null;
            }, ignored -> {
                getSystemService(InputMethodManager.class).hideSoftInputFromWindow(key.getWindowToken(), 0);
                showHome(R.string.settings_saved);
                if (continueToCall) requestCall();
            }, () -> {
                setNotice(R.string.settings_save_error);
                save.setEnabled(true);
            });
        });
        key.setOnEditorActionListener((view, action, event) ->
                action == EditorInfo.IME_ACTION_DONE && save.isEnabled() && save.performClick());
        add(content, save, 8);
        add(content, button(R.string.backup_import, ButtonStyle.SECONDARY, () -> pickBackup(IMPORT_BACKUP)), 8);
        addUpdateButton();
    }

    private void showHelp() {
        screen(Screen.HELP, R.string.help, true);
        add(content, heading(R.string.help, 24), 0);
        add(content, heading(R.string.help_mobile, 20), 8);
        add(content, label(R.string.help_shake, 16), 0);
        add(content, label(R.string.help_history_mobile, 16), 8);
        add(content, label(R.string.help_controls_mobile, 16), 8);
        add(content, heading(R.string.help_voice, 20), 16);
        add(content, label(R.string.help_voice_examples, 16), 0);
        add(content, label(R.string.help_voice_light, 16), 8);
        add(content, button(R.string.whats_new, ButtonStyle.SECONDARY, () -> showWhatsNew(false)), 16);
    }

    private void showWhatsNew(boolean automatic) {
        automaticReleaseNotes = automatic;
        screen(Screen.WHATS_NEW, R.string.whats_new, true);
        add(content, heading(getString(R.string.whats_new_version, installedVersion), 24), 0);
        add(content, label(R.string.release_notes, 16), 4);
    }

    private void leaveWhatsNew() {
        if (automaticReleaseNotes) {
            releaseNotesPending = false;
            preferences.edit().putString("last_run_version", installedVersion).apply();
            showInitialPage(0);
        } else showHelp();
    }

    private void showHome(int message) {
        pendingConversation = null;
        homeNotice = message;
        screen(Screen.HOME, R.string.app_name, false);
        if (message != 0) setNotice(message);
        if (keys.hasKey()) add(content, button(R.string.start_call, ButtonStyle.PRIMARY, this::requestCall), 22);
        add(content, button(R.string.settings, ButtonStyle.SECONDARY, () -> showSettings(false, 0)), 10);
        add(content, button(R.string.history, ButtonStyle.SECONDARY, () -> showHistory(false, 0)), 10);
        add(content, button(R.string.favorites, ButtonStyle.SECONDARY, () -> showHistory(true, 0)), 10);
        addUpdateButton();
        add(content, button(R.string.help, ButtonStyle.SECONDARY, this::showHelp), 10);
        if (!pendingShortcut && releaseNotesPending) showWhatsNew(true);
    }

    private void addUpdateButton() {
        if (BuildConfig.PLAY_DISTRIBUTION) {
            updateButton = null;
            return;
        }
        updateButton = button(0, ButtonStyle.PRIMARY, this::openDownloadedUpdate);
        updateButton.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        add(content, updateButton, 12);
        updateUpdateButton();
    }

    private void updateUpdateButton() {
        if (updateButton == null) return;
        updateButton.setVisibility(downloadedUpdate == null ? View.GONE : View.VISIBLE);
        if (downloadedUpdate != null) updateButton.setText(getString(R.string.update_ready, downloadedUpdate.version()));
    }

    private void openDownloadedUpdate() {
        if (downloadedUpdate == null) return;
        if (!ReleaseUpdater.updateFile(this).isFile()) {
            downloadedUpdate = null;
            updateUpdateButton();
            setNotice(R.string.update_open_error);
            return;
        }
        try {
            if (!getPackageManager().canRequestPackageInstalls()) {
                setNotice(R.string.update_install_permission);
                startActivity(new Intent(android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.fromParts("package", getPackageName(), null)));
            } else {
                startActivity(new Intent(Intent.ACTION_VIEW).setDataAndType(ReleaseUpdater.updateUri(this), ReleaseUpdater.APK_MIME)
                        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION));
            }
        } catch (ActivityNotFoundException | SecurityException error) { setNotice(R.string.update_open_error); }
    }

    private void showSettings(boolean continueToCall, int message) {
        String savedCaptureFolder = preferences.getString(CallPhoto.FOLDER_PREFERENCE, "");
        if (captureFolderDraft == null) captureFolderDraft = savedCaptureFolder;
        if (!continueToCall) pendingConversation = null;
        startAfterKey = continueToCall;
        screen(Screen.SETTINGS, R.string.settings, true);
        if (message != 0) setNotice(message);

        add(content, heading(R.string.api_settings, 20), 8);
        EditText key = keyEditor();
        add(content, key, 4);
        Button paste = button(R.string.key_paste, ButtonStyle.SECONDARY, () -> pasteKey(key));
        addKeyActions(paste);
        Button remove = button(R.string.key_remove, ButtonStyle.SECONDARY, null);
        remove.setOnClickListener(view -> {
            remove.setTag(true);
            key.setText("");
            key.setError(null);
            key.requestFocus();
        });
        add(content, remove, 4);
        remove.setVisibility(keys.hasKey() ? View.VISIBLE : View.GONE);

        String promptLanguage = getString(R.string.prompt_language);
        String promptPreference = systemPromptKey();
        String defaultPrompt = getString(R.string.assistant_instruction);
        String storedPrompt = preferences.getString(promptPreference, defaultPrompt);
        SettingsValues previous = new SettingsValues(preferences.getString(VOICE_PREFERENCE, ""),
                normalizePrompt(storedPrompt, defaultPrompt), preferences.getBoolean(ECHO_PROTECTION_PREFERENCE, false),
                preferences.getBoolean(ALLOW_GOOGLE_SEARCH, true),
                preferences.getBoolean(SHAKE_ENABLED, true), shakeSensitivity().ordinal());
        EditText prompt = new EditText(this);
        prompt.setId(View.generateViewId());
        prompt.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_MULTI_LINE
                | InputType.TYPE_TEXT_FLAG_CAP_SENTENCES);
        prompt.setMinLines(4);
        prompt.setMaxLines(6);
        prompt.setGravity(Gravity.TOP | Gravity.START);
        prompt.setTextColor(INK);
        prompt.setHintTextColor(SECONDARY_INK);
        prompt.setHint(R.string.system_prompt);
        prompt.setText(promptForEditor(promptDrafts, promptLanguage, storedPrompt, defaultPrompt));
        capturePromptDraft = () -> retainPromptDraft(promptDrafts, promptLanguage, previous.instruction(),
                prompt.getText().toString(), defaultPrompt);
        TextView promptHeading = heading(R.string.system_prompt, 20);
        promptHeading.setLabelFor(prompt.getId());
        add(content, promptHeading, 20);
        add(content, prompt, 4);
        add(content, button(R.string.reset_system_prompt, ButtonStyle.SECONDARY,
                () -> prompt.setText(defaultPrompt)), 4);

        add(content, heading(R.string.voice_heading, 20), 20);
        Button voice = button(0, ButtonStyle.SECONDARY, null);
        setVoiceChoice(voice, previous.voice());
        voice.setOnClickListener(view -> chooseVoice(voice, normalizeKey(key.getText())));
        add(content, voice, 4);

        CheckBox echoProtection = new CheckBox(this);
        echoProtection.setText(R.string.echo_protection);
        echoProtection.setTextColor(INK);
        echoProtection.setTextSize(17);
        echoProtection.setMinHeight(dp(48));
        echoProtection.setChecked(previous.echoProtection());
        add(content, echoProtection, 20);
        add(content, label(R.string.echo_protection_info, 15), 0);
        CheckBox googleSearch = settingsCheckBox(R.string.allow_google_search, previous.allowGoogleSearch(), 12);

        Switch shakeEnabled = new Switch(this);
        shakeEnabled.setText(R.string.shake_enabled);
        shakeEnabled.setTextSize(17);
        shakeEnabled.setTextColor(INK);
        shakeEnabled.setMinHeight(dp(48));
        shakeEnabled.setChecked(previous.shakeEnabled());
        shakeEnabled.setContentDescription(getString(R.string.shake_enabled) + ". " + getString(R.string.call_shake_hint));
        add(content, shakeEnabled, 20);
        TextView shakeHelp = label(R.string.call_shake_hint, 15);
        shakeHelp.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        add(content, shakeHelp, 0);
        RadioGroup sensitivity = new RadioGroup(this);
        sensitivity.setOrientation(RadioGroup.VERTICAL);
        List<RadioButton> levels = List.of(lens(R.string.shake_sensitivity_low),
                lens(R.string.shake_sensitivity_standard), lens(R.string.shake_sensitivity_high));
        for (RadioButton level : levels) {
            sensitivity.addView(level, new RadioGroup.LayoutParams(-1, -2));
            level.setEnabled(previous.shakeEnabled());
        }
        sensitivity.check(levels.get(previous.sensitivity()).getId());
        sensitivity.setVisibility(View.GONE);
        Button sensitivityButton = button(R.string.shake_sensitivity, ButtonStyle.SECONDARY, null);
        sensitivityButton.setEnabled(previous.shakeEnabled());
        sensitivityButton.setOnClickListener(view -> {
            boolean expanded = sensitivity.getVisibility() == View.VISIBLE;
            sensitivity.setVisibility(expanded ? View.GONE : View.VISIBLE);
            sensitivityButton.setText(expanded ? R.string.shake_sensitivity : R.string.shake_sensitivity_hide);
        });
        add(content, sensitivityButton, 4);
        add(content, sensitivity, 0);
        shakeEnabled.setOnCheckedChangeListener((view, enabled) -> {
            sensitivityButton.setEnabled(enabled);
            levels.forEach(level -> level.setEnabled(enabled));
            if (!enabled) {
                sensitivity.setVisibility(View.GONE);
                sensitivityButton.setText(R.string.shake_sensitivity);
            }
        });

        add(content, button(R.string.open_billing, ButtonStyle.SECONDARY,
                () -> openInBrowser("https://aistudio.google.com/billing")), 20);
        add(content, button(R.string.shortcut_pin, ButtonStyle.SECONDARY, this::pinConversationShortcut), 8);
        boolean savedFriendlyNames = preferences.getBoolean(CallPhoto.FRIENDLY_PREFERENCE, true);
        boolean savedDateInName = preferences.getBoolean(CallPhoto.DATE_PREFERENCE, true);
        CheckBox friendlyNames = settingsCheckBox(R.string.capture_friendly_names, savedFriendlyNames, 16);
        CheckBox dateInName = settingsCheckBox(R.string.capture_date_name, savedDateInName, 4);
        captureFolderPath = label(0, 15);
        add(content, captureFolderPath, 8);
        updateCaptureFolderPath();
        add(content, button(R.string.capture_open, ButtonStyle.SECONDARY, this::openCaptures), 16);
        add(content, button(R.string.capture_change, ButtonStyle.SECONDARY, this::chooseCaptureFolder), 4);
        add(content, button(R.string.capture_default, ButtonStyle.SECONDARY, () -> setCaptureFolderDraft("")), 4);
        add(content, heading(R.string.backup_heading, 20), 20);
        add(content, label(R.string.backup_notice, 15), 0);
        add(content, button(R.string.backup_import, ButtonStyle.SECONDARY, () -> pickBackup(IMPORT_BACKUP)), 8);
        CheckBox includeKey = new CheckBox(this);
        includeKey.setText(R.string.backup_include_api_key);
        includeKey.setTextColor(INK);
        includeKey.setTextSize(17);
        includeKey.setMinHeight(dp(48));
        includeKey.setChecked(true);
        add(content, includeKey, 8);
        add(content, button(R.string.backup_export, ButtonStyle.SECONDARY,
                () -> pickBackup(includeKey.isChecked() ? EXPORT_BACKUP_WITH_KEY : EXPORT_BACKUP)), 0);

        Button save = button(R.string.save, ButtonStyle.PRIMARY, null);
        LinearLayout actions = column();
        content.removeView(notice);
        add(actions, notice, 0);
        add(actions, save, 0);
        TextView version = label(0, 15);
        version.setText(getString(R.string.settings_version, installedVersion));
        add(actions, version, 6);
        add(actions, authorContact(), 4);
        pinActions(actions, false);
        Supplier<SettingsValues> edited = () -> new SettingsValues((String) voice.getTag(),
                normalizePrompt(prompt.getText().toString(), defaultPrompt), echoProtection.isChecked(),
                googleSearch.isChecked(), shakeEnabled.isChecked(),
                sensitivity.indexOfChild(sensitivity.findViewById(sensitivity.getCheckedRadioButtonId())));
        settingsDirty = () -> {
            capturePromptDraft.run();
            return keyChanged(normalizeKey(key.getText()), (String) key.getTag(), Boolean.TRUE.equals(remove.getTag()))
                    || !previous.equals(edited.get()) || !promptDrafts.isEmpty() || !savedCaptureFolder.equals(captureFolderDraft)
                    || friendlyNames.isChecked() != savedFriendlyNames || dateInName.isChecked() != savedDateInName;
        };
        saveSettings = startFromShortcut -> {
            if (backupBusy || settingsSaving) return;
            String value = normalizeKey(key.getText());
            if (!value.isEmpty() && !KEY_FORMAT.matcher(value).matches()) {
                key.setError(getText(R.string.key_invalid));
                key.requestFocus();
                return;
            }
            boolean updateKey = keyChanged(value, (String) key.getTag(), Boolean.TRUE.equals(remove.getTag()));
            SettingsValues next = edited.get();
            String nextCaptureFolder = captureFolderDraft;
            boolean nextFriendlyNames = friendlyNames.isChecked();
            boolean nextDateInName = dateInName.isChecked();
            capturePromptDraft.run();
            Map<String, String> prompts = new LinkedHashMap<>(promptDrafts);
            boolean beginCall = continueToCall || startFromShortcut;
            settingsSaving = true;
            voicePreview.stop();
            save.setEnabled(false);
            remove.setEnabled(false);
            load(() -> {
                SharedPreferences.Editor editor = preferences.edit()
                        .putString(VOICE_PREFERENCE, next.voice())
                        .putBoolean(ECHO_PROTECTION_PREFERENCE, next.echoProtection())
                        .putBoolean(ALLOW_GOOGLE_SEARCH, next.allowGoogleSearch())
                        .putBoolean(SHAKE_ENABLED, next.shakeEnabled())
                        .putInt(SHAKE_SENSITIVITY, next.sensitivity())
                        .putString(CallPhoto.FOLDER_PREFERENCE, nextCaptureFolder)
                        .putBoolean(CallPhoto.FRIENDLY_PREFERENCE, nextFriendlyNames)
                        .putBoolean(CallPhoto.DATE_PREFERENCE, nextDateInName);
                if (!value.isEmpty() || keys.hasKey()) editor.putBoolean(WELCOME_COMPLETE, true);
                prompts.forEach((language, instruction) -> {
                    String preference = PROMPT_PREFERENCE_PREFIX + language;
                    if (instruction.isEmpty()) editor.remove(preference);
                    else editor.putString(preference, instruction);
                });
                if (updateKey) keys.update(editor, value);
                if (!editor.commit()) throw new IOException("Could not save settings");
                return null;
            }, ignored -> {
                if (!savedCaptureFolder.equals(nextCaptureFolder)) releaseCaptureFolder(savedCaptureFolder);
                getSystemService(InputMethodManager.class).hideSoftInputFromWindow(key.getWindowToken(), 0);
                HistoryStore.Conversation selected = pendingConversation;
                showHome(beginCall && !keys.hasKey() ? R.string.key_missing : R.string.settings_saved);
                if (beginCall && visible && keys.hasKey()) requestCall(selected);
                else processShortcut();
            }, () -> {
                settingsSaving = false;
                setNotice(R.string.settings_save_error);
                save.setEnabled(true);
                remove.setEnabled(true);
            });
        };
        save.setOnClickListener(view -> saveSettings.accept(false));
        key.setOnEditorActionListener((view, action, event) ->
                action == EditorInfo.IME_ACTION_DONE && save.isEnabled() && save.performClick());

        if (keys.hasKey()) {
            key.setEnabled(false);
            paste.setEnabled(false);
            voice.setEnabled(false);
            remove.setEnabled(false);
            Runnable enableKeyControls = () -> {
                key.setEnabled(true);
                paste.setEnabled(true);
                voice.setEnabled(true);
                remove.setEnabled(!settingsSaving);
            };
            load(keys::read, value -> {
                key.setTag(value);
                key.setText(value);
                key.setSelection(key.length());
                enableKeyControls.run();
            }, () -> {
                setNotice(R.string.key_error);
                enableKeyControls.run();
            });
        }
    }

    private static boolean keyChanged(String entered, String stored, boolean removed) {
        return stored == null ? !entered.isEmpty() || removed : !entered.equals(stored);
    }

    private static String normalizePrompt(String instruction, String defaultPrompt) {
        String normalized = instruction.trim();
        return normalized.equals(defaultPrompt.trim()) ? "" : normalized;
    }

    static String promptForEditor(Map<String, String> drafts, String language, String stored, String localizedDefault) {
        String draft = drafts.get(language);
        if (draft == null) return stored;
        return draft.isEmpty() ? localizedDefault : draft;
    }

    static void retainPromptDraft(Map<String, String> drafts, String language, String previous,
                                  String text, String localizedDefault) {
        String edited = normalizePrompt(text, localizedDefault);
        if (previous.equals(edited)) drafts.remove(language);
        else drafts.put(language, edited);
    }

    private ShakeGesture.Sensitivity shakeSensitivity() {
        return ShakeGesture.Sensitivity.fromPreference(preferences.getInt(SHAKE_SENSITIVITY,
                ShakeGesture.Sensitivity.STANDARD.ordinal()));
    }

    private void addKeyActions(Button paste) {
        LinearLayout row = new LinearLayout(this);
        row.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
        row.setBaselineAligned(false);
        Button getKey = button(R.string.get_api_key, ButtonStyle.SECONDARY,
                () -> openInBrowser("https://aistudio.google.com/apikey"));
        LinearLayout.LayoutParams left = new LinearLayout.LayoutParams(0, -2, 1);
        left.rightMargin = dp(8);
        row.addView(paste, left);
        row.addView(getKey, new LinearLayout.LayoutParams(0, -2, 1));
        add(content, row, 4);
    }

    private EditText keyEditor() {
        EditText key = new EditText(this);
        key.setId(View.generateViewId());
        key.setSingleLine(true);
        key.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
        key.setTextDirection(View.TEXT_DIRECTION_LTR);
        key.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO);
        key.setSaveEnabled(false);
        key.setImeOptions(EditorInfo.IME_ACTION_DONE | EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING);
        key.setMinHeight(dp(56));
        key.setTextColor(INK);
        key.setHintTextColor(SECONDARY_INK);
        key.setHint(R.string.key_field);
        return key;
    }

    private void pinConversationShortcut() {
        ShortcutManager manager = getSystemService(ShortcutManager.class);
        if (manager == null || !manager.isRequestPinShortcutSupported()
                || !manager.requestPinShortcut(ShortcutActivity.conversationShortcut(this), null)) {
            setNotice(R.string.shortcut_pin_error);
        }
    }

    @SuppressWarnings("deprecation")
    private void chooseCaptureFolder() {
        Intent pick = new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                        | Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION);
        try { startActivityForResult(pick, CHOOSE_CAPTURE_FOLDER); }
        catch (ActivityNotFoundException error) { setNotice(R.string.capture_folder_error); }
    }

    private void setCaptureFolderDraft(String value) {
        discardCaptureFolderDraft();
        captureFolderDraft = value;
        updateCaptureFolderPath();
        setNotice(R.string.capture_folder_selected);
    }

    private void discardCaptureFolderDraft() {
        if (captureFolderDraft != null && !captureFolderDraft.equals(preferences.getString(CallPhoto.FOLDER_PREFERENCE, ""))) {
            releaseCaptureFolder(captureFolderDraft);
        }
        captureFolderDraft = null;
    }

    private void releaseCaptureFolder(String folder) {
        if (folder.isEmpty()) return;
        try {
            getContentResolver().releasePersistableUriPermission(Uri.parse(folder),
                    Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
        } catch (SecurityException ignored) { }
    }

    private CheckBox settingsCheckBox(int title, boolean initial, int top) {
        CheckBox option = new CheckBox(this);
        option.setText(title);
        option.setTextColor(INK);
        option.setTextSize(17);
        option.setMinHeight(dp(48));
        option.setChecked(initial);
        add(content, option, top);
        return option;
    }

    private TextView authorContact() {
        String credit = getString(R.string.settings_author, "Paulina Gajoch") + "\n"
                + getString(R.string.settings_email_label) + " ";
        SpannableString text = new SpannableString(credit + AUTHOR_EMAIL);
        text.setSpan(new URLSpan("mailto:" + AUTHOR_EMAIL) {
            @Override
            public void onClick(View view) {
                try {
                    startActivity(new Intent(Intent.ACTION_SENDTO, Uri.parse(getURL())));
                } catch (ActivityNotFoundException | SecurityException error) {
                    setNotice(R.string.settings_email_error);
                }
            }
        }, credit.length(), text.length(), Spanned.SPAN_EXCLUSIVE_EXCLUSIVE);
        TextView contact = label(0, 15);
        contact.setText(text);
        contact.setLinkTextColor(PRIMARY);
        contact.setMovementMethod(LinkMovementMethod.getInstance());
        return contact;
    }

    private void updateCaptureFolderPath() {
        String folder = captureFolderDraft;
        if (folder.isEmpty()) {
            captureFolderPath.setText(getString(R.string.capture_path, CallPhoto.folderLabel(this, folder)));
        } else {
            load(() -> CallPhoto.folderLabel(this, folder), path -> {
                if (folder.equals(captureFolderDraft)) captureFolderPath.setText(getString(R.string.capture_path, path));
            }, () -> setNotice(R.string.capture_folder_error));
        }
    }

    private void openCaptures() {
        try {
            Intent view = new Intent(Intent.ACTION_VIEW).setDataAndType(CallPhoto.folderUri(captureFolderDraft),
                    DocumentsContract.Document.MIME_TYPE_DIR);
            if (!captureFolderDraft.isEmpty()) view.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION
                    | Intent.FLAG_GRANT_WRITE_URI_PERMISSION | Intent.FLAG_GRANT_PREFIX_URI_PERMISSION);
            startActivity(view);
            return;
        } catch (ActivityNotFoundException | SecurityException ignored) { }
        // Some devices provide a file manager that can open only its home screen from an app.
        try { startActivity(Intent.makeMainSelectorActivity(Intent.ACTION_MAIN, Intent.CATEGORY_APP_FILES)); }
        catch (ActivityNotFoundException | SecurityException error) { setNotice(R.string.capture_folder_error); }
    }

    @SuppressWarnings("deprecation")
    private void pickBackup(int request) {
        if (backupBusy || settingsSaving) return;
        boolean export = request != IMPORT_BACKUP;
        Intent intent = new Intent(export ? Intent.ACTION_CREATE_DOCUMENT : Intent.ACTION_OPEN_DOCUMENT);
        intent.addCategory(Intent.CATEGORY_OPENABLE);
        intent.setType(export ? "application/json" : "*/*");
        if (export) intent.putExtra(Intent.EXTRA_TITLE, "Proactiview-backup.json");
        try {
            startActivityForResult(intent, request);
        } catch (ActivityNotFoundException error) {
            setNotice(export ? R.string.backup_export_error : R.string.backup_import_error);
        }
    }

    @Override
    @SuppressWarnings("deprecation")
    protected void onActivityResult(int requestCode, int resultCode, Intent result) {
        super.onActivityResult(requestCode, resultCode, result);
        if (requestCode == SCREEN_SHARE_PERMISSION) {
            if (resultCode == RESULT_OK && result != null) {
                pendingScreenConsent = result;
                applyScreenConsent();
            } else {
                if (screenshotRequest && call != null && call.sessionId.equals(screenShareRequest)) {
                    call.cancelScreenshot("Android screen capture permission was declined");
                }
                screenShareRequest = null;
                screenshotRequest = false;
            }
            return;
        }
        if (resultCode != RESULT_OK || result == null || result.getData() == null) return;
        Uri file = result.getData();
        if (requestCode == CHOOSE_CAPTURE_FOLDER) {
            if (screen != Screen.SETTINGS) return;
            try {
                getContentResolver().takePersistableUriPermission(file,
                        Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
                if (!file.toString().equals(captureFolderDraft)) setCaptureFolderDraft(file.toString());
            } catch (SecurityException error) { setNotice(R.string.capture_folder_error); }
            return;
        }
        if (requestCode == EXPORT_BACKUP || requestCode == EXPORT_BACKUP_WITH_KEY) {
            backupBusy = true;
            load(() -> {
                PortableBackup backup = snapshotBackup(requestCode == EXPORT_BACKUP_WITH_KEY);
                try (OutputStream output = getContentResolver().openOutputStream(file, "wt")) {
                    if (output == null) throw new IOException("Backup destination unavailable");
                    backup.write(output);
                }
                return null;
            }, ignored -> {
                backupBusy = false;
                setNotice(R.string.backup_exported);
            }, () -> {
                backupBusy = false;
                setNotice(R.string.backup_export_error);
            });
        } else if (requestCode == IMPORT_BACKUP) {
            backupBusy = true;
            load(() -> {
                PortableBackup backup;
                try (InputStream input = getContentResolver().openInputStream(file)) {
                    if (input == null) throw new IOException("Backup source unavailable");
                    backup = PortableBackup.read(input);
                }
                importBackup(backup);
                return backup.language();
            }, language -> {
                backupBusy = false;
                promptDrafts.clear();
                if (screen == Screen.WELCOME) showInitialPage(R.string.backup_imported);
                else showSettings(startAfterKey, R.string.backup_imported);
                if (Build.VERSION.SDK_INT >= 33) {
                    LocaleManager manager = getSystemService(LocaleManager.class);
                    LocaleList locales = LocaleList.forLanguageTags(language);
                    if (!locales.equals(manager.getApplicationLocales())) {
                        Toast.makeText(this, R.string.backup_imported, Toast.LENGTH_LONG).show();
                        manager.setApplicationLocales(locales);
                    }
                }
            }, () -> {
                backupBusy = false;
                setNotice(R.string.backup_import_error);
            });
        }
    }

    private PortableBackup snapshotBackup(boolean includeApiKey) throws Exception {
        Map<String, String> prompts = new LinkedHashMap<>();
        preferences.getAll().forEach((name, value) -> {
            if (name.startsWith(PROMPT_PREFERENCE_PREFIX) && value instanceof String text) {
                prompts.put(name.substring(PROMPT_PREFERENCE_PREFIX.length()), text);
            }
        });
        List<PortableBackup.SavedConversation> conversations = new ArrayList<>();
        for (HistoryStore.Conversation item : history.conversations(false)) {
            conversations.add(new PortableBackup.SavedConversation(item.id(), item.startedAt(),
                    item.title() == null ? "" : item.title(), item.favorite(), history.entries(item.id())));
        }
        String key = includeApiKey ? keys.read() : null;
        String language = Build.VERSION.SDK_INT >= 33
                ? getSystemService(LocaleManager.class).getApplicationLocales().toLanguageTags()
                : preferences.getString(PORTABLE_LANGUAGE, "");
        if (language.contains(",")) language = language.substring(0, language.indexOf(','));
        if (!PortableBackup.supportsLanguage(language)) language = getString(R.string.prompt_language);
        return new PortableBackup(includeApiKey && key == null ? "" : key, preferences.getString(VOICE_PREFERENCE, ""),
                preferences.getBoolean(ECHO_PROTECTION_PREFERENCE, false), language,
                preferences.getString(WINDOWS_CAMERA, ""), prompts, conversations,
                preferences.getBoolean(CallPhoto.FRIENDLY_PREFERENCE, true), preferences.getBoolean(CallPhoto.DATE_PREFERENCE, true),
                preferences.getBoolean(ALLOW_GOOGLE_SEARCH, true));
    }

    private void importBackup(PortableBackup backup) throws Exception {
        String key = backup.apiKey();
        if ((key != null && !key.isEmpty() && !KEY_FORMAT.matcher(key).matches())
                || !GeminiVoices.validVoiceId(backup.voice())) throw new IOException("Invalid settings");
        SharedPreferences.Editor editor = preferences.edit()
                .putString(VOICE_PREFERENCE, backup.voice())
                .putBoolean(ECHO_PROTECTION_PREFERENCE, backup.echoProtection())
                .putString(PORTABLE_LANGUAGE, backup.language())
                .putString(WINDOWS_CAMERA, backup.windowsCameraId());
        if (backup.friendlyCaptureNames() != null) {
            editor.putBoolean(CallPhoto.FRIENDLY_PREFERENCE, backup.friendlyCaptureNames());
        }
        if (backup.captureNameDateTime() != null) editor.putBoolean(CallPhoto.DATE_PREFERENCE, backup.captureNameDateTime());
        if (backup.allowGoogleSearch() != null) editor.putBoolean(ALLOW_GOOGLE_SEARCH, backup.allowGoogleSearch());
        if (keys.hasKey() || (key != null && !key.isEmpty())) editor.putBoolean(WELCOME_COMPLETE, true);
        for (String name : preferences.getAll().keySet()) {
            if (name.startsWith(PROMPT_PREFERENCE_PREFIX)) editor.remove(name);
        }
        backup.prompts().forEach((language, value) -> editor.putString(PROMPT_PREFERENCE_PREFIX + language, value));
        if (key != null) keys.update(editor, key);
        history.importConversations(backup.conversations());
        if (!editor.commit()) throw new IOException("Could not import settings");
    }

    private String systemPromptKey() {
        return PROMPT_PREFERENCE_PREFIX + getString(R.string.prompt_language);
    }

    private void pasteKey(EditText field) {
        ClipboardManager clipboard = getSystemService(ClipboardManager.class);
        ClipData clip = clipboard == null ? null : clipboard.getPrimaryClip();
        CharSequence clipboardText = clip == null || clip.getItemCount() == 0
                ? null : clip.getItemAt(0).getText();
        String key = normalizeKey(clipboardText);
        if (!KEY_FORMAT.matcher(key).matches()) {
            setNotice(R.string.key_clipboard_error);
            return;
        }
        field.setText(key);
        field.setError(null);
        field.setSelection(field.length());
        setNotice(R.string.key_pasted);
    }

    private String normalizeKey(CharSequence value) {
        return value == null ? "" : KEY_BOUNDARY.matcher(value).replaceAll("");
    }

    private void chooseVoice(Button button, String key) {
        String apiKey = KEY_FORMAT.matcher(key).matches() ? key : "";
        button.setEnabled(false);
        if (!apiKey.isEmpty()) setNotice(R.string.voice_catalog_loading);
        Locale locale = Locale.forLanguageTag(getString(R.string.prompt_language));
        load(voiceRequests, () -> GeminiVoices.list(apiKey, locale, voiceCache), voices -> {
            button.setEnabled(true);
            if (visible && !backupBusy && !settingsSaving && settingsConfirmation == null) {
                setNotice(!apiKey.isEmpty() && voices.isEmpty() ? R.string.voice_catalog_empty : 0);
                showVoicePicker(button, apiKey, voices);
            } else if (notice.getText().equals(getText(R.string.voice_catalog_loading))) setNotice(0);
        }, () -> {
            button.setEnabled(true);
            if (visible && !backupBusy && !settingsSaving && settingsConfirmation == null) {
                setNotice(R.string.voice_catalog_error);
                showVoicePicker(button, apiKey, Collections.emptyList());
            } else if (notice.getText().equals(getText(R.string.voice_catalog_loading))) setNotice(0);
        });
    }

    private void showVoicePicker(Button button, String key, List<GeminiVoices.Voice> voices) {
        String current = (String) button.getTag();
        Map<String, String> options = new LinkedHashMap<>();
        options.put("", getString(R.string.voice_default));
        if (voices.isEmpty()) {
            for (String id : VOICE_DEMOS) options.put(id, voiceLabel(id));
        } else {
            for (GeminiVoices.Voice voice : voices) options.put(voice.id(), voice.label());
        }
        options.putIfAbsent(current, voiceLabel(current));
        List<String> ids = new ArrayList<>(options.keySet());
        List<String> choices = new ArrayList<>(options.values());
        int selected = ids.indexOf(current);
        Dialog picker = new Dialog(this, R.style.AppTheme);
        voicePicker = picker;
        LinearLayout layout = column();
        if (Build.VERSION.SDK_INT >= 28) layout.setAccessibilityPaneTitle(getText(R.string.voice_heading));
        Toolbar header = addUpToolbar(layout, picker::dismiss);
        header.setTitle(R.string.voice_heading);
        header.setTitleTextColor(INK);

        ListView list = new ListView(this);
        list.setAdapter(new ArrayAdapter<>(this, android.R.layout.simple_list_item_single_choice, choices));
        list.setChoiceMode(ListView.CHOICE_MODE_SINGLE);
        list.setItemChecked(selected, true);
        list.setSelection(selected);
        layout.addView(list, new LinearLayout.LayoutParams(-1, 0, 1));

        Button stop = button(R.string.voice_preview_stop, ButtonStyle.SECONDARY, voicePreview::stop);
        stop.setEnabled(false);
        add(layout, stop, 0);
        list.setOnItemClickListener((parent, row, index, itemId) -> {
            String id = ids.get(index);
            setVoiceChoice(button, id, choices.get(index));
            voicePreview.stop();
            boolean useDemo = id.isEmpty() || (voices.isEmpty() && VOICE_DEMOS.contains(id));
            stop.setEnabled(true);
            voicePreview.play(id, key, getString(R.string.voice_sample_text), useDemo, message -> {
                stop.setEnabled(false);
                if (message != 0) Toast.makeText(this, message, Toast.LENGTH_LONG).show();
            });
        });
        picker.setOnDismissListener(dialog -> {
            if (voicePicker == picker) voicePicker = null;
            voicePreview.stop();
        });
        Window window = picker.getWindow();
        if (Build.VERSION.SDK_INT >= 30 && window != null) window.setDecorFitsSystemWindows(false);
        applyInsets(layout);
        picker.setContentView(layout);
        picker.show();
        if (window != null) window.setLayout(-1, -1);
    }

    private String voiceLabel(String voiceName) {
        return voiceName.isEmpty() ? getString(R.string.voice_default) : voiceName;
    }

    private void setVoiceChoice(Button button, String voiceName) {
        setVoiceChoice(button, voiceName, voiceLabel(voiceName));
    }

    private void setVoiceChoice(Button button, String voiceName, CharSequence label) {
        button.setTag(voiceName);
        button.setText(getString(R.string.voice_button, label));
    }

    private void openInBrowser(String address) {
        try {
            startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(address)));
        } catch (ActivityNotFoundException error) {
            setNotice(R.string.no_browser);
        }
    }

    private void requestCall() {
        requestCall(null);
    }

    private void requestCall(HistoryStore.Conversation conversation) {
        if (!visible || call != null || starting || historyBusy || backupBusy) return;
        if (callService == null) {
            setNotice(R.string.call_background_error);
            return;
        }
        pendingConversation = conversation;
        if (!keys.hasKey()) {
            if (needsWelcome()) showWelcome(true, R.string.key_missing);
            else showSettings(true, R.string.key_missing);
            return;
        }
        if (screen != Screen.HOME && (screen != Screen.CONVERSATION || conversation == null)) {
            showHome(0);
            pendingConversation = conversation;
        }
        starting = true;
        List<String> permissions = new ArrayList<>();
        if (!hasPermission(Manifest.permission.RECORD_AUDIO)) permissions.add(Manifest.permission.RECORD_AUDIO);
        if (!hasPermission(Manifest.permission.CAMERA)) permissions.add(Manifest.permission.CAMERA);
        if (Build.VERSION.SDK_INT >= 33) {
            requestOnce(permissions, Manifest.permission.POST_NOTIFICATIONS, "call_notifications_requested");
        } else if (Build.VERSION.SDK_INT <= 28) {
            requestOnce(permissions, Manifest.permission.WRITE_EXTERNAL_STORAGE, "photo_storage_requested");
        }
        if (permissions.isEmpty()) {
            connect();
        } else {
            awaitingCallPermissions = true;
            requestPermissions(permissions.toArray(new String[0]), CALL_PERMISSIONS);
        }
    }

    private void requestOnce(List<String> permissions, String permission, String preference) {
        if (!hasPermission(permission) && !preferences.getBoolean(preference, false)) {
            permissions.add(permission);
            preferences.edit().putBoolean(preference, true).apply();
        }
    }

    private void connect() {
        callPermissionsReady = false;
        if (call != null || !visible || !starting) {
            starting = false;
            return;
        }
        HistoryStore.Conversation conversation = pendingConversation;
        load(keys::read, key -> {
            if (!visible || !starting) return;
            if (key == null) {
                showSettings(true, R.string.key_missing);
            } else if (conversation == null) {
                startCall(key, null, Collections.emptyList());
            } else {
                load(() -> history.entries(conversation.id()), entries -> {
                    if (!visible || !starting) return;
                    if (entries.isEmpty()) {
                        starting = false;
                        setNotice(R.string.history_error);
                    } else {
                        startCall(key, conversation, entries);
                    }
                }, () -> {
                    starting = false;
                    setNotice(R.string.history_error);
                });
            }
        }, () -> {
            starting = false;
            if (visible) showSettings(true, R.string.key_error);
        });
    }

    private void startCall(String key, HistoryStore.Conversation conversation, List<HistoryStore.Entry> entries) {
        pendingConversation = null;
        String voiceName = preferences.getString(VOICE_PREFERENCE, "");
        boolean echoProtection = preferences.getBoolean(ECHO_PROTECTION_PREFERENCE, false);
        boolean allowGoogleSearch = preferences.getBoolean(ALLOW_GOOGLE_SEARCH, true);
        String instruction = preferences.getString(systemPromptKey(), getString(R.string.assistant_instruction));
        call = callService == null ? null
                : callService.begin(key, instruction, voiceName, echoProtection, allowGoogleSearch, conversation, entries);
        if (call == null) {
            starting = false;
            setNotice(R.string.call_background_error);
            return;
        }
        showCall();
        if (preferences.getBoolean(SHAKE_ENABLED, true) && callService.enableShake(shakeSensitivity())
                && !preferences.getBoolean(SHAKE_HINT_SHOWN, false)) {
            setNotice(R.string.call_shake_hint);
            preferences.edit().putBoolean(SHAKE_HINT_SHOWN, true).apply();
        }
    }

    private boolean hasPermission(String permission) {
        return checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED;
    }

    @Override
    public void onRequestPermissionsResult(int code, String[] permissions, int[] results) {
        super.onRequestPermissionsResult(code, permissions, results);
        if (code == CALL_PERMISSIONS) {
            awaitingCallPermissions = false;
            callPermissionsReady = starting && results.length > 0;
            if (callPermissionsReady && visible) connect();
            else if (!callPermissionsReady) starting = false;
        } else if (call != null && visible) {
            if (code == MICROPHONE_PERMISSION) {
                if (hasPermission(Manifest.permission.RECORD_AUDIO)) enableCallMedia(true);
                else setNotice(R.string.permission_mic);
            } else if (code == CAMERA_PERMISSION) {
                if (hasPermission(Manifest.permission.CAMERA)) enableCallMedia(false);
                else setNotice(R.string.permission_camera);
            }
        }
    }

    private void enableCallMedia(boolean microphone) {
        if (callService == null || !callService.refreshMediaTypes()) {
            setNotice(microphone ? R.string.mic_error : R.string.camera_error);
        } else if (microphone) {
            call.setMicrophone(true);
        } else {
            call.setCamera(true);
        }
    }

    private void showCall() {
        screen(Screen.CALL, R.string.call_heading, false);
        setVolumeControlStream(AudioManager.STREAM_VOICE_CALL);
        getWindow().addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        liveRows.clear();
        microphoneButton = button(0, ButtonStyle.SECONDARY, () -> {
            setNotice(0);
            if (call.wantsMicrophone()) call.setMicrophone(false);
            else if (hasPermission(Manifest.permission.RECORD_AUDIO)) enableCallMedia(true);
            else requestPermissions(new String[]{Manifest.permission.RECORD_AUDIO}, MICROPHONE_PERMISSION);
        });
        add(content, microphoneButton, 8);

        cameraButton = button(0, ButtonStyle.SECONDARY, () -> {
            setNotice(0);
            if (call.wantsCamera()) call.setCamera(false);
            else if (hasPermission(Manifest.permission.CAMERA)) enableCallMedia(false);
            else requestPermissions(new String[]{Manifest.permission.CAMERA}, CAMERA_PERMISSION);
        });
        add(content, cameraButton, 10);
        RadioGroup lenses = new RadioGroup(this);
        lenses.setOrientation(RadioGroup.VERTICAL);
        rearLens = lens(R.string.lens_back);
        frontLens = lens(R.string.lens_front);
        lenses.addView(rearLens, new RadioGroup.LayoutParams(-1, -2));
        lenses.addView(frontLens, new RadioGroup.LayoutParams(-1, -2));
        lenses.check(call.frontCamera ? frontLens.getId() : rearLens.getId());
        lenses.setOnCheckedChangeListener((group, id) -> call.setFrontCamera(id == frontLens.getId()));
        add(content, lenses, 0);
        callOptions = button(R.string.call_options, ButtonStyle.SECONDARY, null);
        callOptions.setOnClickListener(view -> showCallOptions());
        callOptions.setAccessibilityDelegate(new View.AccessibilityDelegate() {
            @Override
            public void onInitializeAccessibilityNodeInfo(View host, AccessibilityNodeInfo info) {
                super.onInitializeAccessibilityNodeInfo(host, info);
                if (call == null) return;
                for (CallOption option : callOptions()) {
                    // TalkBack matches the selected action by its ID and label on the next activation.
                    info.addAction(new AccessibilityNodeInfo.AccessibilityAction(option.id(), getText(option.actionLabel())));
                }
            }

            @Override
            public boolean performAccessibilityAction(View host, int action, Bundle arguments) {
                if (action == R.id.call_option_photo || action == R.id.call_option_flashlight
                        || action == R.id.call_option_screen || action == R.id.call_option_message) {
                    ActiveCall source = call;
                    host.post(() -> {
                        if (host.isAttachedToWindow()) runCallOption(source, action);
                    });
                    return true;
                }
                return super.performAccessibilityAction(host, action, arguments);
            }
        });
        add(content, callOptions, 8);
        transcriptButton = button(R.string.show_transcript, ButtonStyle.SECONDARY, this::toggleTranscript);
        add(content, transcriptButton, 10);
        transcriptPanel = column();
        transcriptPanel.setVisibility(View.GONE);
        add(content, transcriptPanel, 16);
        LinearLayout footer = column();
        add(footer, button(R.string.call_end, ButtonStyle.DANGER, () -> finishCall(R.string.call_ended)), 0);
        pinActions(footer, false);
        onStateChanged();
    }

    private List<CallOption> callOptions() {
        boolean available = !call.isMediaPaused();
        return List.of(
                new CallOption(R.id.call_option_photo, R.string.call_photo, R.string.call_photo, call.canTakePhoto(), call::takePhoto),
                new CallOption(R.id.call_option_flashlight, R.string.flashlight_toggle,
                        call.flashlightOn() ? R.string.flashlight_disable : R.string.flashlight_enable,
                        available, this::toggleFlashlight),
                new CallOption(R.id.call_option_screen, R.string.screen_share_toggle,
                        call.isSharingScreen() ? R.string.screen_share_stop : R.string.screen_share_start,
                        available && (call.isSharingScreen() || call.canShareScreen()), this::toggleScreenSharing),
                new CallOption(R.id.call_option_message, R.string.call_message_open, R.string.call_message_open,
                        true, () -> showMessageComposer(null)));
    }

    private void showCallOptions() {
        if (call == null || callControlsMenu != null) return;
        ActiveCall source = call;
        LinearLayout items = column();
        for (CallOption option : callOptions()) {
            Button item = button(option.menuLabel(), ButtonStyle.SECONDARY, () -> runCallOption(source, option.id()));
            callMenuButtons.put(option.id(), item);
            add(items, item, 4);
        }
        AlertDialog menu = new AlertDialog.Builder(this).setTitle(R.string.call_options)
                .setView(dialogField(items)).setNegativeButton(R.string.close, null).create();
        callControlsMenu = menu;
        menu.setOnDismissListener(dialog -> {
            callControlsMenu = null;
            callMenuButtons.clear();
        });
        menu.show();
    }

    private void runCallOption(ActiveCall source, int action) {
        if (call == null || call != source) return;
        for (CallOption option : callOptions()) {
            if (option.id() != action) continue;
            if (option.enabled()) option.action().run();
            else if (callControlsMenu != null) Toast.makeText(this, R.string.call_option_unavailable, Toast.LENGTH_SHORT).show();
            else setNotice(R.string.call_option_unavailable);
            return;
        }
    }

    private void showMessageComposer(String draft) {
        ActiveCall source = call;
        if (source == null || messageComposer != null || destroyed) return;
        if (callControlsMenu != null) callControlsMenu.dismiss();
        EditText field = new EditText(this);
        field.setSingleLine(true);
        field.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_CAP_SENTENCES);
        field.setImeOptions(EditorInfo.IME_ACTION_SEND);
        field.setHint(R.string.call_message);
        if (draft != null) {
            field.setText(draft);
            field.setSelection(field.length());
        }
        AlertDialog editor = new AlertDialog.Builder(this).setTitle(R.string.call_message_open)
                .setView(dialogField(field)).setPositiveButton(R.string.call_message_send, null)
                .setNegativeButton(R.string.cancel, null).create();
        messageComposer = editor;
        messageField = field;
        editor.setOnDismissListener(dialog -> {
            messageComposer = null;
            messageField = null;
            if (call == source && !isChangingConfigurations()) source.setComposingMessage(false);
            if (!destroyed && call == source && callOptions != null) callOptions.requestFocus();
        });
        source.setComposingMessage(true);
        editor.show();
        Window window = editor.getWindow();
        if (window != null) window.setSoftInputMode(android.view.WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE
                | android.view.WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE);
        field.requestFocus();
        field.post(() -> {
            if (editor.isShowing()) getSystemService(InputMethodManager.class)
                    .showSoftInput(field, InputMethodManager.SHOW_IMPLICIT);
        });
        Button send = editor.getButton(AlertDialog.BUTTON_POSITIVE);
        send.setOnClickListener(view -> {
            String message = field.getText().toString().trim();
            if (message.isEmpty()) return;
            if (call == source && source.sendText(message)) editor.dismiss();
            else field.setError(getText(R.string.call_message_error));
        });
        field.setOnEditorActionListener((view, action, event) ->
                action == EditorInfo.IME_ACTION_SEND && send.performClick());
    }

    @SuppressWarnings("deprecation")
    private void toggleScreenSharing() {
        if (call.isSharingScreen()) {
            call.stopScreenSharing(true);
            return;
        }
        if (call.canShareScreen() && !requestScreenConsent(false)) setNotice(R.string.screen_share_error);
    }

    @Override
    public boolean requestScreenshotConsent() {
        return requestScreenConsent(true);
    }

    @SuppressWarnings("deprecation")
    private boolean requestScreenConsent(boolean screenshot) {
        if (!visible || call == null || screenShareRequest != null) return false;
        screenShareRequest = call.sessionId;
        screenshotRequest = screenshot;
        try {
            MediaProjectionManager manager = getSystemService(MediaProjectionManager.class);
            startActivityForResult(manager.createScreenCaptureIntent(), SCREEN_SHARE_PERMISSION);
            return true;
        } catch (RuntimeException error) {
            screenShareRequest = null;
            screenshotRequest = false;
            return false;
        }
    }

    private void applyScreenConsent() {
        if (pendingScreenConsent == null || callService == null || !visible) return;
        Intent consent = pendingScreenConsent;
        String session = screenShareRequest;
        boolean screenshot = screenshotRequest;
        pendingScreenConsent = null;
        screenShareRequest = null;
        screenshotRequest = false;
        if (call != null && call.sessionId.equals(session)) beginScreenSharing(consent, screenshot);
    }

    @SuppressWarnings("deprecation")
    private void beginScreenSharing(Intent consent, boolean screenshot) {
        DisplayMetrics metrics = new DisplayMetrics();
        if (Build.VERSION.SDK_INT >= 30) {
            Rect bounds = getWindowManager().getMaximumWindowMetrics().getBounds();
            metrics.widthPixels = bounds.width();
            metrics.heightPixels = bounds.height();
            metrics.densityDpi = getResources().getDisplayMetrics().densityDpi;
        } else {
            getWindowManager().getDefaultDisplay().getRealMetrics(metrics);
        }
        if (!callService.startProjection(RESULT_OK, consent, metrics.widthPixels,
                metrics.heightPixels, metrics.densityDpi, screenshot)) {
            if (screenshot) call.cancelScreenshot("The screen capture could not start");
            else setNotice(R.string.screen_share_error);
        }
    }

    private void toggleFlashlight() {
        ActiveCall.LightResult result = call.setFlashlight(!call.flashlightOn());
        if (result != ActiveCall.LightResult.APPLIED) {
            if (callControlsMenu != null) Toast.makeText(this, result.message, Toast.LENGTH_SHORT).show();
            else setNotice(result.message);
        }
    }

    @Override
    public void onStateChanged() {
        if (call == null) return;
        boolean controlsEnabled = !call.isMediaPaused();
        microphoneButton.setEnabled(controlsEnabled);
        cameraButton.setEnabled(controlsEnabled);
        if (callControlsMenu != null) {
            for (CallOption option : callOptions()) textIfChanged(callMenuButtons.get(option.id()), option.menuLabel());
        }
        rearLens.setEnabled(controlsEnabled && !call.isSharingScreen());
        frontLens.setEnabled(controlsEnabled && !call.isSharingScreen());
        textIfChanged(microphoneButton, call.wantsMicrophone() ? R.string.mic_mute : R.string.mic_unmute);
        textIfChanged(cameraButton, call.wantsCamera() ? R.string.camera_disable : R.string.camera_enable);
        if (call.microphoneState == ActiveCall.MediaState.ERROR) setNotice(R.string.mic_error);
        else if (call.cameraState == ActiveCall.MediaState.ERROR) setNotice(R.string.camera_error);
    }

    @Override
    public void onMediaNotice(int message) {
        if (call != null || (screen == Screen.HOME && homeNotice == R.string.call_ended)) setNotice(message);
    }

    @Override
    public void onTranscriptChanged() {
        if (visible && transcriptPanel.isShown() && !refreshScheduled) {
            refreshScheduled = true;
            main.postDelayed(refreshTranscript, 350);
        }
    }

    private void toggleTranscript() {
        toggleTranscript(true);
    }

    private void toggleTranscript(boolean sound) {
        boolean expand = transcriptPanel.getVisibility() != View.VISIBLE;
        transcriptPanel.setVisibility(expand ? View.VISIBLE : View.GONE);
        transcriptButton.setText(expand ? R.string.hide_transcript : R.string.show_transcript);
        if (sound && call != null) {
            CallSounds.get(this).play(expand ? CallSounds.Cue.ENABLE : CallSounds.Cue.DISABLE);
        }
        if (expand) renderLiveTranscript();
    }

    private void renderLiveTranscript() {
        if (call == null || transcriptPanel.getVisibility() != View.VISIBLE) return;
        List<HistoryStore.Entry> lines = call.transcript();
        for (int index = 0; index < lines.size(); index++) {
            HistoryStore.Entry line = lines.get(index);
            if (index == liveRows.size()) {
                TranscriptView row = transcriptRow(line);
                liveRows.add(row);
                add(transcriptPanel, row.root(), 12);
            } else {
                TextView row = liveRows.get(index).text();
                String formatted = formatEntry(line);
                if (!formatted.contentEquals(row.getText())) {
                    row.setText(formatted);
                    liveRows.get(index).root().setTag(R.id.report_response, line.text());
                }
            }
        }
    }

    private void finishCall(int status) {
        if (callService != null) callService.endCall(status);
    }

    @Override
    public void onCallEnded(int status) {
        if (call == null) return;
        main.removeCallbacks(refreshTranscript);
        refreshScheduled = false;
        call = null;
        if (callControlsMenu != null) callControlsMenu.dismiss();
        if (messageComposer != null) messageComposer.dismiss();
        screenShareRequest = null;
        pendingScreenConsent = null;
        screenshotRequest = false;
        setVolumeControlStream(AudioManager.STREAM_MUSIC);
        liveRows.clear();
        getWindow().clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        showHome(status);
    }

    private void showHistory(boolean onlyFavorites, int message) {
        favoritesOnly = onlyFavorites;
        selectingHistory = false;
        selectedConversations.clear();
        historyItems = Collections.emptyList();
        historyScreen(message);
        load(() -> history.conversations(onlyFavorites), conversations -> {
            historyItems = conversations;
            addHistoryItems();
        }, () -> setNotice(R.string.history_error));
    }

    private void historyScreen(int message) {
        screen(Screen.HISTORY, favoritesOnly ? R.string.favorites : R.string.history, true);
        if (message != 0) setNotice(message);
    }

    private void addHistoryItems() {
        if (historyItems.isEmpty()) {
            add(content, label(favoritesOnly ? R.string.favorites_empty : R.string.history_empty, 17), 8);
            return;
        }
        if (selectingHistory) {
            addSelectionControls();
            return;
        }
        for (HistoryStore.Conversation conversation : historyItems) {
            List<HistoryAction> actions = historyActions(conversation);
            Button item = button(0, ButtonStyle.SECONDARY, () -> {
                if (historyActionAvailable()) showConversation(conversation);
            });
            item.setText(conversationSummary(conversation));
            item.setGravity(Gravity.START | Gravity.CENTER_VERTICAL);
            item.setOnLongClickListener(view -> {
                if (historyActionAvailable()) showConversationOptions(conversation, actions);
                return true;
            });
            item.setAccessibilityDelegate(new View.AccessibilityDelegate() {
                @Override
                public void onInitializeAccessibilityNodeInfo(View host, AccessibilityNodeInfo info) {
                    super.onInitializeAccessibilityNodeInfo(host, info);
                    AccessibilityNodeInfo.AccessibilityAction longClick =
                            AccessibilityNodeInfo.AccessibilityAction.ACTION_LONG_CLICK;
                    info.removeAction(longClick);
                    info.addAction(new AccessibilityNodeInfo.AccessibilityAction(
                            longClick.getId(), getText(R.string.conversation_options)));
                    for (HistoryAction action : actions) {
                        info.addAction(new AccessibilityNodeInfo.AccessibilityAction(action.id(), getText(action.label())));
                    }
                }

                @Override
                public boolean performAccessibilityAction(View host, int id, Bundle arguments) {
                    for (HistoryAction action : actions) {
                        if (action.id() != id) continue;
                        if (!historyActionAvailable() || !host.isAttachedToWindow()) return false;
                        action.handler().run();
                        return true;
                    }
                    return super.performAccessibilityAction(host, id, arguments);
                }
            });
            add(content, item, 8);
        }
    }

    private String conversationSummary(HistoryStore.Conversation conversation) {
        String title = conversationName(conversation);
        if (conversation.title() != null) title += "\n" + conversationDate(conversation.startedAt());
        if (conversation.preview() != null) title += "\n" + conversation.preview().trim();
        return title;
    }

    private String conversationName(HistoryStore.Conversation conversation) {
        return conversation.title() == null ? conversationDate(conversation.startedAt()) : conversation.title();
    }

    private boolean historyActionAvailable() {
        return screen == Screen.HISTORY && !selectingHistory && !historyBusy && !starting && !backupBusy;
    }

    private List<HistoryAction> historyActions(HistoryStore.Conversation conversation) {
        int favoriteOption = conversation.favorite() ? R.string.remove_favorite : R.string.add_favorite;
        List<String> id = Collections.singletonList(conversation.id());
        return List.of(
                new HistoryAction(R.id.history_open, R.string.open_conversation, () -> showConversation(conversation)),
                new HistoryAction(R.id.history_continue, R.string.resume_conversation, () -> requestCall(conversation)),
                new HistoryAction(R.id.history_share, R.string.share_conversation, () ->
                        load(() -> history.entries(conversation.id()), entries -> shareConversation(conversation, entries),
                                () -> setNotice(R.string.history_error))),
                new HistoryAction(R.id.history_rename, R.string.rename, () -> renameConversation(conversation)),
                new HistoryAction(R.id.history_favorite, favoriteOption,
                        () -> updateHistory(() -> history.setFavorites(id, !conversation.favorite()))),
                new HistoryAction(R.id.history_delete, R.string.delete, () ->
                        confirmDelete(id, getString(R.string.delete_prompt, conversationName(conversation)),
                                R.string.conversation_deleted)),
                new HistoryAction(R.id.history_select, R.string.select, () -> enterHistorySelection(conversation)));
    }

    private void showConversationOptions(HistoryStore.Conversation conversation, List<HistoryAction> actions) {
        CharSequence[] options = new CharSequence[actions.size()];
        for (int i = 0; i < options.length; i++) options[i] = getText(actions.get(i).label());
        new AlertDialog.Builder(this).setTitle(conversationName(conversation))
                .setItems(options, (dialog, option) -> {
                    if (historyActionAvailable()) actions.get(option).handler().run();
                })
                .setNegativeButton(R.string.cancel, null)
                .show();
    }

    private void enterHistorySelection(HistoryStore.Conversation conversation) {
        int offset = scroll.getScrollY();
        selectingHistory = true;
        selectedConversations.add(conversation.id());
        historyScreen(0);
        addHistoryItems();
        ScrollView list = scroll;
        list.post(() -> list.scrollTo(0, offset));
    }

    private void addSelectionControls() {
        LinearLayout actions = column();
        Button delete = button(R.string.delete, ButtonStyle.DANGER, () ->
                confirmDelete(new ArrayList<>(selectedConversations),
                        getText(R.string.delete_selected_prompt), R.string.conversations_deleted));
        Button favorite = button(favoritesOnly ? R.string.remove_favorite : R.string.add_favorite,
                ButtonStyle.SECONDARY, () -> {
                    List<String> ids = new ArrayList<>(selectedConversations);
                    boolean addToFavorites = !favoritesOnly;
                    updateHistory(() -> history.setFavorites(ids, addToFavorites));
                });
        add(actions, delete, 0);
        add(actions, favorite, 0);
        add(actions, button(R.string.done_selecting, ButtonStyle.SECONDARY, this::goBack), 0);
        pinActions(actions, true);

        for (HistoryStore.Conversation conversation : historyItems) {
            CheckBox item = new CheckBox(this);
            item.setText(conversationSummary(conversation));
            item.setTextSize(17);
            item.setTextColor(INK);
            item.setMinHeight(dp(56));
            item.setChecked(selectedConversations.contains(conversation.id()));
            item.setOnCheckedChangeListener((view, checked) -> {
                if (checked) selectedConversations.add(conversation.id());
                else selectedConversations.remove(conversation.id());
                delete.setEnabled(!selectedConversations.isEmpty());
                favorite.setEnabled(!selectedConversations.isEmpty());
            });
            add(content, item, 8);
        }
    }

    private void renameConversation(HistoryStore.Conversation conversation) {
        EditText title = new EditText(this);
        title.setSingleLine(true);
        title.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_CAP_SENTENCES);
        title.setHint(R.string.conversation_name);
        title.setText(conversation.title());
        title.setSelection(title.length());
        new AlertDialog.Builder(this).setTitle(R.string.rename)
                .setView(dialogField(title))
                .setNegativeButton(R.string.cancel, null)
                .setPositiveButton(R.string.save, (dialog, button) -> {
                    String updated = title.getText().toString().trim();
                    updateHistory(() -> history.rename(conversation.id(), updated.isEmpty() ? null : updated));
                })
                .show();
    }

    private void confirmDelete(List<String> ids, CharSequence prompt, int message) {
        if (ids.isEmpty() || starting || historyBusy) return;
        new AlertDialog.Builder(this)
                .setTitle(R.string.delete)
                .setMessage(prompt)
                .setNegativeButton(R.string.cancel, null)
                .setPositiveButton(R.string.delete, (dialog, button) ->
                        updateHistory(() -> history.delete(ids), message))
                .show();
    }

    private void updateHistory(Runnable write) {
        updateHistory(write, 0);
    }

    private void updateHistory(Runnable write, int message) {
        if (historyBusy || starting) return;
        historyBusy = true;
        boolean onlyFavorites = favoritesOnly;
        load(() -> {
            write.run();
            return null;
        }, ignored -> showHistory(onlyFavorites, message), () -> {
            historyBusy = false;
            setNotice(R.string.history_error);
        });
    }

    private void showConversation(HistoryStore.Conversation conversation) {
        screen(Screen.CONVERSATION, R.string.conversation, true);
        add(content, heading(conversationName(conversation), 18), 0);
        if (conversation.title() != null) {
            TextView date = label(0, 15);
            date.setText(conversationDate(conversation.startedAt()));
            add(content, date, 4);
        }

        Button resume = button(R.string.resume_conversation, ButtonStyle.PRIMARY, () -> requestCall(conversation));
        resume.setEnabled(false);
        LinearLayout actions = column();
        add(actions, resume, 0);
        pinActions(actions, false);

        Button share = button(R.string.share_conversation, ButtonStyle.SECONDARY, null);
        share.setEnabled(false);
        add(content, share, 8);
        add(content, button(R.string.delete_conversation, ButtonStyle.DANGER, () ->
                confirmDelete(Collections.singletonList(conversation.id()),
                        getString(R.string.delete_prompt, conversationName(conversation)),
                        R.string.conversation_deleted)), 12);
        load(() -> history.entries(conversation.id()), entries -> {
            resume.setEnabled(!entries.isEmpty());
            share.setEnabled(!entries.isEmpty());
            share.setOnClickListener(view -> shareConversation(conversation, entries));
            for (HistoryStore.Entry entry : entries) {
                add(content, transcriptRow(entry).root(), 12);
            }
        }, () -> setNotice(R.string.history_error));
    }

    private void shareConversation(HistoryStore.Conversation conversation, List<HistoryStore.Entry> entries) {
        if (entries.isEmpty()) return;
        String title = conversationName(conversation);
        StringBuilder text = new StringBuilder(title);
        for (HistoryStore.Entry entry : entries) text.append("\n\n").append(formatEntry(entry));
        Intent share = new Intent(Intent.ACTION_SEND).setType("text/plain")
                .putExtra(Intent.EXTRA_TITLE, title).putExtra(Intent.EXTRA_SUBJECT, title)
                .putExtra(Intent.EXTRA_TEXT, text.toString());
        try {
            startActivity(Intent.createChooser(share, getText(R.string.share_conversation)));
        } catch (RuntimeException error) {
            setNotice(R.string.share_error);
        }
    }

    private String conversationDate(long startedAt) {
        Date time = new Date(startedAt);
        return android.text.format.DateFormat.getMediumDateFormat(this).format(time) + " · "
                + android.text.format.DateFormat.getTimeFormat(this).format(time);
    }

    private TranscriptView transcriptRow(HistoryStore.Entry entry) {
        LinearLayout block = column();
        TextView row = label(0, 17);
        row.setText(formatEntry(entry));
        row.setPadding(dp(12), dp(10), dp(12), dp(10));
        row.setBackgroundColor(entry.gemini() ? SUBTLE : Color.WHITE);
        add(block, row, 0);
        if (entry.gemini()) {
            block.setTag(R.id.report_response, entry.text());
            Runnable report = () -> showContentReport((String) block.getTag(R.id.report_response));
            Button reportButton = button(R.string.report_response, ButtonStyle.SECONDARY, report);
            add(block, reportButton, 6);
            row.setAccessibilityDelegate(new View.AccessibilityDelegate() {
                @Override
                public void onInitializeAccessibilityNodeInfo(View host, AccessibilityNodeInfo info) {
                    super.onInitializeAccessibilityNodeInfo(host, info);
                    info.addAction(new AccessibilityNodeInfo.AccessibilityAction(
                            R.id.report_response, getText(R.string.report_response)));
                }

                @Override
                public boolean performAccessibilityAction(View host, int id, Bundle arguments) {
                    if (id == R.id.report_response && host.isAttachedToWindow()) {
                        report.run();
                        return true;
                    }
                    return super.performAccessibilityAction(host, id, arguments);
                }
            });
        }
        return new TranscriptView(block, row);
    }

    private void showContentReport(String responseText) {
        if (!contentReports.available()) {
            Toast.makeText(this, R.string.report_unavailable, Toast.LENGTH_LONG).show();
            return;
        }
        LinearLayout fields = column();
        add(fields, label(R.string.report_explanation, 16), 0);
        add(fields, heading(R.string.report_selected_response, 16), 14);
        TextView response = label(0, 16);
        response.setText(responseText);
        response.setTextIsSelectable(true);
        response.setPadding(dp(12), dp(10), dp(12), dp(10));
        response.setBackgroundColor(SUBTLE);
        add(fields, response, 6);
        add(fields, heading(R.string.report_reason, 16), 14);

        RadioGroup reasons = new RadioGroup(this);
        int[] labels = {
                R.string.report_reason_harmful, R.string.report_reason_hateful,
                R.string.report_reason_sexual, R.string.report_reason_violent,
                R.string.report_reason_deceptive, R.string.report_reason_other
        };
        ContentReportClient.Reason[] values = ContentReportClient.Reason.values();
        for (int index = 0; index < labels.length; index++) {
            RadioButton option = new RadioButton(this);
            option.setId(View.generateViewId());
            option.setTag(values[index]);
            option.setText(labels[index]);
            option.setTextSize(16);
            option.setMinHeight(dp(48));
            reasons.addView(option);
        }
        add(fields, reasons, 4);

        EditText comment = new EditText(this);
        comment.setHint(R.string.report_comment);
        comment.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
                | InputType.TYPE_TEXT_FLAG_MULTI_LINE);
        comment.setMinLines(3);
        comment.setMaxLines(6);
        add(fields, comment, 12);

        ScrollView scroller = new ScrollView(this);
        scroller.addView(fields);
        AlertDialog dialog = new AlertDialog.Builder(this)
                .setTitle(R.string.report_title)
                .setView(scroller)
                .setNegativeButton(R.string.cancel, null)
                .setPositiveButton(R.string.report_send, null)
                .create();
        dialog.setOnShowListener(ignored -> dialog.getButton(AlertDialog.BUTTON_POSITIVE)
                .setOnClickListener(view -> {
                    int selectedId = reasons.getCheckedRadioButtonId();
                    RadioButton selected = selectedId == -1 ? null : reasons.findViewById(selectedId);
                    if (selected == null) {
                        Toast.makeText(this, R.string.report_reason_required, Toast.LENGTH_LONG).show();
                        reasons.requestFocus();
                        return;
                    }
                    ContentReportClient.Reason reason = (ContentReportClient.Reason) selected.getTag();
                    Button send = dialog.getButton(AlertDialog.BUTTON_POSITIVE);
                    send.setEnabled(false);
                    send.setText(R.string.report_sending);
                    contentReports.send(responseText, reason, comment.getText().toString(), result -> {
                        if (!dialog.isShowing()) return;
                        if (result.accepted()) {
                            dialog.dismiss();
                            Toast.makeText(this, R.string.report_sent, Toast.LENGTH_LONG).show();
                        } else {
                            send.setEnabled(true);
                            send.setText(R.string.report_send);
                            Toast.makeText(this, R.string.report_error, Toast.LENGTH_LONG).show();
                            send.announceForAccessibility(getText(R.string.report_error));
                        }
                    });
                }));
        dialog.show();
    }

    private String formatEntry(HistoryStore.Entry entry) {
        String speaker = getString(entry.gemini() ? R.string.speaker_gemini : R.string.speaker_user);
        return getString(R.string.transcript_line, speaker, entry.text());
    }

    private <T> void load(Callable<T> read, Consumer<T> success, Runnable failure) {
        load(storage, read, success, failure);
    }

    private <T> void load(ExecutorService worker, Callable<T> read, Consumer<T> success, Runnable failure) {
        int generation = screenGeneration;
        worker.execute(() -> {
            try {
                T result = read.call();
                main.post(() -> {
                    if (!destroyed && generation == screenGeneration) success.accept(result);
                });
            } catch (Exception error) {
                main.post(() -> {
                    if (!destroyed && generation == screenGeneration) failure.run();
                });
            }
        });
    }

    private void screen(Screen destination, int title, boolean back) {
        if (voicePicker != null) voicePicker.dismiss();
        if (settingsConfirmation != null) settingsConfirmation.dismiss();
        settingsSaving = false;
        settingsDirty = null;
        capturePromptDraft = null;
        if (destination != Screen.SETTINGS) {
            promptDrafts.clear();
            discardCaptureFolderDraft();
        }
        saveSettings = null;
        starting = false;
        historyBusy = false;
        screen = destination;
        updateButton = null;
        screenGeneration++;
        page = column();
        if (Build.VERSION.SDK_INT >= 28) page.setAccessibilityPaneTitle(getText(title));
        if (back) addUpToolbar(page, this::goBack);
        scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        page.addView(scroll, new LinearLayout.LayoutParams(-1, 0, 1));
        content = column();
        content.setPadding(dp(20), dp(14), dp(20), dp(24));
        scroll.addView(content, new ScrollView.LayoutParams(-1, -2));
        applyInsets(page);
        setContentView(page);
        if (destination != Screen.CALL) {
            View heading = destination == Screen.HOME ? homeHeading() : heading(title, 30);
            LinearLayout.LayoutParams titleLayout = new LinearLayout.LayoutParams(-1, -2);
            titleLayout.topMargin = dp(4);
            titleLayout.bottomMargin = dp(12);
            content.addView(heading, titleLayout);
        }
        notice = label(0, 16);
        notice.setVisibility(View.GONE);
        notice.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        add(content, notice, 0);
    }

    private Toolbar addUpToolbar(LinearLayout parent, Runnable goUp) {
        Toolbar toolbar = new Toolbar(this);
        TypedArray style = obtainStyledAttributes(new int[]{android.R.attr.homeAsUpIndicator,
                android.R.attr.actionBarSize});
        try {
            toolbar.setNavigationIcon(style.getDrawable(0));
            toolbar.setNavigationContentDescription(R.string.navigate_up);
            toolbar.setNavigationOnClickListener(view -> goUp.run());
            parent.addView(toolbar, new LinearLayout.LayoutParams(-1, style.getDimensionPixelSize(1, dp(56))));
        } finally {
            style.recycle();
        }
        return toolbar;
    }

    private void applyInsets(View root) {
        if (Build.VERSION.SDK_INT >= 30) root.setOnApplyWindowInsetsListener((view, insets) -> {
            Insets padding = insets.getInsets(WindowInsets.Type.systemBars()
                    | WindowInsets.Type.displayCutout() | WindowInsets.Type.ime());
            view.setPadding(padding.left, padding.top, padding.right, padding.bottom);
            return insets;
        });
    }

    private LinearLayout homeHeading() {
        LinearLayout group = column();
        TextView title = heading(R.string.app_name, 30);
        TextView model = label(R.string.model_name, 18);
        model.setTextColor(PRIMARY);
        model.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        TextView description = label(R.string.home_description, 17);
        add(group, title, 0);
        add(group, model, 12);
        add(group, description, 10);
        for (TextView child : new TextView[]{title, model, description}) {
            child.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        }
        group.setContentDescription(title.getText() + "\n" + model.getText() + "\n" + description.getText());
        group.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_YES);
        if (Build.VERSION.SDK_INT >= 28) {
            group.setScreenReaderFocusable(true);
            group.setAccessibilityHeading(true);
        } else {
            group.setFocusable(true);
        }
        return group;
    }

    private void pinActions(LinearLayout actions, boolean atTop) {
        actions.setPadding(dp(20), dp(6), dp(20), dp(6));
        actions.setBackgroundColor(0xfff5f8f5);
        page.addView(actions, atTop ? page.indexOfChild(scroll) : page.getChildCount(),
                new LinearLayout.LayoutParams(-1, -2));
    }

    private LinearLayout dialogField(View field) {
        LinearLayout wrapper = column();
        wrapper.setPadding(dp(20), dp(8), dp(20), dp(4));
        add(wrapper, field, 0);
        return wrapper;
    }

    private void setNotice(int message) {
        if (message == 0) {
            notice.setVisibility(View.GONE);
        } else {
            notice.setVisibility(View.VISIBLE);
            notice.setText(message);
        }
    }

    private void textIfChanged(TextView view, int resource) {
        CharSequence value = getText(resource);
        if (!value.toString().contentEquals(view.getText())) view.setText(value);
    }

    private LinearLayout column() {
        LinearLayout layout = new LinearLayout(this);
        layout.setOrientation(LinearLayout.VERTICAL);
        return layout;
    }

    private TextView label(int text, int size) {
        TextView label = new TextView(this);
        label.setTextSize(size);
        label.setTextColor(INK);
        if (text != 0) label.setText(text);
        return label;
    }

    private TextView heading(int text, int size) {
        return heading(getText(text), size);
    }

    private TextView heading(CharSequence text, int size) {
        TextView title = label(0, size);
        title.setText(text);
        title.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        if (Build.VERSION.SDK_INT >= 28) title.setAccessibilityHeading(true);
        return title;
    }

    private Button button(int text, ButtonStyle style, Runnable action) {
        Button button = new Button(this);
        if (text != 0) button.setText(text);
        if (action != null) button.setOnClickListener(view -> action.run());
        button.setAllCaps(false);
        button.setTextSize(17);
        button.setMinHeight(dp(56));
        button.setPadding(dp(16), dp(10), dp(16), dp(10));
        button.setTextColor(style == ButtonStyle.SECONDARY ? INK : Color.WHITE);
        int background = switch (style) {
            case PRIMARY -> PRIMARY;
            case SECONDARY -> SUBTLE;
            case DANGER -> DANGER;
        };
        button.setBackgroundTintList(new ColorStateList(
                new int[][]{new int[]{-android.R.attr.state_enabled}, new int[0]},
                new int[]{0xffa6aea9, background}));
        return button;
    }

    private RadioButton lens(int text) {
        RadioButton radio = new RadioButton(this);
        radio.setId(View.generateViewId());
        radio.setText(text);
        radio.setTextColor(INK);
        radio.setTextSize(17);
        radio.setMinHeight(dp(48));
        return radio;
    }

    private void add(LinearLayout parent, View view, int topMargin) {
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(-1, -2);
        params.topMargin = dp(topMargin);
        parent.addView(view, params);
    }

    private int dp(int value) {
        return Math.round(value * getResources().getDisplayMetrics().density);
    }
}
