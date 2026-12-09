using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;

namespace Proactiview;

internal sealed partial class MainWindow
{
    private ShareText? sharing;

    private void ShowHistory(bool favorites, Guid? selection = null, bool selecting = false)
    {
        var heading = favorites ? "favorites" : "history";
        var layout = new DockPanel();
        var header = Column();
        header.Children.Add(Heading(strings[heading]));
        var actions = new WrapPanel();
        var goBack = Button("back", ShowHome);
        actions.Children.Add(goBack);
        header.Children.Add(actions);
        DockPanel.SetDock(header, Dock.Top);
        layout.Children.Add(header);
        Conversation[] items;
        try
        {
            items = store.ReadConversations().Where(item => !favorites || item.Favorite)
                .OrderByDescending(item => item.Updated).ToArray();
        }
        catch (Exception ex) when (LocalStore.IsStorageError(ex))
        {
            Display(layout, goBack, ShowHome);
            Announce("history_error");
            return;
        }
        if (items.Length == 0)
        {
            var empty = new TextBlock
            {
                Text = strings[favorites ? "favorites_empty" : "history_empty"], TextWrapping = TextWrapping.Wrap,
                Focusable = true
            };
            AutomationProperties.SetName(empty, empty.Text);
            layout.Children.Add(empty);
            Display(layout, empty, ShowHome);
            return;
        }
        if (selecting)
        {
            ShowHistorySelection();
            return;
        }

        var list = new ListBox { HorizontalContentAlignment = HorizontalAlignment.Stretch };
        list.SetValue(ScrollViewer.HorizontalScrollBarVisibilityProperty, ScrollBarVisibility.Disabled);
        AutomationProperties.SetName(list, strings[heading]);
        var menu = new ContextMenu { FlowDirection = page.FlowDirection };
        AutomationProperties.SetName(menu, strings["conversation_options"]);
        menu.Items.Add(MenuItem("select", () => ShowHistory(favorites, Selected()?.Id, true)));
        var favorite = MenuItem("add_favorite", () =>
        {
            if (Selected() is { } item) SetFavorites([item], !item.Favorite, item.Id);
        });
        menu.Items.Add(favorite);
        menu.Items.Add(MenuItem("rename", () =>
        {
            if (Selected() is { } item) Rename(item, favorites);
        }));
        menu.Items.Add(MenuItem("share_conversation", () =>
        {
            if (Selected() is { } item) ShareConversation(item);
        }));
        menu.Items.Add(MenuItem("delete_conversation", () =>
        {
            if (Selected() is { } item) DeleteConversations([item], favorites, false);
        }));
        menu.Opened += (_, _) =>
            favorite.Header = strings[Selected()?.Favorite == true ? "remove_favorite" : "add_favorite"];
        list.ContextMenu = menu;
        foreach (var item in items)
        {
            var row = new ListBoxItem { Tag = item, Padding = new Thickness(10, 7, 10, 7) };
            row.Content = new TextBlock { Text = HistoryLabel(item), TextWrapping = TextWrapping.Wrap };
            AutomationProperties.SetName(row, HistoryLabel(item));
            row.PreviewMouseRightButtonDown += (_, _) => row.IsSelected = true;
            row.MouseDoubleClick += (_, args) =>
            {
                if (args.ChangedButton == MouseButton.Left) ShowConversation(item, favorites);
            };
            list.Items.Add(row);
        }
        list.SelectedIndex = Math.Max(0, Array.FindIndex(items, item => item.Id == selection));
        list.PreviewKeyDown += (_, args) =>
        {
            if (args.Key == Key.Enter)
            {
                args.Handled = true;
                Open();
            }
            else if (args.Key == Key.Delete)
            {
                args.Handled = true;
                if (!args.IsRepeat && Selected() is { } item) RemoveFromList([item], bulk: false);
            }
        };
        actions.Children.Add(Button("open_conversation", Open));
        actions.Children.Add(Button("conversation_options", () =>
        {
            menu.PlacementTarget = list.SelectedItem as ListBoxItem ?? (UIElement)list;
            menu.IsOpen = true;
        }));
        layout.Children.Add(list);
        var selected = (ListBoxItem)list.SelectedItem;
        Display(layout, selected, ShowHome);
        list.Loaded += (_, _) => list.ScrollIntoView(selected);

        Conversation? Selected() => (list.SelectedItem as ListBoxItem)?.Tag as Conversation;
        void Open()
        {
            if (Selected() is { } item) ShowConversation(item, favorites);
        }

        void ShowHistorySelection()
        {
            var checkboxes = Column();
            var marked = new HashSet<Guid>();
            var done = Button("done_selecting", () => ShowHistory(favorites, selection));
            var delete = Button("delete", () => DeleteConversations(Chosen(), favorites, true));
            var markFavorite = Button(favorites ? "remove_favorite" : "add_favorite",
                () => SetFavorites(Chosen(), !favorites));
            Button[] bulkActions = [delete, markFavorite];
            actions.Children.Add(done);
            foreach (var button in bulkActions)
            {
                button.IsEnabled = false;
                actions.Children.Add(button);
            }
            CheckBox? focus = null;
            foreach (var item in items)
            {
                var name = HistoryLabel(item);
                var check = new CheckBox
                {
                    Content = new TextBlock { Text = name, TextWrapping = TextWrapping.Wrap },
                    Padding = new Thickness(3), Margin = new Thickness(0, 0, 0, 9)
                };
                AutomationProperties.SetName(check, name);
                check.Checked += (_, _) => UpdateMark(true);
                check.Unchecked += (_, _) => UpdateMark(false);
                checkboxes.Children.Add(check);
                if (focus is null || item.Id == selection) focus = check;

                void UpdateMark(bool include)
                {
                    if (include) marked.Add(item.Id);
                    else marked.Remove(item.Id);
                    foreach (var button in bulkActions) button.IsEnabled = marked.Count > 0;
                }
            }
            checkboxes.PreviewKeyDown += (_, args) =>
            {
                if (args.Key != Key.Delete) return;
                args.Handled = true;
                if (!args.IsRepeat && marked.Count > 0) RemoveFromList(Chosen(), bulk: true);
            };
            layout.Children.Add(Scroll(checkboxes));
            Display(layout, focus ?? (UIElement)done, () => ShowHistory(favorites, selection));
            return;

            Conversation[] Chosen() => items.Where(item => marked.Contains(item.Id)).ToArray();
        }

        void RemoveFromList(Conversation[] changed, bool bulk)
        {
            if (favorites) SetFavorites(changed, false);
            else DeleteConversations(changed, favorites, bulk);
        }

        void SetFavorites(Conversation[] changed, bool saveFavorite, Guid? selectedId = null)
        {
            if (TryChangeHistory(() => store.SaveConversations(changed.Select(item => item with { Favorite = saveFavorite }))))
                ShowHistory(favorites, selectedId);
        }
    }

    private string HistoryLabel(Conversation item) =>
        $"{item.Title(strings)} · {item.Updated.ToLocalTime().ToString("g", strings.Culture)}";

    private void ShowConversation(Conversation item, bool favorites)
    {
        var layout = new Grid();
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        layout.RowDefinitions.Add(new RowDefinition());
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        var heading = Heading(item.Title(strings));
        heading.MaxHeight = 88;
        layout.Children.Add(heading);
        var transcript = new TranscriptView(strings["transcript_heading"]);
        transcript.ShowTranscript(item, strings);
        Grid.SetRow(transcript, 1);
        layout.Children.Add(transcript);
        var actions = new WrapPanel { Margin = new Thickness(0, 10, 0, 0) };
        var resume = Button("resume_conversation", () => StartConversation(item, favorites));
        actions.Children.Add(resume);
        var share = Button("share_conversation", () => ShareConversation(item));
        share.IsEnabled = item.Transcript.Count != 0;
        actions.Children.Add(share);
        actions.Children.Add(Button("back", () => ShowHistory(favorites, item.Id)));
        Grid.SetRow(actions, 2);
        layout.Children.Add(actions);
        Display(layout, transcript, () => ShowHistory(favorites, item.Id));
    }

    private void ShareConversation(Conversation item)
    {
        if (item.Transcript.Count == 0) return;
        var title = item.Title(strings);
        var lines = item.Transcript.Select(line =>
            strings.Format("transcript_line", strings[line.Gemini ? "speaker_gemini" : "speaker_user"], line.Text));
        var text = title + "\r\n\r\n" + string.Join("\r\n\r\n", lines);
        try
        {
            sharing ??= new ShareText(new System.Windows.Interop.WindowInteropHelper(this).Handle);
            sharing.Open(title, text);
        }
        catch (Exception ex) when (ex is System.Runtime.InteropServices.COMException or InvalidCastException
            or InvalidOperationException or NotSupportedException)
        {
            Announce("share_error");
        }
    }

    private void Rename(Conversation item, bool favorites)
    {
        var name = EditText("conversation_name", item.Title(strings));
        if (name is null) return;
        if (TryChangeHistory(() => store.SaveConversation(item with { Name = name.Trim() })))
            ShowHistory(favorites, item.Id);
    }

    private void DeleteConversations(Conversation[] items, bool favorites, bool bulk)
    {
        if (items.Length == 0) return;
        var message = bulk ? strings["delete_selected_prompt"] : strings.Format("delete_prompt", items[0].Title(strings));
        if (!ConfirmDelete(message)) return;
        if (!TryChangeHistory(() => store.DeleteConversations(items.Select(item => item.Id)))) return;
        ShowHistory(favorites);
        Announce(bulk ? "conversations_deleted" : "conversation_deleted");
    }

    private bool ConfirmDelete(string message)
    {
        var window = new Window
        {
            Owner = this, Title = strings["delete_conversation"], Width = 515,
            MaxWidth = SystemParameters.WorkArea.Width, SizeToContent = SizeToContent.Height,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, ShowInTaskbar = false, FontSize = FontSize,
            FlowDirection = page.FlowDirection, Language = page.Language
        };
        var panel = Column();
        panel.Margin = new Thickness(18);
        panel.Children.Add(new TextBlock { Text = message, TextWrapping = TextWrapping.Wrap });
        var buttons = new WrapPanel { Margin = new Thickness(0, 12, 0, 0) };
        var cancel = Button("cancel", () => window.DialogResult = false);
        cancel.IsCancel = true;
        cancel.IsDefault = true;
        buttons.Children.Add(cancel);
        buttons.Children.Add(Button("delete", () => window.DialogResult = true));
        panel.Children.Add(buttons);
        window.Content = panel;
        window.Loaded += (_, _) => cancel.Focus();
        dialog = window;
        try { return window.ShowDialog() == true; }
        finally { ReleaseDialog(); }
    }

    private bool TryChangeHistory(Action change)
    {
        try
        {
            change();
            return true;
        }
        catch (Exception ex) when (LocalStore.IsStorageError(ex))
        {
            Announce("history_error");
            return false;
        }
    }

    private MenuItem MenuItem(string key, Action action)
    {
        var item = new MenuItem { Header = strings[key] };
        item.Click += (_, _) => action();
        return item;
    }
}
