using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;

namespace Proactiview;

internal sealed class TranscriptView : RichTextBox
{
    private sealed record Message(Paragraph Paragraph, string Text);
    private readonly record struct Bookmark(int Message, int Offset);

    private readonly List<Message> messages = [];
    private Paragraph? empty;

    public TranscriptView(string name)
    {
        Document = new FlowDocument { PagePadding = new Thickness(0) };
        IsReadOnly = true;
        IsReadOnlyCaretVisible = true;
        IsUndoEnabled = false;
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
        var text = conversation.Transcript.Select(message => strings.Format("transcript_line",
            strings[message.Gemini ? "speaker_gemini" : "speaker_user"], message.Text).ReplaceLineEndings("\n")).ToArray();
        if (text.Length == 0 && empty is not null) return;
        if (text.Length != 0 && text.SequenceEqual(messages.Select(message => message.Text))) return;

        var start = SavePosition(Selection.Start);
        var end = SavePosition(Selection.End);
        var offset = VerticalOffset;
        BeginChange();
        try
        {
            UpdateMessages(text, strings["transcript_empty"]);
            var selectionStart = RestorePosition(start);
            var selectionEnd = RestorePosition(end);
            if (Selection.Start.CompareTo(selectionStart) != 0 || Selection.End.CompareTo(selectionEnd) != 0)
                Selection.Select(selectionStart, selectionEnd);
        }
        finally { EndChange(); }
        if (follow && !IsKeyboardFocusWithin) ScrollToEnd();
        else ScrollToVerticalOffset(offset);
    }

    private void UpdateMessages(string[] text, string emptyText)
    {
        if (empty is not null)
        {
            Document.Blocks.Remove(empty);
            empty = null;
        }
        while (messages.Count > text.Length)
        {
            Document.Blocks.Remove(messages[^1].Paragraph);
            messages.RemoveAt(messages.Count - 1);
        }

        for (var index = 0; index < text.Length; index++)
        {
            if (index == messages.Count)
            {
                var paragraph = new Paragraph { Margin = new Thickness(0, 0, 0, 10) };
                WriteLines(paragraph, text[index]);
                Document.Blocks.Add(paragraph);
                messages.Add(new Message(paragraph, text[index]));
            }
            else if (messages[index].Text != text[index])
            {
                var paragraph = messages[index].Paragraph;
                paragraph.Inlines.Clear();
                WriteLines(paragraph, text[index]);
                messages[index] = new Message(paragraph, text[index]);
            }
        }

        if (messages.Count == 0)
        {
            empty = new Paragraph(new Run(emptyText));
            Document.Blocks.Add(empty);
        }
    }

    private static void WriteLines(Paragraph paragraph, string text)
    {
        var first = true;
        foreach (var line in text.Split('\n'))
        {
            if (!first) paragraph.Inlines.Add(new LineBreak());
            // WPF's UI Automation range for an empty line otherwise includes the following line.
            paragraph.Inlines.Add(new Run(line.Length == 0 ? "\u00A0" : line));
            first = false;
        }
    }

    private Bookmark SavePosition(TextPointer position)
    {
        var paragraph = position.Paragraph;
        var index = messages.FindIndex(message => message.Paragraph == paragraph);
        return index < 0 ? new Bookmark(-1, 0) : new Bookmark(index, paragraph!.ContentStart.GetOffsetToPosition(position));
    }

    private TextPointer RestorePosition(Bookmark bookmark)
    {
        if (bookmark.Message < 0 || messages.Count == 0)
            return Document.ContentStart.GetInsertionPosition(LogicalDirection.Forward);
        var paragraph = messages[Math.Min(bookmark.Message, messages.Count - 1)].Paragraph;
        var length = paragraph.ContentStart.GetOffsetToPosition(paragraph.ContentEnd);
        if (bookmark.Offset >= length) return paragraph.ContentEnd.GetInsertionPosition(LogicalDirection.Backward);
        return paragraph.ContentStart.GetPositionAtOffset(Math.Max(0, bookmark.Offset))!
            .GetInsertionPosition(LogicalDirection.Forward);
    }

    public bool Navigate(Key key, ModifierKeys modifiers)
    {
        if (modifiers != ModifierKeys.Control) return false;
        var position = key switch
        {
            Key.Home => Document.ContentStart.GetInsertionPosition(LogicalDirection.Forward),
            Key.End => Document.ContentEnd.GetInsertionPosition(LogicalDirection.Backward),
            Key.Up => Neighbor(previous: true),
            Key.Down => Neighbor(previous: false),
            _ => null
        };
        if (position is null) return false;
        // The text provider exposes exactly one message for paragraph navigation.
        // An additional notification would speak over the screen reader's own caret feedback.
        if (!Selection.IsEmpty || CaretPosition.CompareTo(position) != 0) CaretPosition = position;
        return true;
    }

    private TextPointer Neighbor(bool previous)
    {
        var caret = CaretPosition;
        if (messages.Count == 0 || caret.Paragraph is not { } current) return caret;
        if (previous && caret.CompareTo(current.ContentStart.GetInsertionPosition(LogicalDirection.Forward)) > 0)
            return current.ContentStart.GetInsertionPosition(LogicalDirection.Forward);
        var neighbor = previous ? current.PreviousBlock : current.NextBlock;
        return neighbor?.ContentStart.GetInsertionPosition(LogicalDirection.Forward) ?? caret;
    }
}
