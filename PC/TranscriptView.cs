using System.Text;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;

namespace Proactiview;

internal sealed class TranscriptView : TextBox
{
    private enum Destination { PreviousMessage, NextMessage, Start, End }

    private static readonly RoutedCommand Navigate = new(nameof(Navigate), typeof(TranscriptView));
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

        CommandBindings.Add(new CommandBinding(Navigate, (_, args) =>
        {
            GoTo((Destination)args.Parameter);
            args.Handled = true;
        }));
        Bind(Key.Up, Destination.PreviousMessage);
        Bind(Key.Down, Destination.NextMessage);
        Bind(Key.Home, Destination.Start);
        Bind(Key.End, Destination.End);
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

    private void Bind(Key key, Destination destination) =>
        InputBindings.Add(new KeyBinding(Navigate, key, ModifierKeys.Control) { CommandParameter = destination });

    private void GoTo(Destination destination)
    {
        var position = destination switch
        {
            Destination.Start => 0,
            Destination.End => Text.Length,
            Destination.PreviousMessage => Neighbor(previous: true),
            Destination.NextMessage => Neighbor(previous: false),
            _ => CaretIndex
        };
        Select(position, 0);
        var line = GetLineIndexFromCharacterIndex(position);
        if (line >= 0) ScrollToLine(line);
    }

    private int Neighbor(bool previous)
    {
        var hit = messageStarts.BinarySearch(CaretIndex);
        var index = hit >= 0 ? hit : ~hit;
        if (previous) index--;
        else if (hit >= 0) index++;
        return index >= 0 && index < messageStarts.Count ? messageStarts[index] : CaretIndex;
    }
}
