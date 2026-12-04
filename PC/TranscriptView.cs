using System.Text;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Input;

namespace Proactiview;

internal sealed class TranscriptView : TextBox
{
    private List<int> messageStarts = [];

    public TranscriptView(string name)
    {
        IsReadOnly = true;
        IsReadOnlyCaretVisible = true;
        AcceptsReturn = true;
        TextWrapping = TextWrapping.Wrap;
        VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
        HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled;
        Padding = new Thickness(8);
        MinHeight = 90;
        AutomationProperties.SetName(this, name);
        KeyboardNavigation.SetTabNavigation(this, KeyboardNavigationMode.None);

    }

    public override void OnApplyTemplate()
    {
        base.OnApplyTemplate();
        if (GetTemplateChild("PART_ContentHost") is ScrollViewer viewport)
        {
            viewport.Focusable = false;
            viewport.IsTabStop = false;
        }
    }

    public void ShowTranscript(Conversation conversation, Strings strings, bool follow = false)
    {
        var text = new StringBuilder();
        var starts = new List<int>(conversation.Transcript.Count);
        foreach (var message in conversation.Transcript)
        {
            if (starts.Count > 0) text.AppendLine().AppendLine();
            starts.Add(text.Length);
            var speaker = strings[message.Gemini ? "speaker_gemini" : "speaker_user"];
            text.Append(strings.Format("transcript_line", speaker, message.Text).ReplaceLineEndings());
        }
        messageStarts = starts;

        var result = starts.Count == 0 ? strings["transcript_empty"] : text.ToString();
        if (Text == result) return;
        var start = SelectionStart;
        var length = SelectionLength;
        var offset = VerticalOffset;
        Text = result;
        Select(Math.Min(start, result.Length), Math.Min(length, Math.Max(0, result.Length - start)));
        if (follow && !IsKeyboardFocusWithin) ScrollToEnd();
        else ScrollToVerticalOffset(offset);
    }

    public bool Navigate(Key key, ModifierKeys modifiers)
    {
        if (modifiers != ModifierKeys.Control) return false;
        var position = key switch
        {
            Key.Home => 0,
            Key.End => Text.Length,
            Key.Up or Key.Left => Neighbor(previous: true),
            Key.Down or Key.Right => Neighbor(previous: false),
            _ => -1
        };
        if (position < 0) return false;
        Select(position, 0);
        var line = GetLineIndexFromCharacterIndex(position);
        if (line >= 0) ScrollToLine(line);
        AnnounceMessage(position);
        return true;
    }

    private int Neighbor(bool previous)
    {
        var hit = messageStarts.BinarySearch(CaretIndex);
        var index = hit >= 0 ? hit : ~hit;
        if (previous) index--;
        else if (hit >= 0) index++;
        return index >= 0 && index < messageStarts.Count ? messageStarts[index] : CaretIndex;
    }

    private void AnnounceMessage(int position)
    {
        var hit = messageStarts.BinarySearch(position);
        var index = hit >= 0 ? hit : ~hit - 1;
        if (index < 0) return;

        var end = index + 1 < messageStarts.Count ? messageStarts[index + 1] : Text.Length;
        var message = Text[messageStarts[index]..end].TrimEnd();
        UIElementAutomationPeer.CreatePeerForElement(this)?.RaiseNotificationEvent(
            AutomationNotificationKind.ActionCompleted, AutomationNotificationProcessing.MostRecent,
            message, nameof(TranscriptView));
    }
}
