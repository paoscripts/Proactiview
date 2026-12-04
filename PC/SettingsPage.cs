using System.Globalization;
using System.Text;
using System.Windows;
using System.Windows.Automation;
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

    private void ShowSettings(bool focusKey = false, bool focusSave = false)
    {
        var content = Column();
        content.Children.Add(Heading(strings["settings"]));
        var goBack = Button("back", ShowHome);
        content.Children.Add(goBack);
        content.Children.Add(Heading(strings["api_settings"], false));
        var key = KeyEditor();
        key.Text = settings.ApiKey;
        content.Children.Add(key);
        var links = new WrapPanel();
        links.Children.Add(Button("get_api_key", () => OpenUrl("https://aistudio.google.com/apikey")));
        links.Children.Add(Button("open_billing", () => OpenUrl("https://aistudio.google.com/billing")));
        content.Children.Add(links);
        var start = focusKey
            ? Button(pendingConversation is null ? "start_call" : "resume_conversation",
                () => StartConversation(pendingConversation, pendingFavorites))
            : null;

        content.Children.Add(Heading(strings["voice_heading"], false));
        var voices = Picker("voice_heading", VoicePreview.Voices.Select(value =>
            new Choice(value, value.Length == 0 ? strings["voice_default"] : value)), settings.Voice);
        content.Children.Add(voices);
        var voiceActions = new WrapPanel();
        Button? sample = null;
        sample = Button("voice_preview", () => _ = ToggleSample());
        voiceActions.Children.Add(sample);
        voices.SelectionChanged += (_, _) =>
        {
            preview.Stop();
            SetButtonText(sample, strings["voice_preview"]);
        };
        content.Children.Add(voiceActions);
        var languages = new[] { new Choice("", strings["system_language"]) }.Concat(Strings.Languages.Select(language =>
            new Choice(language, CultureInfo.GetCultureInfo(language).NativeName)));
        var languagePicker = Picker("language", languages, settings.Language);
        content.Children.Add(FieldLabel(strings["language"], languagePicker));
        content.Children.Add(languagePicker);

        var prompts = new Dictionary<string, string>(settings.Prompts);
        var promptStrings = strings;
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
        content.Children.Add(echo);
        content.Children.Add(new TextBlock
        {
            Text = strings["echo_protection_info"], TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 10)
        });
        content.Children.Add(Button("shortcut_create", CreateShortcut));
        AddBackupActions(content, welcome: false);
        var layout = new Grid();
        layout.RowDefinitions.Add(new RowDefinition());
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        layout.Children.Add(Scroll(content));
        var actions = new WrapPanel { Margin = new Thickness(0, 10, 0, 0) };
        var save = Button("save", SaveAll);
        actions.Children.Add(save);
        if (start is not null)
        {
            start.IsEnabled = key.Text.Length != 0;
            actions.Children.Add(start);
        }
        Grid.SetRow(actions, 1);
        layout.Children.Add(actions);
        layout.PreviewKeyDown += (_, args) =>
        {
            if (args.Key != Key.Enter || prompt.IsKeyboardFocusWithin || ReferenceEquals(args.Source, prompt)) return;
            if (voices.IsDropDownOpen || languagePicker.IsDropDownOpen)
            {
                if (!args.IsRepeat) _ = Dispatcher.BeginInvoke(DispatcherPriority.Input, SaveAll);
                return;
            }
            args.Handled = true;
            if (!args.IsRepeat) SaveAll();
        };
        Display(layout, focusSave ? save : focusKey ? key : goBack, ShowHome);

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

        void SaveAll()
        {
            var value = NormalizeKey(key.Text);
            if (!IsKeyFormat(value))
            {
                Announce("key_invalid");
                key.Focus();
                return;
            }
            CapturePrompt();
            var language = (string)languagePicker.SelectedValue;
            var languageChanged = settings.Language != language;
            if (!SaveSettings(settings with
            {
                ApiKey = value, Voice = (string)voices.SelectedValue,
                Language = language, EchoProtection = echo.IsChecked == true, Prompts = new(prompts),
                WelcomeCompleted = settings.WelcomeCompleted || settings.ApiKey.Length != 0 || value.Length != 0
            })) return;
            key.Text = value;
            if (start is not null) start.IsEnabled = value.Length != 0;
            if (languageChanged)
            {
                strings = new Strings(settings.Language);
                ShowSettings(focusKey, focusSave: true);
            }
            Announce("settings_saved");
        }

        async Task ToggleSample()
        {
            if (preview.IsPlaying)
            {
                preview.Stop();
                SetButtonText(sample!, strings["voice_preview"]);
                return;
            }
            var voice = (Choice)voices.SelectedItem;
            SetButtonText(sample!, strings["voice_preview_stop"]);
            try { await preview.PlayAsync(voice.Value); }
            catch (Exception ex) when (ex is System.Net.Http.HttpRequestException or
                System.IO.IOException or OperationCanceledException or NAudio.MmException or InvalidOperationException or FormatException)
            {
                if (sample!.IsLoaded) Announce("voice_preview_error");
            }
            finally
            {
                if (!preview.IsPlaying) SetButtonText(sample!, strings["voice_preview"]);
            }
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
