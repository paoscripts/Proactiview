using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;

namespace Proactiview;

internal sealed partial class MainWindow : Window
{
    private readonly LocalStore store;
    private readonly ContentControl page = new()
    {
        HorizontalContentAlignment = HorizontalAlignment.Stretch,
        VerticalContentAlignment = VerticalAlignment.Stretch
    };
    private readonly TextBlock status = new() { TextWrapping = TextWrapping.Wrap, MinHeight = 24 };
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
    private CallOutput? output;
    private LiveCall? activeCall;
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
            if (args.Key == Key.System && args.SystemKey == Key.Left
                && Keyboard.Modifiers.HasFlag(ModifierKeys.Alt) && back is { } goBack)
            {
                args.Handled = true;
                goBack();
            }
        };
        Closing += ClosingApp;
        Closed += (_, _) =>
        {
            preview.Dispose();
            outputIdle.Stop();
            output?.Dispose();
        };
        ShowInitialPage();
        Loaded += (_, _) =>
        {
            if (readFailed) Announce("storage_error");
            else if (startCall) StartConversation();
        };
    }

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
        if (startCall && activeCall is null && !closingRequested && !transferringBackup) StartConversation();
    }

    private void ClosingApp(object? sender, CancelEventArgs args)
    {
        if (transferringBackup)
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
        heading.Inlines.Add(new Run("Proactiview") { FontSize = 32 });
        heading.Inlines.Add(new LineBreak());
        heading.Inlines.Add(new Run(strings["model_name"]) { FontSize = 21 });
        heading.Inlines.Add(new LineBreak());
        heading.Inlines.Add(new Run(strings["home_description"]) { FontSize = 16, FontWeight = FontWeights.Normal });
        AutomationProperties.SetName(heading, $"Proactiview. {strings["model_name"]}. {strings["home_description"]}");
        content.Children.Add(heading);
        var start = Button("start_call", () => StartConversation());
        var settingsButton = Button("settings", () => ShowSettings());
        if (settings.ApiKey.Length != 0) content.Children.Add(start);
        content.Children.Add(Button("history", () => ShowHistory(false)));
        content.Children.Add(Button("favorites", () => ShowHistory(true)));
        content.Children.Add(settingsButton);
        Display(Scroll(content), settings.ApiKey.Length != 0 ? start : settingsButton, null);
    }

    private bool NeedsWelcome => !settings.WelcomeCompleted && settings.ApiKey.Length == 0;

    private void ShowInitialPage()
    {
        if (NeedsWelcome) ShowWelcome();
        else ShowHome();
    }

    private void StartConversation(Conversation? previous = null, bool favorites = false)
    {
        if (activeCall is not null) return;
        var key = settings.ApiKey;
        if (key.Length == 0)
        {
            pendingConversation = previous;
            pendingFavorites = favorites;
            if (NeedsWelcome) ShowWelcome(startAfterSave: true);
            else ShowSettings(focusKey: true);
            Announce("key_missing");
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
        var instruction = settings.Prompts.GetValueOrDefault(strings.Language) ?? strings["assistant_instruction"];
        var call = new LiveCall(Dispatcher, store, settings, output, key, instruction, previous);
        activeCall = call;
        ShowCall(call, previous is not null, favorites);
        _ = call.RunAsync();
    }

    private void ShowCall(LiveCall call, bool continuing, bool favorites)
    {
        var layout = new DockPanel();
        var controls = Column();
        DockPanel.SetDock(controls, Dock.Top);
        layout.Children.Add(controls);
        controls.Children.Add(Heading(strings["call_heading"]));
        var actions = new WrapPanel();
        var end = Button("call_end", () => call.End());
        actions.Children.Add(end);
        var microphone = Button("mic_mute", call.ToggleMicrophone);
        var camera = Button("camera_disable", call.ToggleCamera);
        actions.Children.Add(microphone);
        actions.Children.Add(camera);
        controls.Children.Add(actions);
        var devices = new ComboBox { Margin = new Thickness(0, 4, 0, 12), MinHeight = 34, MaxDropDownHeight = 300 };
        AutomationProperties.SetName(devices, strings["camera_device"]);
        controls.Children.Add(FieldLabel(strings["camera_device"], devices));
        controls.Children.Add(devices);
        var liveTranscript = TranscriptBox("transcript_heading");
        var expander = new Expander
        {
            Header = strings["transcript_heading"],
            IsExpanded = false,
            Margin = new Thickness(0, 10, 0, 0),
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            VerticalContentAlignment = VerticalAlignment.Stretch,
            Content = liveTranscript
        };
        layout.Children.Add(expander);
        var refresh = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(240) };
        refresh.Tick += (_, _) =>
        {
            refresh.Stop();
            if (expander.IsExpanded) UpdateTranscript(liveTranscript, call.Conversation, true);
        };
        expander.Expanded += (_, _) => UpdateTranscript(liveTranscript, call.Conversation, true);
        devices.SelectionChanged += (_, _) =>
        {
            if (devices.SelectedItem is not CameraDevice device || device == call.SelectedCamera) return;
            call.SelectCamera(device);
            SaveSettings(settings with { CameraId = device.Id });
        };
        var saveFailed = false;
        call.Changed += UpdateControls;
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
            refresh.Stop();
            activeCall = null;
            outputIdle.Start();
            if (continuing) ShowConversation(call.Conversation, favorites);
            else ShowHome();
            SetStatus(strings[message] + (saveFailed ? " " + strings["history_error"] : ""));
        };

        Display(layout, end, null);
        UpdateControls();

        void UpdateControls()
        {
            SetButtonText(microphone, strings[call.MicrophoneEnabled ? "mic_mute" : "mic_unmute"]);
            SetButtonText(camera, strings[call.CameraEnabled ? "camera_disable" : "camera_enable"]);
            if (!ReferenceEquals(devices.ItemsSource, call.Cameras)) devices.ItemsSource = call.Cameras;
            devices.IsEnabled = call.Cameras.Length > 0;
            devices.SelectedItem = call.SelectedCamera;
            var message = $"{strings[call.Status]} {strings[call.MicrophoneStatus]} {strings[call.CameraStatus]}";
            if (saveFailed) message += " " + strings["history_error"];
            SetStatus(message);
        }
    }

    private TextBox TranscriptBox(string name)
    {
        var box = new TextBox
        {
            IsReadOnly = true,
            IsReadOnlyCaretVisible = true,
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Padding = new Thickness(8),
            MinHeight = 90
        };
        AutomationProperties.SetName(box, strings[name]);
        return box;
    }

    private void UpdateTranscript(TextBox box, Conversation conversation, bool follow)
    {
        var text = new StringBuilder();
        foreach (var line in conversation.Transcript)
        {
            if (text.Length > 0) text.AppendLine().AppendLine();
            text.Append(strings.Format("transcript_line", strings[line.Gemini ? "speaker_gemini" : "speaker_user"], line.Text));
        }
        var result = text.Length == 0 ? strings["transcript_empty"] : text.ToString();
        if (box.Text == result) return;
        var start = box.SelectionStart;
        var length = box.SelectionLength;
        var offset = box.VerticalOffset;
        box.Text = result;
        box.Select(Math.Min(start, result.Length), Math.Min(length, Math.Max(0, result.Length - start)));
        if (follow && !box.IsKeyboardFocusWithin) box.ScrollToEnd();
        else box.ScrollToVerticalOffset(offset);
    }

    private void Display(FrameworkElement content, UIElement first, Action? backAction)
    {
        preview.Stop();
        back = backAction;
        page.FlowDirection = strings.Culture.TextInfo.IsRightToLeft ? FlowDirection.RightToLeft : FlowDirection.LeftToRight;
        status.FlowDirection = page.FlowDirection;
        page.Language = System.Windows.Markup.XmlLanguage.GetLanguage(strings.Language);
        status.Language = page.Language;
        page.Content = content;
        SetStatus("");
        _ = Dispatcher.BeginInvoke(DispatcherPriority.Input, () => first.Focus());
    }

    private void Announce(string key) => SetStatus(strings[key]);

    private void SetStatus(string text)
    {
        if (status.Text == text) return;
        status.Text = text;
        AutomationProperties.SetName(status, text);
        if (text.Length > 0)
            UIElementAutomationPeer.CreatePeerForElement(status)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
    }

    private Button Button(string key, Action action)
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
        button.Click += (_, _) => action();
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

    private void OpenUrl(string address)
    {
        try { Process.Start(new ProcessStartInfo(address) { UseShellExecute = true }); }
        catch (Win32Exception) { Announce("no_browser"); }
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
