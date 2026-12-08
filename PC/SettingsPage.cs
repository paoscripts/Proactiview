using Microsoft.Win32;
using System.Globalization;
using System.IO;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;

namespace Proactiview;

internal sealed partial class MainWindow
{
    private sealed record Choice(string Value, string Label)
    {
        public override string ToString() => Label;
    }

    private void ShowSettings(bool focusKey = false)
    {
        var content = Column();
        content.Children.Add(Heading(strings["settings"]));
        var goBack = Button("back");
        content.Children.Add(goBack);
        content.Children.Add(Heading(strings["api_settings"], false));
        var key = KeyEditor();
        key.Text = settings.ApiKey;
        content.Children.Add(key);
        var links = new WrapPanel();
        links.Children.Add(Button("get_api_key", () => OpenUrl("https://aistudio.google.com/apikey")));
        links.Children.Add(Button("open_billing", () => OpenUrl("https://aistudio.google.com/billing")));
        content.Children.Add(links);
        content.Children.Add(Heading(strings["voice_heading"], false));
        var selectedVoice = settings.Voice;
        var voiceButton = Button("voice_heading");
        SetButtonText(voiceButton, strings.Format("voice_button", VoiceLabel(selectedVoice)));
        content.Children.Add(voiceButton);
        var languages = new[] { new Choice("", strings["system_language"]) }.Concat(Strings.Languages.Select(language =>
            new Choice(language, CultureInfo.GetCultureInfo(language).NativeName)));
        var languagePicker = Picker("language", languages, settings.Language);
        content.Children.Add(FieldLabel(strings["language"], languagePicker));
        content.Children.Add(languagePicker);

        var prompts = new Dictionary<string, string>(settings.Prompts);
        var promptStrings = strings;
        voiceButton.Click += (_, _) => ChooseVoice();
        var prompt = new TextBox
        {
            AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            MaxLength = 30_000, Height = 142, Padding = new Thickness(6), Margin = new Thickness(0, 0, 0, 4)
        };
        AutomationProperties.SetName(prompt, strings["system_prompt"]);
        content.Children.Add(FieldLabel(strings["system_prompt"], prompt));
        content.Children.Add(prompt);
        content.Children.Add(Button("reset_system_prompt", () => prompt.Text = promptStrings["assistant_instruction"]));
        ReadPrompt();
        languagePicker.SelectionChanged += (_, _) =>
        {
            if (languagePicker.SelectedItem is not Choice choice) return;
            CapturePrompt();
            promptStrings = new Strings(choice.Value);
            ReadPrompt();
        };

        var echo = new CheckBox
        {
            Content = strings["echo_protection"], IsChecked = settings.EchoProtection,
            Margin = new Thickness(0, 12, 0, 4)
        };
        AutomationProperties.SetHelpText(echo, strings["echo_protection_info"]);
        echo.Checked += (_, _) => PlayToggle(true);
        echo.Unchecked += (_, _) => PlayToggle(false);
        content.Children.Add(echo);
        content.Children.Add(new TextBlock
        {
            Text = strings["echo_protection_info"], TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 10)
        });
        var enterActions = new HashSet<Button> { voiceButton };
        var callShortcuts = EditCallShortcuts(content, enterActions);
        var captureFolder = settings.CaptureFolder;
        var friendlyNames = CaptureOption("capture_friendly_names", settings.FriendlyCaptureNames);
        var dateInName = CaptureOption("capture_date_name", settings.CaptureNameDateTime);
        var openFolder = Button("capture_open", OpenCaptures);
        var changeFolder = Button("capture_change", ChangeCaptures);
        var resetFolder = Button("capture_default", () =>
        {
            captureFolder = null;
            Announce("capture_folder_selected");
        });
        foreach (var button in new[] { openFolder, changeFolder, resetFolder })
        {
            content.Children.Add(button);
            enterActions.Add(button);
        }
        var saved = Draft();
        goBack.Click += (_, _) => Leave();
        content.Children.Add(Button("shortcut_create", CreateShortcut));
        AddBackupActions(content, welcome: false, enterActions);
        var layout = new Grid();
        layout.RowDefinitions.Add(new RowDefinition());
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        layout.Children.Add(Scroll(content));
        var actions = new WrapPanel { Margin = new Thickness(0, 10, 0, 0) };
        var save = Button("save", SaveAll);
        actions.Children.Add(save);
        Grid.SetRow(actions, 1);
        layout.Children.Add(actions);
        layout.PreviewKeyDown += (_, args) =>
        {
            if (args.Key != Key.Enter || prompt.IsKeyboardFocusWithin || ReferenceEquals(args.Source, prompt)) return;
            if ((args.OriginalSource as Button ?? Keyboard.FocusedElement as Button) is { } button
                && enterActions.Contains(button))
            {
                args.Handled = true;
                if (!args.IsRepeat) button.RaiseEvent(new RoutedEventArgs(System.Windows.Controls.Button.ClickEvent));
                return;
            }
            if (languagePicker.IsDropDownOpen)
            {
                if (!args.IsRepeat) _ = Dispatcher.BeginInvoke(DispatcherPriority.Input, SaveAll);
                return;
            }
            args.Handled = true;
            if (!args.IsRepeat) SaveAll();
        };
        Display(layout, focusKey ? key : goBack, Leave, Leave);
        confirmSettingsExit = ConfirmExit;

        CheckBox CaptureOption(string keyName, bool initial)
        {
            var option = new CheckBox { Content = strings[keyName], IsChecked = initial, Margin = new Thickness(0, 4, 0, 4) };
            AutomationProperties.SetName(option, strings[keyName]);
            option.Checked += (_, _) => PlayToggle(true);
            option.Unchecked += (_, _) => PlayToggle(false);
            content.Children.Add(option);
            return option;
        }

        void OpenCaptures()
        {
            try
            {
                var folder = Directory.CreateDirectory(CallPhoto.Folder(captureFolder)).FullName;
                System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(folder) { UseShellExecute = true });
            }
            catch (Exception ex) when (LocalStore.IsStorageError(ex) || ex is System.ComponentModel.Win32Exception)
            {
                Announce("capture_folder_error");
            }
        }

        void ChangeCaptures()
        {
            try
            {
                var picker = new OpenFolderDialog { Title = strings["capture_change"], InitialDirectory = CallPhoto.Folder(captureFolder) };
                if (picker.ShowDialog(this) != true) return;
                captureFolder = picker.FolderName;
                Announce("capture_folder_selected");
            }
            catch (Exception ex) when (LocalStore.IsStorageError(ex) || ex is System.ComponentModel.Win32Exception)
            {
                Announce("capture_folder_error");
            }
        }

        void ReadPrompt()
        {
            prompt.FlowDirection = promptStrings.Culture.TextInfo.IsRightToLeft
                ? FlowDirection.RightToLeft : FlowDirection.LeftToRight;
            prompt.Language = System.Windows.Markup.XmlLanguage.GetLanguage(promptStrings.Language);
            prompt.Text = prompts.GetValueOrDefault(promptStrings.Language) ?? promptStrings["assistant_instruction"];
        }

        void CapturePrompt()
        {
            var value = prompt.Text.Trim();
            if (value.Length == 0 || value == promptStrings["assistant_instruction"])
                prompts.Remove(promptStrings.Language);
            else
                prompts[promptStrings.Language] = value;
        }

        Settings Draft()
        {
            CapturePrompt();
            var value = NormalizeKey(key.Text);
            return settings with
            {
                ApiKey = value, Voice = selectedVoice,
                Language = (string)languagePicker.SelectedValue, EchoProtection = echo.IsChecked == true,
                Prompts = new(prompts), CallShortcuts = callShortcuts(), CaptureFolder = captureFolder,
                FriendlyCaptureNames = friendlyNames.IsChecked == true, CaptureNameDateTime = dateInName.IsChecked == true,
                WelcomeCompleted = settings.WelcomeCompleted || settings.ApiKey.Length != 0 || value.Length != 0
            };
        }

        bool IsDirty(Settings draft)
        {
            var oldShortcuts = saved.CallShortcuts ?? CallShortcuts.Defaults;
            return draft.ApiKey != saved.ApiKey || draft.Voice != saved.Voice || draft.Language != saved.Language
                || draft.EchoProtection != saved.EchoProtection || draft.CaptureFolder != saved.CaptureFolder
                || draft.FriendlyCaptureNames != saved.FriendlyCaptureNames || draft.CaptureNameDateTime != saved.CaptureNameDateTime
                || draft.Prompts.Count != saved.Prompts.Count
                || draft.Prompts.Any(prompt => saved.Prompts.GetValueOrDefault(prompt.Key) != prompt.Value)
                || CallShortcuts.Actions.Any(action => oldShortcuts.For(action) != draft.CallShortcuts!.For(action));
        }

        bool SaveDraft(Settings draft)
        {
            if (!IsKeyFormat(draft.ApiKey))
            {
                Announce("key_invalid");
                key.Focus();
                return false;
            }
            if (draft.CallShortcuts?.IsValid != true)
            {
                Announce("call_shortcut_duplicate");
                return false;
            }
            var languageChanged = settings.Language != draft.Language;
            if (!SaveSettings(draft)) return false;
            if (languageChanged) strings = new Strings(settings.Language);
            return true;
        }

        void SaveAll()
        {
            var draft = Draft();
            if (!SaveDraft(draft)) return;
            var conversation = pendingConversation;
            var favorites = pendingFavorites;
            ShowHome();
            Announce("settings_saved");
            if (focusKey && draft.ApiKey.Length != 0) StartConversation(conversation, favorites);
        }

        void Leave()
        {
            if (ConfirmExit()) ShowHome();
        }

        bool ConfirmExit()
        {
            var draft = Draft();
            if (!IsDirty(draft)) return true;
            return ConfirmSettingsChanges() switch
            {
                MessageBoxResult.Yes => SaveDraft(draft),
                MessageBoxResult.No => true,
                _ => false
            };
        }

        void ChooseVoice() => ShowVoiceList(NormalizeKey(key.Text), promptStrings, selectedVoice, choice =>
        {
            selectedVoice = choice.Value;
            SetButtonText(voiceButton, strings.Format("voice_button", choice.Label));
        });
    }

    private MessageBoxResult ConfirmSettingsChanges()
    {
        var window = new Window
        {
            Owner = this, Title = strings["settings_unsaved"], Width = 480, MaxWidth = SystemParameters.WorkArea.Width,
            SizeToContent = SizeToContent.Height, WindowStartupLocation = WindowStartupLocation.CenterOwner,
            ShowInTaskbar = false, FontSize = FontSize, FlowDirection = page.FlowDirection, Language = page.Language
        };
        var content = Column();
        content.Margin = new Thickness(18);
        content.Children.Add(new TextBlock { Text = strings["settings_unsaved"], TextWrapping = TextWrapping.Wrap });
        var result = MessageBoxResult.Cancel;
        var save = Button("save", () => Accept(MessageBoxResult.Yes));
        content.Children.Add(save);
        content.Children.Add(Button("settings_discard", () => Accept(MessageBoxResult.No)));
        var cancel = Button("cancel", () => window.DialogResult = false);
        cancel.IsCancel = true;
        content.Children.Add(cancel);
        window.Content = content;
        window.Loaded += (_, _) => cancel.Focus();
        dialog = window;
        try { window.ShowDialog(); return result; }
        finally { ReleaseDialog(); }

        void Accept(MessageBoxResult choice)
        {
            result = choice;
            window.DialogResult = true;
        }
    }

    private Func<CallShortcuts> EditCallShortcuts(StackPanel parent, HashSet<Button> enterActions)
    {
        var content = Column();
        content.Visibility = Visibility.Collapsed;
        var section = Button("call_shortcuts", () =>
        {
            content.Visibility = content.Visibility == Visibility.Collapsed ? Visibility.Visible : Visibility.Collapsed;
            PlayToggle(content.Visibility == Visibility.Visible);
        });
        section.Click += (_, _) => SetButtonText(section,
            strings[content.Visibility == Visibility.Visible ? "call_shortcuts_hide" : "call_shortcuts"]);
        enterActions.Add(section);
        parent.Children.Add(section);
        parent.Children.Add(content);
        content.Children.Add(new TextBlock
        {
            Text = strings["call_shortcuts_info"], TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 8)
        });
        var shortcuts = settings.CallShortcuts ?? CallShortcuts.Defaults;
        var microphone = EditBinding("call_shortcut_microphone", "call_shortcut_microphone_global", shortcuts.Microphone);
        var camera = EditBinding("call_shortcut_camera", "call_shortcut_camera_global", shortcuts.Camera);
        var hangUp = EditBinding("call_shortcut_hangup", "call_shortcut_hangup_global", shortcuts.HangUp);
        var screen = EditBinding("call_shortcut_screen", "call_shortcut_screen_global", shortcuts.ScreenBinding);
        var photo = EditBinding("call_photo", "call_shortcut_photo_global", shortcuts.PhotoBinding);
        return () => new CallShortcuts
        {
            Microphone = microphone(), Camera = camera(), HangUp = hangUp(), ScreenShare = screen(), Photo = photo()
        };

        Func<CallShortcut> EditBinding(string actionName, string scopeName, CallShortcut initial)
        {
            var shortcut = initial;
            var change = Button(actionName);
            enterActions.Add(change);
            var global = new CheckBox
            {
                Content = strings[scopeName], IsChecked = initial.Global, Margin = new Thickness(0, 0, 0, 10)
            };
            AutomationProperties.SetName(global, strings[scopeName]);
            global.Checked += (_, _) => PlayToggle(true);
            global.Unchecked += (_, _) => PlayToggle(false);
            UpdateLabel();
            change.Click += (_, _) => CaptureShortcut(actionName, replacement =>
            {
                shortcut = replacement;
                UpdateLabel();
            });
            content.Children.Add(change);
            content.Children.Add(global);
            return () => shortcut with { Global = global.IsChecked == true };

            void UpdateLabel() => SetButtonText(change,
                strings.Format("call_shortcut_binding", strings[actionName], shortcut.Label(strings)));
        }
    }

    private void CaptureShortcut(string actionName, Action<CallShortcut> accept)
    {
        var window = new Window
        {
            Owner = this, Title = strings[actionName], Width = 480, MaxWidth = SystemParameters.WorkArea.Width,
            SizeToContent = SizeToContent.Height, WindowStartupLocation = WindowStartupLocation.CenterOwner,
            ShowInTaskbar = false, FontSize = FontSize, FlowDirection = page.FlowDirection, Language = page.Language
        };
        var content = Column();
        content.Margin = new Thickness(18);
        var instruction = strings["call_shortcut_capture"];
        content.Children.Add(new TextBlock { Text = instruction, TextWrapping = TextWrapping.Wrap });
        var feedback = new TextBlock { TextWrapping = TextWrapping.Wrap };
        AutomationProperties.SetLiveSetting(feedback, AutomationLiveSetting.Polite);
        content.Children.Add(feedback);
        var manual = new TextBox { MinHeight = 34, MaxLength = 80, Padding = new Thickness(5),
            FlowDirection = FlowDirection.LeftToRight };
        AutomationProperties.SetName(manual, strings["call_shortcut_manual"]);
        content.Children.Add(FieldLabel(strings["call_shortcut_manual"], manual));
        content.Children.Add(manual);
        var confirm = Button("save", () => Accept(CallShortcut.Parse(manual.Text)));
        confirm.IsDefault = true;
        content.Children.Add(confirm);
        var cancel = Button("cancel", () => window.DialogResult = false);
        cancel.IsCancel = true;
        AutomationProperties.SetHelpText(cancel, instruction);
        content.Children.Add(cancel);
        window.Content = content;
        window.Loaded += (_, _) => cancel.Focus();
        window.PreviewKeyDown += (_, args) =>
        {
            var key = CallShortcut.PressedKey(args);
            var modifiers = args.KeyboardDevice.Modifiers;
            if (modifiers == ModifierKeys.None && key is Key.Tab or Key.Escape or Key.Enter or Key.Space) return;
            if (modifiers == ModifierKeys.Shift && key == Key.Tab) return;
            if (manual.IsKeyboardFocusWithin && (modifiers & ModifierKeys.Windows) == 0) return;
            args.Handled = true;
            if (args.IsRepeat || CallShortcut.IsModifier(key)) return;
            var shortcut = new CallShortcut(key, modifiers);
            Accept(shortcut.IsValid ? shortcut : null);
        };
        dialog = window;
        try { window.ShowDialog(); }
        finally { ReleaseDialog(); }

        void Accept(CallShortcut? shortcut)
        {
            if (shortcut is null)
            {
                feedback.Text = strings["call_shortcut_invalid"];
                UIElementAutomationPeer.CreatePeerForElement(feedback)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
                return;
            }
            accept(shortcut.Value);
            window.DialogResult = true;
        }
    }

    private string VoiceLabel(string voice) => voice.Length == 0 ? strings["voice_default"] : voice;

    private void ShowVoiceList(string key, Strings voiceStrings, string selected, Action<Choice> select)
    {
        var window = new Window
        {
            Owner = this, Title = strings["voice_heading"], Width = 560, Height = 670,
            MaxWidth = SystemParameters.WorkArea.Width, MaxHeight = SystemParameters.WorkArea.Height,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, ShowInTaskbar = false, FontSize = FontSize,
            FlowDirection = page.FlowDirection, Language = page.Language
        };
        using var cancellation = new CancellationTokenSource();
        var panel = new DockPanel { Margin = new Thickness(18) };
        var feedback = new TextBlock { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 8) };
        AutomationProperties.SetLiveSetting(feedback, AutomationLiveSetting.Polite);
        DockPanel.SetDock(feedback, Dock.Top);
        panel.Children.Add(feedback);
        var actions = new WrapPanel { Margin = new Thickness(0, 10, 0, 0) };
        DockPanel.SetDock(actions, Dock.Bottom);
        panel.Children.Add(actions);
        var stop = Button("voice_preview_stop", preview.Stop);
        stop.IsEnabled = false;
        actions.Children.Add(stop);
        var backButton = Button("back", window.Close);
        actions.Children.Add(backButton);
        var list = new ListBox { DisplayMemberPath = nameof(Choice.Label) };
        VirtualizingStackPanel.SetVirtualizationMode(list, VirtualizationMode.Recycling);
        ScrollViewer.SetHorizontalScrollBarVisibility(list, ScrollBarVisibility.Disabled);
        AutomationProperties.SetName(list, strings["voice_heading"]);
        panel.Children.Add(list);
        window.Content = panel;
        window.PreviewKeyDown += (_, args) =>
        {
            if (args.Key != Key.Escape) return;
            args.Handled = true;
            window.Close();
        };
        var validKey = key.Length != 0 && IsKeyFormat(key);
        var standard = true;
        var sampleNumber = 0;
        window.ContentRendered += async (_, _) =>
        {
            list.Focus();
            var catalog = Array.Empty<GeminiVoices.Voice>();
            if (validKey) Report("voice_catalog_loading");
            try
            {
                catalog = await GeminiVoices.ListAsync(validKey ? key : "", voiceStrings.Culture, cancellation.Token);
                if (!cancellation.IsCancellationRequested)
                    Report(validKey && catalog.Length == 0 ? "voice_catalog_empty" : "");
            }
            catch (Exception ex) when (ex is HttpRequestException or IOException or JsonException or OperationCanceledException)
            {
                if (!cancellation.IsCancellationRequested) Report("voice_catalog_error");
            }
            if (cancellation.IsCancellationRequested) return;
            standard = catalog.Length == 0;
            var choices = new List<Choice> { new("", VoiceLabel("")) };
            if (standard) choices.AddRange(VoicePreview.Voices.Skip(1).Select(name => new Choice(name, name)));
            else choices.AddRange(catalog.Select(voice => new Choice(voice.Id, voice.Label)));
            if (choices.All(voice => voice.Value != selected)) choices.Add(new Choice(selected, VoiceLabel(selected)));
            list.ItemsSource = choices;
            list.SelectedItem = choices.First(voice => voice.Value == selected);
            list.ScrollIntoView(list.SelectedItem);
            list.SelectionChanged += (_, _) =>
            {
                if (list.SelectedItem is Choice choice)
                {
                    select(choice);
                    _ = PlaySample(choice);
                }
            };
            list.PreviewKeyDown += (_, args) =>
            {
                if (args.Key is not (Key.Enter or Key.Space) || list.SelectedItem is not Choice choice) return;
                args.Handled = true;
                if (!args.IsRepeat) _ = PlaySample(choice);
            };
        };
        window.Closed += (_, _) =>
        {
            cancellation.Cancel();
            preview.Stop();
        };
        dialog = window;
        try { window.ShowDialog(); }
        finally { ReleaseDialog(); }

        async Task PlaySample(Choice choice)
        {
            var number = ++sampleNumber;
            preview.Stop();
            var useDemo = choice.Value.Length == 0 || (standard && VoicePreview.Voices.Contains(choice.Value));
            stop.IsEnabled = true;
            try
            {
                if (!await preview.PlayAsync(choice.Value, validKey ? key : "", voiceStrings["voice_sample_text"], useDemo)
                    && !cancellation.IsCancellationRequested && sampleNumber == number) Report("key_missing");
            }
            catch (Exception ex) when (ex is HttpRequestException or IOException or JsonException or
                OperationCanceledException or NAudio.MmException or InvalidOperationException or FormatException)
            {
                if (!cancellation.IsCancellationRequested && sampleNumber == number) Report("voice_preview_error");
            }
            finally
            {
                if (!cancellation.IsCancellationRequested && sampleNumber == number) stop.IsEnabled = false;
            }
        }

        void Report(string message)
        {
            feedback.Text = message.Length == 0 ? "" : strings[message];
            feedback.Visibility = message.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
            if (message.Length != 0)
                UIElementAutomationPeer.CreatePeerForElement(feedback)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
        }
    }

    internal static bool IsKeyFormat(string value) =>
        value.All(character => char.IsAsciiLetterOrDigit(character) || character is '-' or '_' or '.' or '~');

    private TextBox KeyEditor()
    {
        var key = new TextBox
        {
            MinHeight = 34, Padding = new Thickness(5), Margin = new Thickness(0, 0, 0, 3),
            FlowDirection = FlowDirection.LeftToRight, IsUndoEnabled = false
        };
        AutomationProperties.SetName(key, strings["key_field"]);
        DataObject.AddPastingHandler(key, (_, args) =>
        {
            if ((args.DataObject.GetData(DataFormats.UnicodeText) ?? args.DataObject.GetData(DataFormats.Text)) is string text)
            {
                args.DataObject = new DataObject(DataFormats.UnicodeText, NormalizeKey(text));
                args.FormatToApply = DataFormats.UnicodeText;
            }
        });
        return key;
    }

    private static string NormalizeKey(string input)
    {
        var text = new StringBuilder(input.Length);
        foreach (var character in input.EnumerateRunes())
            if (Rune.GetUnicodeCategory(character) != UnicodeCategory.Format) text.Append(character);
        return text.ToString().Trim();
    }

    private ComboBox Picker(string key, IEnumerable<Choice> choices, string selected)
    {
        var picker = new ComboBox
        {
            ItemsSource = choices.ToArray(),
            SelectedValuePath = nameof(Choice.Value),
            MinHeight = 34,
            Margin = new Thickness(0, 0, 0, 6),
            MaxDropDownHeight = 340
        };
        picker.SelectedValue = selected;
        if (picker.SelectedIndex < 0) picker.SelectedIndex = 0;
        AutomationProperties.SetName(picker, strings[key]);
        return picker;
    }

    private string? EditText(string label, string initialText)
    {
        var editor = new TextBox
        {
            Text = initialText, MaxLength = 200, Padding = new Thickness(6), MinHeight = 36
        };
        AutomationProperties.SetName(editor, strings[label]);
        var window = new Window
        {
            Owner = this, Title = strings[label], Width = 510, MaxWidth = SystemParameters.WorkArea.Width,
            Height = 185, MaxHeight = SystemParameters.WorkArea.Height, MinHeight = 155,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, ShowInTaskbar = false, FontSize = FontSize,
            FlowDirection = page.FlowDirection, Language = page.Language
        };
        var panel = new DockPanel { Margin = new Thickness(18) };
        var actions = new WrapPanel { Margin = new Thickness(0, 10, 0, 0) };
        DockPanel.SetDock(actions, Dock.Bottom);
        panel.Children.Add(actions);
        var save = Button("save", () => window.DialogResult = true);
        save.IsDefault = true;
        actions.Children.Add(save);
        var cancel = Button("cancel", () => window.DialogResult = false);
        cancel.IsCancel = true;
        actions.Children.Add(cancel);
        panel.Children.Add(editor);
        window.Content = panel;
        window.Loaded += (_, _) =>
        {
            editor.Focus();
            editor.SelectAll();
        };
        dialog = window;
        try { return window.ShowDialog() == true ? editor.Text : null; }
        finally { ReleaseDialog(); }
    }

    private void ReleaseDialog()
    {
        dialog = null;
        if (pendingCall)
        {
            pendingCall = false;
            _ = Dispatcher.BeginInvoke(DispatcherPriority.Background, () => ActivateWindow(true));
        }
    }
}
