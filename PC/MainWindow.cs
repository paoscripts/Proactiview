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
    private bool transferringBackup;
    private Window? dialog;
    private Action? back;
    private Action? escape;
    private CallOutput? output;
    private LiveCall? activeCall;
    private GlobalCallShortcuts? globalCallShortcuts;
    private Conversation? pendingConversation;
    private bool pendingFavorites;

    public MainWindow(bool startCall, LocalStore? store = null)
    {
        this.store = store ?? new LocalStore();
        var readFailed = false;
        try { settings = this.store.ReadSettings(); }
        catch (Exception ex) when (LocalStore.IsStorageError(ex)) { readFailed = true; }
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
        var start = Button("start_call", () => StartConversation());
        var settingsButton = Button("settings", () => ShowSettings());
        var hasKey = settings.HasAnyKey;
        if (hasKey) content.Children.Add(start);
        content.Children.Add(Button("history", () => ShowHistory(false)));
        content.Children.Add(Button("favorites", () => ShowHistory(true)));
        content.Children.Add(settingsButton);
        content.Children.Add(Button("capture_open", OpenCaptures));
        content.Children.Add(Button("help", ShowHelp));
        Display(Scroll(content), hasKey ? start : settingsButton, null);
        escape = null;
        if (releaseNotesPending) ShowWhatsNew(true);
    }

    private void ShowHelp()
    {
        ShowInformation(strings["help"], strings["help_voice_examples"], ShowHome, Button("whats_new", () => ShowWhatsNew(false)));
    }

    private void ShowWhatsNew(bool automatic)
    {
        ShowInformation(strings.Format("whats_new_version", ReleaseUpdater.CurrentVersion),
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

    private void StartConversation(Conversation? previous = null, bool favorites = false, bool? useOpenAi = null,
        LiveCall.MediaState? media = null, bool allowFallback = true, bool? continuing = null,
        bool? echoProtection = null)
    {
        if (activeCall is not null) return;
        var callSettings = settings with
        {
            WindowsLiveProvider = (useOpenAi ?? settings.AvailableModelIsOpenAi) ? OpenAiLiveProtocol.Provider : null,
            EchoProtection = echoProtection ?? settings.EchoProtection
        };
        var key = callSettings.CallKey;
        if (key.Length == 0)
        {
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
            Announce("call_audio_error");
            return;
        }
        preview.Stop();
        outputIdle.Stop();
        var instruction = settings.UsesOpenAi
            ? settings.OpenAiSystemInstruction ?? strings["assistant_instruction"]
            : settings.Prompts.GetValueOrDefault(strings.Language) ?? strings["assistant_instruction"];
        var call = new LiveCall(Dispatcher, store, callSettings, output, key, instruction, previous,
            new WindowInteropHelper(this).Handle, media);
        activeCall = call;
        ShowCall(call, continuing ?? previous is not null, favorites, allowFallback);
        _ = call.RunAsync();
    }

    private void ShowCall(LiveCall call, bool continuing, bool favorites, bool allowFallback)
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
        var actions = new WrapPanel();
        var end = Button("call_end", () => call.End());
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
        if (settings.HasBothKeys)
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
        controls.Children.Add(echoProtection);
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
        layout.Children.Add(composer);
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
            if (settings.HasBothKeys && (switchRequested || (allowFallback && message == "call_quota_error")))
            {
                StartConversation(call.Conversation, favorites, !openAi, call.Media, allowFallback: switchRequested && allowFallback,
                    continuing: continuing, echoProtection: call.EchoProtection);
                SetStatus(strings["model_switched"] + " " + (!openAi ? OpenAiLiveProtocol.Name : strings["model_name"]));
                return;
            }
            outputIdle.Start();
            if (continuing && !returnHome) ShowConversation(call.Conversation, favorites);
            else ShowHome();
            SetStatus(string.Join(" ", new[] { message == "call_ended" ? "" : strings.ForProvider(message, openAi),
                saveFailed ? strings["history_error"] : "" }.Where(text => text.Length != 0)));
        };

        Display(layout, microphone, null, () =>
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
