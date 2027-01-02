using Microsoft.Win32;
using System.Collections.ObjectModel;
using System.Globalization;
using System.IO;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Threading;

namespace Proactiview;

internal sealed partial class MainWindow
{
    private sealed record Choice(string Value, string Label)
    {
        public override string ToString() => Label;
    }

    private static string ModelName(string id) => id switch
    {
        "openai" => OpenAiLiveProtocol.Name,
        "duplex" => DuplexLive.Name,
        "live" => "Gemini Live 1",
        _ => "Gemini 4 Live"
    };

    private TextBox AddGeminiKey(StackPanel panel, string provider)
    {
        var key = KeyEditor();
        key.Text = OpenAiCredential.Read(provider == "live" ? settings.ProtectedLiveKey : settings.ProtectedDuplexKey);
        AutomationProperties.SetName(key, strings["key_field"] + " (" + ModelName(provider) + ")");
        panel.Children.Add(FieldLabel(strings["key_field"] + " (" + ModelName(provider) + ")", key));
        panel.Children.Add(key);
        var get = Button("get_api_key", () => OpenUrl("https://aistudio.google.com/apikey"));
        panel.Children.Add(get);
        key.TextChanged += (_, _) => get.Visibility = key.Text.Trim().Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        get.Visibility = key.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        return key;
    }

    private void OpenKeyPage(bool openAi) =>
        OpenUrl(openAi ? "https://platform.openai.com/api-keys" : "https://aistudio.google.com/apikey");

    private TextBox AddProviderKey(StackPanel content, bool openAi, string value)
    {
        var editor = KeyEditor();
        var label = strings.ForProvider("key_field", openAi);
        AutomationProperties.SetName(editor, label);
        content.Children.Add(FieldLabel(label, editor));
        content.Children.Add(editor);
        var get = Button("get_api_key", () => OpenKeyPage(openAi));
        var billing = Button("open_billing", () => OpenUrl(openAi
            ? "https://platform.openai.com/settings/organization/billing/overview"
            : "https://aistudio.google.com/billing"));
        SetButtonText(billing, strings.ForProvider("open_billing", openAi));
        content.Children.Add(get);
        content.Children.Add(billing);
        void Update()
        {
            var hasKey = NormalizeKey(editor.Text).Length != 0;
            get.Visibility = hasKey ? Visibility.Collapsed : Visibility.Visible;
            billing.Visibility = hasKey ? Visibility.Visible : Visibility.Collapsed;
        }
        editor.TextChanged += (_, _) => Update();
        editor.Text = value;
        Update();
        return editor;
    }

    private bool SaveCredentials(Settings draft, string openAiKey, string originalOpenAiKey, string duplexKey, string liveKey)
    {
        try
        {
            if (openAiKey != originalOpenAiKey)
                draft = draft with { ProtectedOpenAiKey = OpenAiCredential.Protect(openAiKey) };
            if (duplexKey != OpenAiCredential.Read(settings.ProtectedDuplexKey))
                draft = draft with { ProtectedDuplexKey = OpenAiCredential.Protect(duplexKey) };
            if (liveKey != OpenAiCredential.Read(settings.ProtectedLiveKey))
                draft = draft with { ProtectedLiveKey = OpenAiCredential.Protect(liveKey) };
            return SaveSettings(draft);
        }
        catch (System.Security.Cryptography.CryptographicException)
        {
            Announce("storage_error");
            return false;
        }
    }

    private void OpenCaptures()
    {
        try
        {
            var folder = Directory.CreateDirectory(CallPhoto.Folder(settings.CaptureFolder)).FullName;
            System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(folder) { UseShellExecute = true });
        }
        catch (Exception ex) when (LocalStore.IsStorageError(ex) || ex is System.ComponentModel.Win32Exception)
        {
            Announce("capture_folder_error");
        }
    }

    private TextBlock AddModelOrder(StackPanel panel, out ObservableCollection<Choice> order)
    {
        var info = new TextBlock
        {
            Text = strings["order_info"] + Environment.NewLine + strings["order_keys"],
            TextWrapping = TextWrapping.Wrap,
            Focusable = true
        };
        KeyboardNavigation.SetIsTabStop(info, true);
        panel.Children.Add(info);
        var models = new ObservableCollection<Choice>(settings.Order.Select(id => new Choice(id, ModelName(id))));
        order = models;
        var orderList = new ListBox
        {
            Margin = new Thickness(0, 6, 0, 8),
            ItemsSource = models,
            SelectedIndex = 0
        };
        AutomationProperties.SetName(orderList, strings["model_order"]);
        orderList.PreviewKeyDown += (_, args) =>
        {
            if (Keyboard.Modifiers != ModifierKeys.Shift || args.Key is not (Key.Up or Key.Down)) return;
            args.Handled = true;
            if (orderList.SelectedItem is Choice selected) Move(selected, args.Key == Key.Up ? -1 : 1);
        };
        orderList.ItemContainerGenerator.StatusChanged += (_, _) =>
        {
            foreach (var choice in models)
            {
                if (orderList.ItemContainerGenerator.ContainerFromItem(choice) is not ListBoxItem row) continue;
                var menu = new ContextMenu { FlowDirection = page.FlowDirection };
                if (models.IndexOf(choice) > 0) menu.Items.Add(MenuItem("move_up", () => Move(choice, -1)));
                if (models.IndexOf(choice) + 1 < models.Count) menu.Items.Add(MenuItem("move_down", () => Move(choice, 1)));
                row.ContextMenu = menu;
            }
        };

        void Move(Choice selected, int delta)
        {
            var index = models.IndexOf(selected);
            var next = index + delta;
            if (index < 0 || next < 0 || next >= models.Count) return;
            models.Move(index, next);
            orderList.SelectedItem = selected;
            orderList.ScrollIntoView(selected);
            // WPF can recreate the item container when its position changes.
            orderList.UpdateLayout();
            if (orderList.ItemContainerGenerator.ContainerFromItem(selected) is ListBoxItem item)
                item.Focus();
        }
        panel.Children.Add(orderList);
        return info;
    }

    private void ShowSettings(bool focusKey = false)
    {
        var content = Column();
        content.Children.Add(Heading(strings["settings"]));
        var goBack = Button("back");
        content.Children.Add(goBack);
        var modelContent = Column();
        var info = AddModelOrder(modelContent, out var order);
        var openAi = settings.UsesOpenAi;
        var duplex = settings.UsesDuplex;
        var live = settings.UsesLive;
        var originalOpenAiKey = OpenAiCredential.Read(settings.ProtectedOpenAiKey);
        var providerTabs = new TabControl { Margin = new Thickness(0, 8, 0, 12) };
        AutomationProperties.SetName(providerTabs, strings["live_model"]);
        var geminiPanel = Column();
        var openAiPanel = Column();
        var geminiTab = new TabItem { Header = ModelName("gemini"), Content = geminiPanel };
        var openAiTab = new TabItem { Header = OpenAiLiveProtocol.Name, Content = openAiPanel };
        providerTabs.Items.Add(geminiTab);
        providerTabs.Items.Add(openAiTab);
        var livePanel = Column();
        var liveTab = new TabItem { Header = ModelName("live"), Content = livePanel };
        providerTabs.Items.Add(liveTab);
        var duplexPanel = Column();
        var duplexTab = new TabItem { Header = DuplexLive.Name, Content = duplexPanel };
        providerTabs.Items.Add(duplexTab);
        providerTabs.SelectedItem = live ? liveTab : duplex ? duplexTab : openAi ? openAiTab : geminiTab;
        modelContent.Children.Add(providerTabs);
        var geminiEditor = AddProviderKey(geminiPanel, false, settings.ApiKey);
        var openAiEditor = AddProviderKey(openAiPanel, true, originalOpenAiKey);
        var promptStrings = strings;
        var liveShared = SettingsCheckBox(livePanel, "duplex_shared", settings.LiveUseGemini);
        var liveCustom = Column();
        livePanel.Children.Add(liveCustom);
        var liveEditor = AddGeminiKey(liveCustom, "live");
        var originalLive = NormalizeKey(liveEditor.Text);
        var liveVoice = settings.LiveVoice ?? "";
        Button liveVoiceButton = null!;
        liveVoiceButton = Button("voice_heading", () => ShowVoiceList(
            NormalizeKey(liveEditor.Text), promptStrings, liveVoice, false, choice =>
            {
                liveVoice = choice.Value;
                SetButtonText(liveVoiceButton, strings.Format("voice_button", choice.Label));
            }));
        liveCustom.Children.Add(liveVoiceButton);
        var liveSearch = SettingsCheckBox(liveCustom, "allow_google_search", settings.AllowLiveSearch);
        var livePrompt = settings.LiveSystemInstruction ?? strings["assistant_instruction"];
        var shared = SettingsCheckBox(duplexPanel, "duplex_shared", settings.DuplexUseGemini);
        var custom = Column();
        duplexPanel.Children.Add(custom);
        var duplexEditor = AddGeminiKey(custom, "duplex");
        var originalDuplex = NormalizeKey(duplexEditor.Text);
        var duplexVoice = settings.DuplexVoice ?? "";
        Button duplexVoiceButton = null!;
        duplexVoiceButton = Button("voice_heading", () => ShowVoiceList(
            NormalizeKey(duplexEditor.Text), promptStrings, duplexVoice, false, choice =>
            {
                duplexVoice = choice.Value;
                SetButtonText(duplexVoiceButton, strings.Format("voice_button", choice.Label));
            }));
        custom.Children.Add(duplexVoiceButton);
        var duplexSearch = SettingsCheckBox(custom, "allow_google_search", settings.AllowDuplexSearch);
        var duplexPrompt = settings.DuplexSystemInstruction ?? strings["assistant_instruction"];
        TextBox SelectedKeyEditor() => live ? liveEditor : duplex ? duplexEditor : openAi ? openAiEditor : geminiEditor;
        string OpenAiKey() => NormalizeKey(openAiEditor.Text);
        var geminiVoice = settings.Voice;
        var openAiVoice = settings.OpenAiVoice ?? "";
        Button geminiVoiceButton = null!;
        Button openAiVoiceButton = null!;
        geminiVoiceButton = Button("voice_heading", () => ChooseVoice(false, geminiVoiceButton));
        openAiVoiceButton = Button("voice_heading", () => ChooseVoice(true, openAiVoiceButton));
        geminiPanel.Children.Add(geminiVoiceButton);
        openAiPanel.Children.Add(openAiVoiceButton);
        var googleSearch = new CheckBox
        {
            Content = strings["allow_google_search"], IsChecked = settings.AllowGoogleSearch,
            Margin = new Thickness(0, 4, 0, 4)
        };
        AutomationProperties.SetName(googleSearch, (string)googleSearch.Content);
        geminiPanel.Children.Add(googleSearch);
        var openAiSearch = new CheckBox
        {
            Content = strings.ForProvider("allow_google_search", true), IsChecked = settings.AllowOpenAiSearch,
            Margin = new Thickness(0, 4, 0, 4)
        };
        AutomationProperties.SetName(openAiSearch, (string)openAiSearch.Content);
        openAiPanel.Children.Add(openAiSearch);
        var languages = new[] { new Choice("", strings["system_language"]) }.Concat(Strings.Languages.Select(language =>
            new Choice(language, Strings.LanguageCulture(language).NativeName))
            .OrderBy(choice => choice.Label, StringComparer.Create(strings.Culture, ignoreCase: true)));
        var languagePicker = Picker("language", languages, settings.Language);
        Button modelConfiguration = null!;
        modelConfiguration = Button("model_configuration", () => ShowModelConfiguration(false));
        content.Children.Add(modelConfiguration);
        content.Children.Add(FieldLabel(strings["language"], languagePicker));
        content.Children.Add(languagePicker);

        var prompts = new Dictionary<string, string>(settings.Prompts);
        var openAiInstruction = settings.OpenAiSystemInstruction ?? strings["assistant_instruction"];
        var prompt = new TextBox
        {
            AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            MaxLength = 30_000, Height = 142, Padding = new Thickness(6), Margin = new Thickness(0, 0, 0, 4)
        };
        AutomationProperties.SetName(prompt, strings["system_prompt"]);
        var promptLabel = FieldLabel(strings["system_prompt"], prompt);
        modelContent.Children.Add(promptLabel);
        modelContent.Children.Add(prompt);
        var resetPrompt = Button("reset_system_prompt", () => prompt.Text = promptStrings["assistant_instruction"]);
        modelContent.Children.Add(resetPrompt);
        prompt.TextChanged += (_, _) => UpdateReset();
        ReadPrompt();
        languagePicker.SelectionChanged += (_, _) =>
        {
            if (languagePicker.SelectedItem is not Choice choice) return;
            CapturePrompt();
            promptStrings = new Strings(choice.Value);
            ReadPrompt();
        };

        var saveHistory = SettingsCheckBox(content, "save_history", settings.SaveHistory);
        var echo = new CheckBox
        {
            Content = strings["echo_protection"], IsChecked = settings.EchoProtection,
            Margin = new Thickness(0, 12, 0, 4)
        };
        AutomationProperties.SetHelpText(echo, strings["echo_protection_info"]);
        content.Children.Add(echo);
        content.Children.Add(new TextBlock
        {
            Text = strings["echo_protection_info"], TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 10)
        });
        liveShared.Click += (_, _) => {
            if (liveShared.IsChecked == true) CapturePrompt();
            ReadPrompt();
            ShowProvider();
        };
        shared.Click += (_, _) => {
            if (shared.IsChecked == true) CapturePrompt();
            ReadPrompt();
            ShowProvider();
        };
        ShowProvider();
        providerTabs.SelectionChanged += (_, args) =>
        {
            if (args.OriginalSource != providerTabs) return;
            CapturePrompt();
            duplex = ReferenceEquals(providerTabs.SelectedItem, duplexTab);
            live = ReferenceEquals(providerTabs.SelectedItem, liveTab);
            openAi = ReferenceEquals(providerTabs.SelectedItem, openAiTab);
            ReadPrompt();
            ShowProvider();
        };
        var callShortcuts = EditCallShortcuts(content);
        var captureFolder = settings.CaptureFolder;
        var friendlyNames = SettingsCheckBox(content, "capture_friendly_names", settings.FriendlyCaptureNames);
        var dateInName = SettingsCheckBox(content, "capture_date_name", settings.CaptureNameDateTime);
        var changeFolder = Button("capture_change", ChangeCaptures);
        var resetFolder = Button("capture_default", () =>
        {
            captureFolder = null;
            Announce("capture_folder_selected");
        });
        content.Children.Add(changeFolder);
        content.Children.Add(resetFolder);
        var saved = Draft();
        goBack.Click += (_, _) => Leave();
        content.Children.Add(Button("shortcut_create", CreateShortcut));
        AddBackupActions(content, welcome: false);
        var layout = new Grid();
        layout.RowDefinitions.Add(new RowDefinition());
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        layout.Children.Add(Scroll(content));
        var actions = Column();
        actions.Margin = new Thickness(0, 10, 0, 0);
        var save = Button("save", SaveAll);
        actions.Children.Add(save);
        Grid.SetRow(actions, 1);
        layout.Children.Add(actions);
        layout.PreviewKeyDown += (_, args) =>
        {
            if (args.Key != Key.Enter) return;
            if ((args.OriginalSource as Button ?? Keyboard.FocusedElement as Button) is { } button)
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
        Display(layout, focusKey ? modelConfiguration : goBack, Leave, Leave);
        confirmSettingsExit = ConfirmExit;
        if (focusKey) _ = Dispatcher.BeginInvoke(DispatcherPriority.ContextIdle,
            () => ShowModelConfiguration(true));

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

        void ShowModelConfiguration(bool focusEditor)
        {
            var window = new Window
            {
                Owner = this, Title = strings["model_configuration"], Width = 620, Height = 720,
                MaxWidth = SystemParameters.WorkArea.Width, MaxHeight = SystemParameters.WorkArea.Height,
                WindowStartupLocation = WindowStartupLocation.CenterOwner, ShowInTaskbar = false, FontSize = FontSize,
                FlowDirection = page.FlowDirection, Language = page.Language
            };
            var panel = new DockPanel { Margin = new Thickness(18) };
            var back = Button("back", window.Close);
            DockPanel.SetDock(back, Dock.Bottom);
            panel.Children.Add(back);
            var modelScroll = Scroll(modelContent);
            panel.Children.Add(modelScroll);
            window.Content = panel;
            window.Loaded += (_, _) => (focusEditor ? (UIElement)SelectedKeyEditor() : info).Focus();
            window.PreviewKeyDown += (_, args) =>
            {
                if (args.Key != Key.Escape) return;
                args.Handled = true;
                window.Close();
            };
            dialog = window;
            try { window.ShowDialog(); }
            finally
            {
                panel.Children.Remove(modelScroll);
                modelScroll.Content = null;
                window.Content = null;
                ReleaseDialog();
                modelConfiguration.Focus();
            }
        }

        void ReadPrompt()
        {
            prompt.FlowDirection = promptStrings.Culture.TextInfo.IsRightToLeft
                ? FlowDirection.RightToLeft : FlowDirection.LeftToRight;
            prompt.Language = System.Windows.Markup.XmlLanguage.GetLanguage(promptStrings.Language);
            prompt.Text = live ? livePrompt : duplex ? duplexPrompt : openAi
                ? openAiInstruction
                : prompts.GetValueOrDefault(promptStrings.Language) ?? promptStrings["assistant_instruction"];
            UpdateReset();
        }

        void UpdateReset() => resetPrompt.Visibility = prompt.Text.Trim() == promptStrings["assistant_instruction"].Trim()
            ? Visibility.Collapsed : Visibility.Visible;

        void CapturePrompt()
        {
            var value = prompt.Text.Trim();
            if (live)
            {
                livePrompt = value.Length == 0 ? promptStrings["assistant_instruction"] : value;
                return;
            }
            if (duplex)
            {
                duplexPrompt = value.Length == 0 ? promptStrings["assistant_instruction"] : value;
                return;
            }
            if (openAi)
            {
                openAiInstruction = value.Length == 0 ? promptStrings["assistant_instruction"] : value;
                return;
            }
            if (value.Length == 0 || value == promptStrings["assistant_instruction"])
                prompts.Remove(promptStrings.Language);
            else
                prompts[promptStrings.Language] = value;
        }

        Settings Draft()
        {
            CapturePrompt();
            var geminiKey = NormalizeKey(geminiEditor.Text);
            return settings with
            {
                ApiKey = geminiKey, Voice = geminiVoice,
                WindowsLiveProvider = order[0].Value, ModelOrder = order.Select(item => item.Value).ToArray(),
                LiveVoice = liveVoice, LiveUseGemini = liveShared.IsChecked == true, AllowLiveSearch = liveSearch.IsChecked == true,
                LiveSystemInstruction = livePrompt.Trim() == promptStrings["assistant_instruction"].Trim() ? null : livePrompt.Trim(),
                SaveHistory = saveHistory.IsChecked == true,
                DuplexVoice = duplexVoice, DuplexUseGemini = shared.IsChecked == true, AllowDuplexSearch = duplexSearch.IsChecked == true,
                DuplexSystemInstruction = duplexPrompt.Trim() == promptStrings["assistant_instruction"].Trim() ? null : duplexPrompt.Trim(),
                OpenAiVoice = openAiVoice.Length == 0 ? null : openAiVoice,
                OpenAiSystemInstruction = openAiInstruction.Trim() == promptStrings["assistant_instruction"].Trim()
                    ? null : openAiInstruction.Trim(),
                Language = (string)languagePicker.SelectedValue, EchoProtection = echo.IsChecked == true,
                AllowGoogleSearch = googleSearch.IsChecked == true,
                AllowOpenAiSearch = openAiSearch.IsChecked == true,
                Prompts = new(prompts), CallShortcuts = callShortcuts(), CaptureFolder = captureFolder,
                FriendlyCaptureNames = friendlyNames.IsChecked == true, CaptureNameDateTime = dateInName.IsChecked == true,
                WelcomeCompleted = settings.WelcomeCompleted || geminiKey.Length != 0 || OpenAiKey().Length != 0 || NormalizeKey(duplexEditor.Text).Length != 0 || NormalizeKey(liveEditor.Text).Length != 0
            };
        }

        bool IsDirty(Settings draft)
        {
            var oldShortcuts = saved.CallShortcuts ?? CallShortcuts.Defaults;
            return draft.ApiKey != saved.ApiKey || draft.Voice != saved.Voice || draft.Language != saved.Language
                || draft.SaveHistory != saved.SaveHistory || draft.LiveUseGemini != saved.LiveUseGemini
                || draft.LiveVoice != saved.LiveVoice || draft.LiveSystemInstruction != saved.LiveSystemInstruction || draft.AllowLiveSearch != saved.AllowLiveSearch
                || NormalizeKey(liveEditor.Text) != originalLive
                || !draft.Order.SequenceEqual(saved.Order) || draft.DuplexUseGemini != saved.DuplexUseGemini
                || draft.DuplexVoice != saved.DuplexVoice || draft.DuplexSystemInstruction != saved.DuplexSystemInstruction || draft.AllowDuplexSearch != saved.AllowDuplexSearch
                || NormalizeKey(duplexEditor.Text) != originalDuplex || draft.OpenAiVoice != saved.OpenAiVoice
                || draft.OpenAiSystemInstruction != saved.OpenAiSystemInstruction
                || OpenAiKey() != originalOpenAiKey || draft.AllowOpenAiSearch != saved.AllowOpenAiSearch
                || draft.EchoProtection != saved.EchoProtection || draft.CaptureFolder != saved.CaptureFolder
                || draft.AllowGoogleSearch != saved.AllowGoogleSearch
                || draft.FriendlyCaptureNames != saved.FriendlyCaptureNames || draft.CaptureNameDateTime != saved.CaptureNameDateTime
                || draft.Prompts.Count != saved.Prompts.Count
                || draft.Prompts.Any(prompt => saved.Prompts.GetValueOrDefault(prompt.Key) != prompt.Value)
                || CallShortcuts.Actions.Any(action => oldShortcuts.For(action) != draft.CallShortcuts!.For(action));
        }

        bool SaveDraft(Settings draft)
        {
            var openAiKey = OpenAiKey();
            if (!IsKeyFormat(draft.ApiKey) || !IsKeyFormat(openAiKey))
            {
                var invalidOpenAi = IsKeyFormat(draft.ApiKey);
                SetStatus(strings.ForProvider("key_invalid", invalidOpenAi));
                (invalidOpenAi ? openAiEditor : geminiEditor).Focus();
                return false;
            }
            var liveKey = NormalizeKey(liveEditor.Text);
            if (!IsKeyFormat(liveKey))
            {
                SetStatus(strings["key_invalid"]);
                providerTabs.SelectedItem = liveTab;
                return false;
            }
            var duplexKey = NormalizeKey(duplexEditor.Text);
            if (!IsKeyFormat(duplexKey))
            {
                SetStatus(strings["key_invalid"]);
                providerTabs.SelectedItem = duplexTab;
                return false;
            }
            if (draft.CallShortcuts?.IsValid != true)
            {
                Announce("call_shortcut_duplicate");
                return false;
            }
            var languageChanged = settings.Language != draft.Language;
            if (!SaveCredentials(draft, openAiKey, originalOpenAiKey, duplexKey, liveKey)) return false;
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
            if (focusKey && settings.HasAnyKey) StartConversation(conversation, favorites);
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

        void ShowProvider()
        {
            liveCustom.Visibility = liveShared.IsChecked == true ? Visibility.Collapsed : Visibility.Visible;
            custom.Visibility = shared.IsChecked == true ? Visibility.Collapsed : Visibility.Visible;
            var showPrompt = (!duplex || shared.IsChecked != true) && (!live || liveShared.IsChecked != true);
            prompt.Visibility = resetPrompt.Visibility = showPrompt ? Visibility.Visible : Visibility.Collapsed;
            promptLabel.Visibility = prompt.Visibility;
            if (showPrompt) UpdateReset();
            SetButtonText(liveVoiceButton, strings.Format("voice_button", VoiceLabel(liveVoice)));
            SetButtonText(duplexVoiceButton, strings.Format("voice_button", VoiceLabel(duplexVoice)));
            SetButtonText(geminiVoiceButton, strings.Format("voice_button", VoiceLabel(geminiVoice)));
            SetButtonText(openAiVoiceButton, strings.Format("voice_button",
                OpenAiLiveProtocol.VoiceLabel(OpenAiLiveProtocol.Voice(openAiVoice))));
            AutomationProperties.SetName(prompt, live ? strings["system_prompt"] + " · " + ModelName("live")
                : duplex ? strings["system_prompt"] + " · " + DuplexLive.Name
                : strings.ForProvider("system_prompt", openAi));
        }

        void ChooseVoice(bool useOpenAi, Button button) => ShowVoiceList(
            NormalizeKey((useOpenAi ? openAiEditor : geminiEditor).Text), promptStrings,
            useOpenAi ? OpenAiLiveProtocol.Voice(openAiVoice) : geminiVoice, useOpenAi, choice =>
            {
                if (useOpenAi) openAiVoice = choice.Value;
                else geminiVoice = choice.Value;
                SetButtonText(button, strings.Format("voice_button", choice.Label));
            });
    }

    private CheckBox SettingsCheckBox(StackPanel panel, string keyName, bool initial)
    {
        var option = new CheckBox { Content = strings[keyName], IsChecked = initial, Margin = new Thickness(0, 4, 0, 4) };
        AutomationProperties.SetName(option, strings[keyName]);
        panel.Children.Add(option);
        return option;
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

    private Func<CallShortcuts> EditCallShortcuts(StackPanel parent)
    {
        var content = Column();
        content.Visibility = Visibility.Collapsed;
        var section = Button("call_shortcuts", () =>
        {
            content.Visibility = content.Visibility == Visibility.Collapsed ? Visibility.Visible : Visibility.Collapsed;
        });
        section.Click += (_, _) => SetButtonText(section,
            strings[content.Visibility == Visibility.Visible ? "call_shortcuts_hide" : "call_shortcuts"]);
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
        var disableMedia = EditBinding("call_disable_media", "call_disable_media_global", shortcuts.DisableMediaBinding);
        return () => new CallShortcuts
        {
            Microphone = microphone(), Camera = camera(), HangUp = hangUp(), ScreenShare = screen(), Photo = photo(),
            DisableMedia = disableMedia()
        };

        Func<CallShortcut> EditBinding(string actionName, string scopeName, CallShortcut initial)
        {
            var shortcut = initial;
            var change = Button(actionName);
            var global = new CheckBox
            {
                Content = strings[scopeName], IsChecked = initial.Global, Margin = new Thickness(0, 0, 0, 10)
            };
            AutomationProperties.SetName(global, strings[scopeName]);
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

    private void ShowVoiceList(string key, Strings voiceStrings, string selected, bool openAi, Action<Choice> select)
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
            if (openAi)
            {
                Populate(OpenAiLiveProtocol.VoicesFor(voiceStrings.Language)
                    .Select(name => new Choice(name, OpenAiLiveProtocol.VoiceLabel(name))).ToList());
                return;
            }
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
                if (!cancellation.IsCancellationRequested)
                {
                    store.Diagnostics.Record(DiagnosticEvent.VoiceError);
                    Report("voice_catalog_error");
                }
            }
            if (cancellation.IsCancellationRequested) return;
            standard = catalog.Length == 0;
            var choices = new List<Choice> { new("", VoiceLabel("")) };
            if (standard) choices.AddRange(VoicePreview.Voices.Skip(1).Select(name => new Choice(name, name)));
            else choices.AddRange(catalog.Select(voice => new Choice(voice.Id, voice.Label)));
            if (choices.All(voice => voice.Value != selected)) choices.Add(new Choice(selected, VoiceLabel(selected)));
            Populate(choices);
        };
        window.Closed += (_, _) =>
        {
            cancellation.Cancel();
            preview.Stop();
        };
        dialog = window;
        try { window.ShowDialog(); }
        finally { ReleaseDialog(); }

        void Populate(List<Choice> choices)
        {
            list.ItemsSource = choices;
            list.SelectedItem = choices.FirstOrDefault(voice => voice.Value == selected);
            if (list.SelectedItem != null) list.ScrollIntoView(list.SelectedItem);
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
        }

        async Task PlaySample(Choice choice)
        {
            var number = ++sampleNumber;
            preview.Stop();
            Report("");
            var useDemo = choice.Value.Length == 0 || (standard && VoicePreview.Voices.Contains(choice.Value));
            stop.IsEnabled = true;
            try
            {
                var sample = voiceStrings["voice_sample_text"];
                var played = openAi
                    ? await preview.PlayOpenAiAsync(choice.Value, validKey ? key : "", sample)
                    : await preview.PlayAsync(choice.Value, validKey ? key : "", sample, useDemo);
                if (!cancellation.IsCancellationRequested && sampleNumber == number)
                {
                    store.Diagnostics.Record(played ? DiagnosticEvent.VoicePlayback : DiagnosticEvent.MissingKey);
                    if (!played) Report("key_missing");
                }
            }
            catch (Exception ex) when (ex is HttpRequestException or IOException or InvalidDataException or JsonException or
                OperationCanceledException or NAudio.MmException or InvalidOperationException or FormatException
                or System.Net.WebSockets.WebSocketException)
            {
                if (!cancellation.IsCancellationRequested && sampleNumber == number)
                {
                    store.Diagnostics.Record(DiagnosticEvent.VoiceError);
                    Report("voice_preview_error");
                }
            }
            finally
            {
                if (!cancellation.IsCancellationRequested && sampleNumber == number) stop.IsEnabled = false;
            }
        }

        void Report(string message)
        {
            feedback.Text = message.Length == 0 ? "" : strings.ForProvider(message, openAi);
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
