using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using Microsoft.Win32;

namespace Proactiview;

internal sealed partial class MainWindow
{
    private void ShowWelcome(bool startAfterSave = false)
    {
        var content = Column();
        var heading = Heading(strings["welcome_title"]);
        heading.Focusable = true;
        AutomationProperties.SetName(heading, $"{strings["welcome_title"]}. {strings["welcome_description"]}");
        content.Children.Add(heading);
        content.Children.Add(new TextBlock
        {
            Text = strings["welcome_description"], TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 12)
        });
        var key = KeyEditor();
        content.Children.Add(FieldLabel(strings["key_field"], key));
        content.Children.Add(key);
        var save = Button("save", () =>
        {
            var value = NormalizeKey(key.Text);
            if (value.Length == 0 || !IsKeyFormat(value))
            {
                Announce(value.Length == 0 ? "key_missing" : "key_invalid");
                key.Focus();
                return;
            }
            if (!SaveSettings(settings with { ApiKey = value, WelcomeCompleted = true })) return;
            ShowHome();
            if (startAfterSave) StartConversation();
        });
        var actions = new WrapPanel();
        actions.Children.Add(save);
        actions.Children.Add(Button("get_api_key", () => OpenUrl("https://aistudio.google.com/apikey")));
        content.Children.Add(actions);
        AddBackupActions(content, welcome: true);
        Display(Scroll(content), startAfterSave ? key : heading, null);
    }

    private void AddBackupActions(StackPanel content, bool welcome, HashSet<Button>? enterActions = null)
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
        AutomationProperties.SetName(includeKey, strings["backup_include_api_key"]);
        includeKey.Checked += (_, _) => PlayToggle(true);
        includeKey.Unchecked += (_, _) => PlayToggle(false);
        content.Children.Add(includeKey);
        var export = Button("backup_export", () =>
            _ = TransferBackupAsync(export: true, welcome: false, includeApiKey: includeKey.IsChecked == true));
        enterActions?.Add(export);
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
