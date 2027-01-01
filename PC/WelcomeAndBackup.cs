using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Documents;
using Microsoft.Win32;

namespace Proactiview;

internal sealed partial class MainWindow
{
    private void ShowWelcome(bool startAfterSave = false)
    {
        var content = Column();
        var title = strings["welcome_title"];
        var description = strings["welcome_description"];
        var heading = Heading(title);
        heading.Focusable = true;
        heading.Inlines.Add(new LineBreak());
        heading.Inlines.Add(new Run(description) { FontSize = 16, FontWeight = FontWeights.Normal });
        AutomationProperties.SetName(heading, $"{title}. {description}");
        content.Children.Add(heading);
        AddModelOrder(content, out var order);
        var originalOpenAiKey = settings.KeyFor(true);
        var gemini = AddProviderKey(content, false, settings.ApiKey);
        var openAi = AddProviderKey(content, true, originalOpenAiKey);
        var liveShared = SettingsCheckBox(content, "duplex_shared", settings.LiveUseGemini);
        var liveSharedLabel = ModelName("live") + ". " + strings["duplex_shared"];
        liveShared.Content = new TextBlock { Text = liveSharedLabel, TextWrapping = TextWrapping.Wrap };
        AutomationProperties.SetName(liveShared, liveSharedLabel);
        var liveCustom = Column();
        content.Children.Add(liveCustom);
        var live = AddGeminiKey(liveCustom, "live");
        void UpdateLive() => liveCustom.Visibility = liveShared.IsChecked == true ? Visibility.Collapsed : Visibility.Visible;
        liveShared.Click += (_, _) => UpdateLive();
        UpdateLive();
        var shared = SettingsCheckBox(content, "duplex_shared", settings.DuplexUseGemini);
        var sharedLabel = DuplexLive.Name + ". " + strings["duplex_shared"];
        shared.Content = new TextBlock { Text = sharedLabel, TextWrapping = TextWrapping.Wrap };
        AutomationProperties.SetName(shared, sharedLabel);
        var custom = Column();
        content.Children.Add(custom);
        var duplex = AddGeminiKey(custom, "duplex");
        void UpdateDuplex() => custom.Visibility = shared.IsChecked == true ? Visibility.Collapsed : Visibility.Visible;
        shared.Click += (_, _) => UpdateDuplex();
        UpdateDuplex();
        var save = Button("welcome_start", () =>
        {
            var geminiKey = NormalizeKey(gemini.Text);
            var openAiKey = NormalizeKey(openAi.Text);
            var duplexKey = shared.IsChecked == true ? OpenAiCredential.Read(settings.ProtectedDuplexKey) : NormalizeKey(duplex.Text);
            var liveKey = liveShared.IsChecked == true ? OpenAiCredential.Read(settings.ProtectedLiveKey) : NormalizeKey(live.Text);
            foreach (var (editor, key) in new[] { (gemini, geminiKey), (openAi, openAiKey), (duplex, duplexKey), (live, liveKey) })
            {
                if (IsKeyFormat(key)) continue;
                Announce("key_invalid");
                editor.Focus();
                return;
            }
            if (geminiKey.Length == 0 && openAiKey.Length == 0 && (shared.IsChecked == true || duplexKey.Length == 0)
                && (liveShared.IsChecked == true || liveKey.Length == 0))
            {
                Announce("key_missing");
                var firstEditor = order[0].Value switch
                {
                    "openai" => openAi,
                    "duplex" when shared.IsChecked != true => duplex,
                    "live" when liveShared.IsChecked != true => live,
                    _ => gemini
                };
                firstEditor.Focus();
                return;
            }
            var draft = settings with
            {
                ApiKey = geminiKey,
                WindowsLiveProvider = order[0].Value,
                ModelOrder = order.Select(item => item.Value).ToArray(),
                DuplexUseGemini = shared.IsChecked == true,
                LiveUseGemini = liveShared.IsChecked == true,
                WelcomeCompleted = true
            };
            if (!SaveCredentials(draft, openAiKey, originalOpenAiKey, duplexKey, liveKey)) return;
            var conversation = pendingConversation;
            var favorites = pendingFavorites;
            ShowHome();
            if (startAfterSave) StartConversation(conversation, favorites);
        });
        var actions = new WrapPanel();
        actions.Children.Add(save);
        content.Children.Add(actions);
        AddBackupActions(content, welcome: true);
        Display(Scroll(content), startAfterSave ? gemini : heading, null);

    }

    private void AddBackupActions(StackPanel content, bool welcome)
    {
        if (!welcome)
        {
            content.Children.Add(Heading(strings["backup_heading"], false));
            content.Children.Add(new TextBlock { Text = strings["backup_notice"], TextWrapping = TextWrapping.Wrap });
        }
        content.Children.Add(Button("backup_import", () => _ = TransferBackupAsync(export: false, welcome)));
        if (welcome) return;

        var includeKey = new CheckBox
        {
            Content = strings["backup_include_api_key"], IsChecked = true, MinHeight = 32,
            VerticalContentAlignment = VerticalAlignment.Center
        };
        AutomationProperties.SetName(includeKey, (string)includeKey.Content);
        content.Children.Add(includeKey);
        var export = Button("backup_export", () =>
            _ = TransferBackupAsync(export: true, welcome: false, includeApiKey: includeKey.IsChecked == true));
        content.Children.Add(export);
    }

    private async Task TransferBackupAsync(bool export, bool welcome, bool includeApiKey = true)
    {
        if (transferringBackup) return;
        const string filter = "Proactiview (*.json)|*.json";
        FileDialog picker = export
            ? new SaveFileDialog { Filter = filter, DefaultExt = ".json", FileName = "Proactiview-backup.json" }
            : new OpenFileDialog { Filter = filter };
        picker.Title = strings[export ? "backup_export" : "backup_import"];
        transferringBackup = true;
        try
        {
            if (picker.ShowDialog(this) != true) return;
            if (!export && confirmSettingsExit?.Invoke() == false) return;
            IsEnabled = false;
            if (export)
            {
                await Task.Run(() => store.Export(picker.FileName, includeApiKey));
                Announce("backup_exported");
            }
            else
            {
                settings = await Task.Run(() => store.Import(picker.FileName));
                strings = new Strings(settings.Language);
                if (welcome) ShowInitialPage();
                else ShowSettings();
                Announce("backup_imported");
            }
        }
        catch (Exception ex) when (LocalStore.IsStorageError(ex) || ex is ArgumentException)
        {
            Announce(export ? "backup_export_error" : "backup_import_error");
        }
        finally
        {
            IsEnabled = true;
            transferringBackup = false;
        }
    }
}
