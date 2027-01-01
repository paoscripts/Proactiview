using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Text.Json;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;

namespace Proactiview;

internal sealed partial class MainWindow : Window
{
    private readonly LocalStore store;
    private readonly ContentControl page = new()
    {
        Focusable = false,
        IsTabStop = false,
        HorizontalContentAlignment = HorizontalAlignment.Stretch,
        VerticalContentAlignment = VerticalAlignment.Stretch
    };
    private readonly TextBlock status = new() { TextWrapping = TextWrapping.Wrap, MinHeight = 24 };
    private readonly Button updateButton;
    private readonly CancellationTokenSource updateLifetime = new();
    private ReleaseUpdater.Update? downloadedUpdate;
    private bool initialized;
    private bool checkingForUpdate;
    private DateTimeOffset checkedForUpdateAt;
    private bool releaseNotesPending;
    private readonly VoicePreview preview = new();
    private readonly DispatcherTimer outputIdle = new() { Interval = TimeSpan.FromMilliseconds(150) };
    private Strings strings;
    private Settings settings = new();
    private bool shutdown;
    private bool closingRequested;
    private bool pendingCall;
    private bool preparingReport;
    private readonly ReportMail.Composer? reportComposer;
    private bool transferringBackup;
    private Window? dialog;
    private Action? back;
    private Action? escape;
    private CallOutput? output;
    private LiveCall? activeCall;
    private GlobalCallShortcuts? globalCallShortcuts;
    private Conversation? pendingConversation;
    private bool pendingFavorites;

    public MainWindow(bool startCall, LocalStore? store = null, ReportMail.Composer? reportComposer = null)
    {
        this.reportComposer = reportComposer;
        this.store = store ?? new LocalStore();
        this.store.Diagnostics.Record(DiagnosticEvent.AppStarted);
        var readFailed = false;
        try
        {
            settings = this.store.ReadSettings();
        }
        catch (Exception ex) when (LocalStore.IsStorageError(ex))
        {
            readFailed = true;
            this.store.Diagnostics.Record(DiagnosticEvent.StorageError);
        }
        strings = new Strings(settings.Language);
        Title = "Proactiview";
        Width = 780;
        Height = 670;
        MinWidth = 440;
        MinHeight = 380;
        FontSize = 16;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        var icon = typeof(MainWindow).Assembly.GetManifestResourceStream("Proactiview.Resources.Proactiview.ico");
        if (icon is not null)
        {
            using (icon)
                Icon = new System.Windows.Media.Imaging.IconBitmapDecoder(icon,
                    System.Windows.Media.Imaging.BitmapCreateOptions.None, System.Windows.Media.Imaging.BitmapCacheOption.OnLoad)
                    .Frames.OrderByDescending(frame => frame.PixelWidth).First();
        }
        SetResourceReference(BackgroundProperty, SystemColors.WindowBrushKey);
        SetResourceReference(ForegroundProperty, SystemColors.WindowTextBrushKey);
        AutomationProperties.SetLiveSetting(status, AutomationLiveSetting.Polite);
        var root = new DockPanel { Margin = new Thickness(24), MaxWidth = 960 };
        status.Margin = new Thickness(0, 12, 0, 0);
        DockPanel.SetDock(status, Dock.Bottom);
        root.Children.Add(status);
        updateButton = Button("update_open", OpenDownloadedUpdate);
        updateButton.Visibility = Visibility.Collapsed;
        AutomationProperties.SetLiveSetting(updateButton, AutomationLiveSetting.Polite);
        DockPanel.SetDock(updateButton, Dock.Top);
        root.Children.Add(updateButton);
        root.Children.Add(page);
        Content = root;
        outputIdle.Tick += (_, _) =>
        {
            if (activeCall is not null || output?.HasPendingCues == true) return;
            outputIdle.Stop();
            output?.Stop();
            if (!closingRequested) return;
            shutdown = true;
            Close();
        };
        PreviewKeyDown += (_, args) =>
        {
            if (HandleCallShortcut(args)) args.Handled = true;
            else if (args.Key == Key.Escape && escape is { } goHome)
            {
                args.Handled = true;
                if (!args.IsRepeat) goHome();
            }
            else if ((args.OriginalSource as TranscriptView ?? Keyboard.FocusedElement as TranscriptView) is { } transcript
                && transcript.Navigate(args.Key, args.KeyboardDevice.Modifiers))
            {
                args.Handled = true;
            }
            else if (args.Key == Key.System && args.SystemKey == Key.Left
                && Keyboard.Modifiers.HasFlag(ModifierKeys.Alt) && back is { } goBack)
            {
                args.Handled = true;
                goBack();
            }
        };
        SourceInitialized += (_, _) =>
        {
            if (HwndSource.FromHwnd(new WindowInteropHelper(this).Handle) is { } source)
                globalCallShortcuts = new GlobalCallShortcuts(source, InvokeCallShortcut);
        };
        Closing += ClosingApp;
        Closed += (_, _) =>
        {
            updateLifetime.Cancel();
            updateLifetime.Dispose();
            globalCallShortcuts?.Dispose();
            sharing?.Close();
            preview.Dispose();
            outputIdle.Stop();
            output?.Dispose();
            this.store.Diagnostics.FlushAsync().GetAwaiter().GetResult();
        };
        ShowInitialPage();
        Loaded += (_, _) =>
        {
            if (initialized) return;
            initialized = true;
            CheckForUpdateIfDue();
            if (readFailed) Announce("storage_error");
            else
            {
                var previous = settings.LastRunVersion;
                releaseNotesPending = previous is null ? this.store.HasLocalData : previous != ReleaseUpdater.CurrentVersion;
                if (previous is null && !releaseNotesPending)
                    SaveSettings(settings with { LastRunVersion = ReleaseUpdater.CurrentVersion });
                if (startCall) StartConversation();
                else if (releaseNotesPending) ShowWhatsNew(true);
            }
        };
        Activated += (_, _) => CheckForUpdateIfDue();
    }

    private void CheckForUpdateIfDue()
    {
        var now = DateTimeOffset.UtcNow;
        if (checkingForUpdate || closingRequested || now - checkedForUpdateAt < TimeSpan.FromMinutes(15)) return;
        checkedForUpdateAt = now;
        _ = CheckForUpdateAsync(updateLifetime.Token);
    }

    private async Task CheckForUpdateAsync(CancellationToken cancellation)
    {
        checkingForUpdate = true;
        try
        {
            var update = await ReleaseUpdater.CheckAsync(cancellation);
            if (cancellation.IsCancellationRequested || update is null || update == downloadedUpdate) return;
            downloadedUpdate = update;
            UpdateDownloadButton();
            if (activeCall is null)
                UIElementAutomationPeer.CreatePeerForElement(updateButton)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
        }
        catch (Exception ex) when (LocalStore.IsStorageError(ex) || ex is HttpRequestException or JsonException
            or InvalidOperationException or FormatException or KeyNotFoundException or OperationCanceledException) { }
        finally { checkingForUpdate = false; }
    }

    private void UpdateDownloadButton()
    {
        updateButton.Visibility = downloadedUpdate is not null && activeCall is null ? Visibility.Visible : Visibility.Collapsed;
        if (downloadedUpdate is not null) SetButtonText(updateButton, strings.Format("update_ready", downloadedUpdate.Version));
    }

    private void OpenDownloadedUpdate()
    {
        if (downloadedUpdate is null) return;
        try
        {
            if (!File.Exists(downloadedUpdate.Path)) throw new FileNotFoundException();
            Process.Start(new ProcessStartInfo(downloadedUpdate.Path) { UseShellExecute = true });
        }
        catch (Exception ex) when (LocalStore.IsStorageError(ex) || ex is Win32Exception)
        {
            Announce("update_open_error");
        }
    }

    private Func<bool>? confirmSettingsExit;

    public void ActivateWindow(bool startCall)
    {
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        if (dialog is not null)
        {
            pendingCall |= startCall;
            dialog.Activate();
            return;
        }
        Activate();
        if (startCall && activeCall is null && !closingRequested && !transferringBackup)
        {
            if (confirmSettingsExit?.Invoke() == false) return;
            StartConversation();
        }
    }

    private void ClosingApp(object? sender, CancelEventArgs args)
    {
        if (transferringBackup)
        {
            args.Cancel = true;
            return;
        }
        if (confirmSettingsExit?.Invoke() == false)
        {
            args.Cancel = true;
            return;
        }
        if (shutdown || (activeCall is null && output?.HasPendingCues != true)) return;
        args.Cancel = true;
        closingRequested = true;
        activeCall?.End();
        IsEnabled = false;
        outputIdle.Start();
    }

    private void ShowHome()
    {
        pendingConversation = null;
        var content = Column();
        var heading = Heading("");
        var description = strings["welcome_description"];
        heading.Inlines.Add(new Run("Proactiview") { FontSize = 32 });
        heading.Inlines.Add(new LineBreak());
        heading.Inlines.Add(new Run(description) { FontSize = 16, FontWeight = FontWeights.Normal });
        AutomationProperties.SetName(heading, $"Proactiview. {description}");
        content.Children.Add(heading);
        var start = StartButton(choose: false);
        var hasKey = settings.HasAnyKey;
        if (hasKey)
        {
            content.Children.Add(start);
            content.Children.Add(StartButton(choose: true));
        }
        content.Children.Add(Button("history", () => ShowHistory(false)));
        content.Children.Add(Button("favorites", () => ShowHistory(true)));
        var settingsButton = Button("settings", () => ShowSettings());
        content.Children.Add(settingsButton);
        content.Children.Add(Button("capture_open", OpenCaptures));
        content.Children.Add(Button("help", ShowHelp));
        Display(Scroll(content), hasKey ? start : settingsButton, null);
        escape = null;
        if (releaseNotesPending) ShowWhatsNew(true);
    }

    private Button StartButton(bool choose)
    {
        var save = settings.SaveHistory;
        var action = save ? "start_without_history" : "save_this_history";
        Button start = null!;
        start = Button(choose ? "choose_model" : "start_call", () => Start(save));
        start.ContextMenu = new ContextMenu { FlowDirection = page.FlowDirection };
        start.ContextMenu.Items.Add(MenuItem(action, () => Start(!save)));
        AutomationProperties.SetHelpText(start, "Shift+F10 · " + strings[action]);
        return start;

        void Start(bool keepHistory)
        {
            if (!choose)
            {
                StartConversation(Conversation.New(keepHistory));
                return;
            }
            var menu = new ContextMenu { PlacementTarget = start, FlowDirection = page.FlowDirection };
            foreach (var provider in settings.Available)
            {
                var item = new MenuItem { Header = ModelName(provider) };
                item.Click += (_, _) => StartConversation(Conversation.New(keepHistory), provider: provider);
                menu.Items.Add(item);
            }
            menu.IsOpen = true;
        }
    }

    private void ShowHelp() => ShowHelpPage(false);

    private void ShowHelpPage(bool focusReport)
    {
        var content = Column();
        content.Children.Add(Heading(strings["help_contact"]));
        var tips = Button("tips", () => ShowInformation(strings["tips"], strings["help_voice_examples"], ShowHelp));
        content.Children.Add(tips);
        content.Children.Add(Button("whats_new", () => ShowWhatsNew(false)));
        const string support = "paulinagajoch@gmail.com";
        var report = Button("help_report_problem", () => ShowReportEditor(support));
        content.Children.Add(report);
        content.Children.Add(Button("help_github", () => OpenUrl("https://github.com/paoscripts/Proactiview")));
        content.Children.Add(Button("help_telegram", () => OpenUrl("https://t.me/proactiview")));
        content.Children.Add(Heading(strings["about_app"], false));
        var version = new TextBlock
        {
            Text = strings.Format("settings_version", ReleaseUpdater.DisplayVersion(ReleaseUpdater.CurrentVersion)),
            TextWrapping = TextWrapping.Wrap, Focusable = true
        };
        KeyboardNavigation.SetIsTabStop(version, true);
        content.Children.Add(version);
        AddContact(strings.Format("settings_author", "Paulina Gajoch"), support);
        AddContact(strings["apple_credit"] + " · Kazimierz Parzych", "kazek5p@gmail.com");
        content.Children.Add(Button("back", ShowHome));
        Display(Scroll(content), focusReport ? report : tips, ShowHome);

        void AddContact(string credit, string address)
        {
            var email = Button("help_contact", () => OpenUrl("mailto:" + address, "settings_email_error"));
            SetButtonText(email, credit + Environment.NewLine + address);
            content.Children.Add(email);
        }
    }

    private void ShowReportEditor(string recipient)
    {
        var content = Column();
        content.Children.Add(Heading(strings["help_report_problem"]));
        var details = new TextBox
        {
            AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, MinLines = 5, MaxLines = 10,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(6),
            Margin = new Thickness(0, 0, 0, 8)
        };
        content.Children.Add(FieldLabel(strings["help_report_description"], details));
        AutomationProperties.SetName(details, strings["help_report_description"]);
        AutomationProperties.SetHelpText(details, strings["help_report_body"]);
        content.Children.Add(details);
        var logs = SettingsCheckBox(content, "help_report_include_logs", true);
        var mail = Button("help_report_mail");
        var cancel = Button("cancel", Leave);
        content.Children.Add(mail);
        content.Children.Add(cancel);
        var editor = Scroll(content);
        details.TextChanged += (_, _) => UpdateControls();
        logs.Checked += (_, _) => UpdateControls();
        logs.Unchecked += (_, _) => UpdateControls();
        mail.Click += async (_, _) => await PrepareAsync();
        UpdateControls();
        Display(editor, details, Leave, Leave);

        void Leave()
        {
            if (!preparingReport) ShowHelpPage(true);
        }

        void UpdateControls()
        {
            mail.IsEnabled = !preparingReport && !string.IsNullOrWhiteSpace(details.Text);
            AutomationProperties.SetHelpText(mail, logs.IsChecked == true ? strings["help_report_hint"] : "");
            logs.IsEnabled = cancel.IsEnabled = !preparingReport;
            details.IsReadOnly = preparingReport;
        }

        async Task PrepareAsync()
        {
            if (!mail.IsEnabled || preparingReport) return;
            var includeLogs = logs.IsChecked == true;
            var description = details.Text;
            var result = ReportMail.Outcome.Failed;
            preparingReport = true;
            UpdateControls();
            SetStatus("");
            try
            {
                var file = includeLogs ? await store.Diagnostics.PrepareReportAsync(settings) : null;
                if (page.Content != editor || closingRequested) return;
                var subject = $"Proactiview · Windows · {ReleaseUpdater.DisplayVersion(ReleaseUpdater.CurrentVersion)}";
                result = ReportMail.Compose(new WindowInteropHelper(this).Handle, recipient, subject,
                    description, file, reportComposer);
            }
            catch (Exception ex) when (LocalStore.IsStorageError(ex) || ex is DllNotFoundException
                or EntryPointNotFoundException or BadImageFormatException or ExternalException)
            {
                result = ReportMail.Outcome.Failed;
            }
            finally
            {
                if (includeLogs) store.Diagnostics.DeleteAttachment();
                preparingReport = false;
                UpdateControls();
            }
            if (page.Content != editor || closingRequested) return;
            if (result == ReportMail.Outcome.Completed) Leave();
            else
            {
                details.Focus();
                if (result == ReportMail.Outcome.Failed) Announce("help_report_error");
            }
        }
    }

    private void ShowWhatsNew(bool automatic)
    {
        ShowInformation(strings.Format("whats_new_version", ReleaseUpdater.DisplayVersion(ReleaseUpdater.CurrentVersion)),
            strings["release_notes"], Leave);

        void Leave()
        {
            if (!automatic)
            {
                ShowHelp();
                return;
            }
            releaseNotesPending = false;
            if (SaveSettings(settings with { LastRunVersion = ReleaseUpdater.CurrentVersion })) ShowInitialPage();
            else releaseNotesPending = true;
        }
    }

    private void ShowInformation(string title, string text, Action goBack, params Button[] actions)
    {
        var layout = new Grid();
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        layout.RowDefinitions.Add(new RowDefinition());
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        layout.Children.Add(Heading(title));

        var body = new TextBox
        {
            Text = text.ReplaceLineEndings("\r\n"), IsReadOnly = true, IsReadOnlyCaretVisible = true,
            IsUndoEnabled = false, TextWrapping = TextWrapping.Wrap, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, Padding = new Thickness(8)
        };
        AutomationProperties.SetName(body, title);
        Grid.SetRow(body, 1);
        layout.Children.Add(body);

        var footer = new WrapPanel { Margin = new Thickness(0, 12, 0, 0) };
        foreach (var action in actions) footer.Children.Add(action);
        footer.Children.Add(Button("back", goBack));
        Grid.SetRow(footer, 2);
        layout.Children.Add(footer);
        Display(layout, body, goBack, goBack);
    }

    private bool NeedsWelcome => !settings.WelcomeCompleted && !settings.HasAnyKey;

    private void ShowInitialPage()
    {
        if (NeedsWelcome) ShowWelcome();
        else ShowHome();
    }

    private void StartConversation(Conversation? previous = null, bool favorites = false, string? provider = null,
        LiveCall.MediaState? media = null, int attempts = 1, bool? continuing = null,
        bool? echoProtection = null, Conversation? original = null, LiveCall.MediaState? paused = null)
    {
        if (activeCall is not null) return;
        if (echoProtection is null)
            store.Diagnostics.Record(settings.EchoProtection ? DiagnosticEvent.ECHO_SETTING_ON : DiagnosticEvent.ECHO_SETTING_OFF);
        var callSettings = settings with
        {
            WindowsLiveProvider = provider ?? settings.Available.FirstOrDefault() ?? settings.Order[0],
            EchoProtection = echoProtection ?? settings.EchoProtection
        };
        var key = callSettings.CallKey;
        if (key.Length == 0)
        {
            store.Diagnostics.Record(DiagnosticEvent.MissingKey);
            pendingConversation = previous;
            pendingFavorites = favorites;
            if (NeedsWelcome) ShowWelcome(startAfterSave: true);
            else ShowSettings(focusKey: true);
            SetStatus(strings.ForProvider("key_missing", settings.UsesOpenAi));
            return;
        }

        try { output ??= new CallOutput(); }
        catch (Exception ex) when (ex is IOException or InvalidOperationException or ArgumentException)
        {
            store.Diagnostics.Record(DiagnosticEvent.AudioError);
            Announce("call_audio_error");
            return;
        }
        preview.Stop();
        outputIdle.Stop();
        var instruction = callSettings.UsesLive && !settings.LiveUseGemini ? settings.LiveSystemInstruction ?? strings["assistant_instruction"]
            : callSettings.UsesDuplex && !settings.DuplexUseGemini ? settings.DuplexSystemInstruction ?? strings["assistant_instruction"]
            : callSettings.UsesOpenAi
            ? settings.OpenAiSystemInstruction ?? strings["assistant_instruction"]
            : settings.Prompts.GetValueOrDefault(strings.Language) ?? strings["assistant_instruction"];
        var isContinuation = continuing ?? previous is { KeepHistory: true };
        if (continuing is null && previous is not null && previous.Transcript.Count != 0)
        {
            original = previous;
            previous = previous with { KeepHistory = settings.SaveHistory };
        }
        var call = new LiveCall(Dispatcher, store, callSettings, output, key, instruction, previous,
            new WindowInteropHelper(this).Handle, media, original, paused);
        activeCall = call;
        ShowCall(call, isContinuation && original is not null, favorites, attempts, media != null);
        _ = call.RunAsync();
    }

    private void ShowCall(LiveCall call, bool continuing, bool favorites, int attempts, bool switched)
    {
        var openAi = call.UsesOpenAi;
        var switchRequested = false;
        var shortcuts = settings.CallShortcuts ?? CallShortcuts.Defaults;
        var unavailable = globalCallShortcuts?.Register(shortcuts)
            ?? CallShortcuts.Actions.Where(action => shortcuts.For(action).Global).ToList();
        var shortcutNotice = unavailable.Count == 0 ? "" : strings.Format("call_shortcut_global_unavailable",
            string.Join(", ", unavailable.Select(action => shortcuts.For(action).Label(strings))));
        var layout = new Grid();
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        layout.RowDefinitions.Add(new RowDefinition());
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        var controls = Column();
        layout.Children.Add(controls);
        var model = new TextBlock
        {
            Text = strings.Format("talking_to", ModelName(call.Provider)),
            TextWrapping = TextWrapping.Wrap, Focusable = true, Margin = new Thickness(0, 0, 0, 6)
        };
        KeyboardNavigation.SetIsTabStop(model, true);
        controls.Children.Add(model);
        var actions = new WrapPanel();
        var end = Button("call_end", () => call.End());
        var historyAction = call.Conversation.KeepHistory ? "end_without_history" : "end_with_history";
        end.ContextMenu = new ContextMenu { FlowDirection = page.FlowDirection };
        end.ContextMenu.Items.Add(MenuItem(historyAction, call.EndWithAlternateHistory));
        AutomationProperties.SetHelpText(end, "Shift+F10 · " + strings[historyAction]);
        var microphone = Button("mic_mute", call.ToggleMicrophone);
        var camera = Button("camera_disable", call.ToggleCamera);
        var photo = Button("call_photo", () => _ = call.TakePhotoAsync());
        var screen = Button("screen_share_start", call.ToggleScreenShare);
        AutomationProperties.SetAcceleratorKey(microphone, shortcuts.Microphone.Label(strings));
        AutomationProperties.SetAcceleratorKey(camera, shortcuts.Camera.Label(strings));
        AutomationProperties.SetAcceleratorKey(photo, shortcuts.PhotoBinding.Label(strings));
        AutomationProperties.SetAcceleratorKey(end, shortcuts.HangUp.Label(strings));
        AutomationProperties.SetAcceleratorKey(screen, shortcuts.ScreenBinding.Label(strings));
        actions.Children.Add(microphone);
        actions.Children.Add(camera);
        actions.Children.Add(photo);
        actions.Children.Add(screen);
        var available = settings.Available;
        if (available.Length > 1)
            actions.Children.Add(Button("switch_model", () =>
            {
                switchRequested = true;
                call.End();
            }));
        controls.Children.Add(actions);
        var echoProtection = new CheckBox { Content = strings["echo_protection"], IsChecked = call.EchoProtection,
            Margin = new Thickness(0, 4, 0, 4) };
        echoProtection.Checked += (_, _) => call.EchoProtection = true;
        echoProtection.Unchecked += (_, _) => call.EchoProtection = false;
        if (call.Provider != "duplex") controls.Children.Add(echoProtection);
        var devices = new ComboBox { Margin = new Thickness(0, 4, 0, 12), MinHeight = 34, MaxDropDownHeight = 300 };
        AutomationProperties.SetName(devices, strings["camera_device"]);
        controls.Children.Add(devices);
        var liveTranscript = new TranscriptView(strings["transcript_heading"]);
        var expander = new Expander
        {
            Header = strings["transcript_heading"],
            IsExpanded = false,
            Margin = new Thickness(0, 10, 0, 0),
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            VerticalContentAlignment = VerticalAlignment.Stretch,
            Content = liveTranscript
        };
        Grid.SetRow(expander, 1);
        layout.Children.Add(expander);
        var composer = Column();
        composer.Margin = new Thickness(0, 10, 0, 0);
        var message = new TextBox { MinHeight = 34, Padding = new Thickness(6), VerticalContentAlignment = VerticalAlignment.Center };
        var messageLabel = strings["call_message"];
        AutomationProperties.SetName(message, messageLabel);
        composer.Children.Add(FieldLabel(messageLabel, message));
        composer.Children.Add(message);
        var send = Button("call_message_send");
        composer.Children.Add(send);
        Grid.SetRow(composer, 2);
        if (call.Provider != "duplex") layout.Children.Add(composer);
        Grid.SetRow(end, 3);
        layout.Children.Add(end);
        var sending = false;
        var sendFailed = false;
        var saveFailed = false;
        var returnHome = false;
        var announceShortcutNotice = shortcutNotice.Length != 0;
        send.Click += async (_, _) => await SendMessageAsync();
        message.KeyDown += async (_, args) =>
        {
            if (args.Key != Key.Enter || args.KeyboardDevice.Modifiers != ModifierKeys.None) return;
            args.Handled = true;
            if (!args.IsRepeat) await SendMessageAsync();
        };
        message.TextChanged += (_, _) =>
        {
            if (sendFailed)
            {
                sendFailed = false;
                UpdateControls();
            }
            else UpdateSendButton();
        };
        var refresh = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(240) };
        refresh.Tick += (_, _) =>
        {
            refresh.Stop();
            if (expander.IsExpanded) liveTranscript.ShowTranscript(call.Conversation, strings, follow: true);
        };
        expander.Expanded += (_, _) =>
        {
            liveTranscript.ShowTranscript(call.Conversation, strings, follow: true);
            PlayTranscriptToggle(true);
        };
        expander.Collapsed += (_, _) => PlayTranscriptToggle(false);
        devices.SelectionChanged += (_, _) =>
        {
            if (devices.SelectedItem is not CameraDevice device || device == call.SelectedCamera) return;
            call.SelectCamera(device);
            SaveSettings(settings with { CameraId = device.Id });
        };
        call.Changed += UpdateControls;
        call.PhotoNotice += Announce;
        call.TranscriptChanged += () =>
        {
            if (expander.IsExpanded && !refresh.IsEnabled) refresh.Start();
        };
        call.SavingFailed += () =>
        {
            saveFailed = true;
            UpdateControls();
        };
        call.Ended += message =>
        {
            globalCallShortcuts?.Unregister();
            refresh.Stop();
            activeCall = null;
            var failure = message is "call_network_error" or "call_timeout" or "call_api_error"
                or "call_quota_error" or "call_closed" or "openai_runtime_required";
            var tried = call.HadConnection ? 1 : attempts;
            if (available.Length > 1 && (switchRequested || (failure && tried < available.Length)))
            {
                store.Diagnostics.Record(switchRequested ? DiagnosticEvent.SwitchModel : DiagnosticEvent.AutomaticSwitch);
                var next = available[(Array.IndexOf(available, call.Provider) + 1) % available.Length];
                StartConversation(call.Conversation, favorites, next, call.Media, switchRequested ? 1 : tried + 1,
                    continuing: continuing, echoProtection: call.EchoProtection,
                    original: call.OriginalConversation, paused: call.PausedMedia);
                return;
            }
            outputIdle.Start();
            if (continuing && !returnHome)
                ShowConversation(call.Conversation.KeepHistory ? call.Conversation : call.OriginalConversation!, favorites);
            else ShowHome();
            SetStatus(string.Join(" ", new[] { message == "call_ended" ? "" : strings.ForProvider(message, openAi),
                saveFailed ? strings["history_error"] : "" }.Where(text => text.Length != 0)));
        };

        Display(layout, model, null, () =>
        {
            returnHome = true;
            call.End();
        });
        UpdateControls();

        void UpdateControls()
        {
            SetButtonText(microphone, strings[call.MicrophoneEnabled ? "mic_mute" : "mic_unmute"]);
            SetButtonText(camera, strings[call.CameraEnabled ? "camera_disable" : "camera_enable"]);
            SetButtonText(screen, strings[call.SharingScreen ? "screen_share_stop" : "screen_share_start"]);
            photo.IsEnabled = call.CanTakePhoto;
            UpdateSendButton();
            if (!ReferenceEquals(devices.ItemsSource, call.Cameras)) devices.ItemsSource = call.Cameras;
            devices.IsEnabled = call.Cameras.Length > 0 && !call.SharingScreen;
            devices.SelectedItem = call.SelectedCamera;
            var messages = new List<string>();
            if (switched && call.HadConnection)
            {
                messages.Add(strings["model_switched"] + ". " + ModelName(call.Provider));
                switched = false;
            }
            if (call.HasMicrophoneError) messages.Add(strings["mic_error"]);
            if (call.VideoError is { } videoError) messages.Add(strings[videoError]);
            if (announceShortcutNotice)
            {
                messages.Add(shortcutNotice);
                announceShortcutNotice = false;
            }
            if (saveFailed) messages.Add(strings["history_error"]);
            if (sendFailed) messages.Add(strings["call_message_error"]);
            SetStatus(string.Join(" ", messages));
        }

        void UpdateSendButton() =>
            send.IsEnabled = !sending && call.CanSendText && !string.IsNullOrWhiteSpace(message.Text);

        async Task SendMessageAsync()
        {
            if (!send.IsEnabled) return;
            sending = true;
            message.IsReadOnly = true;
            UpdateSendButton();
            var sent = await call.SendTextAsync(message.Text.Trim());
            if (activeCall != call) return;
            sending = false;
            message.IsReadOnly = false;
            sendFailed = !sent;
            if (sent) message.Clear();
            UpdateControls();
            if (composer.IsKeyboardFocusWithin) message.Focus();
        }
    }

    private bool HandleCallShortcut(KeyEventArgs args)
    {
        if (activeCall is null) return false;
        var key = CallShortcut.PressedKey(args);
        var modifiers = args.KeyboardDevice.Modifiers;
        var shortcuts = settings.CallShortcuts ?? CallShortcuts.Defaults;
        foreach (var action in CallShortcuts.Actions)
        {
            var shortcut = shortcuts.For(action);
            if (key != shortcut.Key || modifiers != shortcut.Modifiers) continue;
            if (!args.IsRepeat && globalCallShortcuts?.IsRegistered(action) != true) InvokeCallShortcut(action);
            return true;
        }
        return false;
    }

    private void InvokeCallShortcut(CallAction action)
    {
        if (activeCall is not { } call) return;
        switch (action)
        {
            case CallAction.Microphone: call.ToggleMicrophone(); break;
            case CallAction.Camera: call.ToggleCamera(); break;
            case CallAction.HangUp: call.End(); break;
            case CallAction.ScreenShare: call.ToggleScreenShare(); break;
            case CallAction.TakePhoto: _ = call.TakePhotoAsync(); break;
            case CallAction.DisableMedia: call.DisableMedia(); break;
        }
    }

    private void Display(FrameworkElement content, UIElement first, Action? backAction, Action? escapeAction = null)
    {
        preview.Stop();
        confirmSettingsExit = null;
        back = backAction;
        escape = escapeAction ?? ShowHome;
        page.FlowDirection = strings.Culture.TextInfo.IsRightToLeft ? FlowDirection.RightToLeft : FlowDirection.LeftToRight;
        status.FlowDirection = page.FlowDirection;
        page.Language = System.Windows.Markup.XmlLanguage.GetLanguage(strings.Language);
        status.Language = page.Language;
        page.Content = content;
        UpdateDownloadButton();
        SetStatus("");
        _ = Dispatcher.BeginInvoke(DispatcherPriority.Input, () => first.Focus());
    }

    private void Announce(string key) => SetStatus(strings[key]);

    private void PlayTranscriptToggle(bool expanded)
    {
        if (activeCall is null || output is null) return;
        try
        {
            output.Start();
            output.Play(expanded ? Cue.Enable : Cue.Disable);
        }
        catch (Exception ex) when (ex is IOException or InvalidOperationException or ArgumentException or NAudio.MmException) { }
    }

    private void SetStatus(string text)
    {
        if (status.Text == text) return;
        status.Text = text;
        AutomationProperties.SetName(status, text);
        if (text.Length > 0)
            UIElementAutomationPeer.CreatePeerForElement(status)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
    }

    private Button Button(string key, Action? action = null)
    {
        var button = new Button
        {
            HorizontalAlignment = HorizontalAlignment.Left,
            Padding = new Thickness(13, 6, 13, 6),
            Margin = new Thickness(0, 4, 8, 8),
            MinHeight = 38,
            MaxWidth = 510
        };
        SetButtonText(button, strings[key]);
        if (action is not null) button.Click += (_, _) => action();
        return button;
    }

    private static void SetButtonText(Button button, string text)
    {
        if (AutomationProperties.GetName(button) == text) return;
        button.Content = new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center };
        AutomationProperties.SetName(button, text);
    }

    private static StackPanel Column() => new() { HorizontalAlignment = HorizontalAlignment.Stretch };

    private static ScrollViewer Scroll(FrameworkElement child) => new()
    {
        Content = child, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
        HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, Focusable = false
    };

    private static TextBlock Heading(string text, bool main = true)
    {
        var heading = new TextBlock
        {
            Text = text,
            FontSize = main ? 28 : 19,
            FontWeight = FontWeights.SemiBold,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, main ? 0 : 14, 0, 10)
        };
        AutomationProperties.SetHeadingLevel(heading, main ? AutomationHeadingLevel.Level1 : AutomationHeadingLevel.Level2);
        return heading;
    }

    private static Label FieldLabel(string name, Control target) => new()
    {
        Content = name, Target = target, Padding = new Thickness(0), Margin = new Thickness(0, 5, 0, 2)
    };

    private bool SaveSettings(Settings value)
    {
        try
        {
            store.SaveSettings(value);
            settings = value;
            return true;
        }
        catch (Exception ex) when (LocalStore.IsStorageError(ex))
        {
            store.Diagnostics.Record(DiagnosticEvent.StorageError);
            Announce("storage_error");
            return false;
        }
    }

    private void OpenUrl(string address, string error = "no_browser")
    {
        try { Process.Start(new ProcessStartInfo(address) { UseShellExecute = true }); }
        catch (Win32Exception) { Announce(error); }
    }

    private void CreateShortcut()
    {
        try
        {
            var programs = Environment.GetFolderPath(Environment.SpecialFolder.Programs);
            if (programs.Length == 0) throw new IOException("Start menu directory unavailable.");
            var shellType = Type.GetTypeFromProgID("WScript.Shell", throwOnError: true)!;
            dynamic shell = Activator.CreateInstance(shellType)!;
            var executable = Environment.ProcessPath!;
            var file = Path.Combine(programs, "Proactiview – " + strings["shortcut_short"] + ".lnk");
            dynamic shortcut = shell.CreateShortcut(file);
            shortcut.TargetPath = executable;
            shortcut.WorkingDirectory = Path.GetDirectoryName(executable);
            shortcut.Arguments = "--call";
            shortcut.Description = strings["start_call"];
            shortcut.Save();
            Announce("shortcut_created");
        }
        catch (Exception ex) when (ex is COMException or IOException or UnauthorizedAccessException)
        {
            Announce("shortcut_error");
        }
    }
}
