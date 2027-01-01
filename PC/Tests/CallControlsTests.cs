using System.IO;
using System.Reflection;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using Xunit;

namespace Proactiview.Tests;

public sealed class CallControlsTests
{
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void DuplexDodajeWyszukiwanieIInstrukcjeTylkoPoWlaczeniu(bool enabled)
    {
        var session = new DuplexLive("", "", [], enabled);
        var setup = JsonSerializer.SerializeToElement(session.Setup());
        var tools = setup.GetProperty("tools").EnumerateArray().ToArray();
        Assert.Equal(enabled, tools.Any(tool => tool.GetProperty("type").GetString() == "google_search"));
        Assert.Equal(enabled, setup.GetProperty("system_instruction").GetString()!.Contains("google_search"));
        Assert.Equal("low", setup.GetProperty("generation_config").GetProperty("thinking_level").GetString());
    }

    // Testujemy drzewo WPF w pamięci, bez Show, uruchamiania rozmowy lub edytora poczty.
    [Fact]
    public void LiveOneAndSearchAfterTurn()
    {
        var settings = new Settings { ApiKey = "test", ModelOrder = ["openai", "gemini", "duplex"] };
        Assert.Equal(new[] { "openai", "gemini", "duplex", "live" }, settings.Order);
        Assert.Equal("test", settings.KeyFor("live"));
        Assert.Empty((settings with { LiveUseGemini = false }).KeyFor("live"));
        var live = new GeminiLive("test", "", "", [], liveOne: true);
        var setup = System.Text.Json.JsonSerializer.SerializeToElement(live.Setup(null, false)).GetProperty("setup");
        Assert.Equal("models/gemini-live-1", setup.GetProperty("model").GetString());
        Assert.True(setup.GetProperty("proactivity").GetProperty("proactiveVideo").GetBoolean());
        var search = new WebSearch();
        search.Hear("Sprawdź w sieci");
        search.CompleteTurn();
        Assert.True(search.Authorize("Sprawdź w sieci"));
        Assert.False(search.Authorize("Sprawdź w sieci"));
        search.Hear("Wyszukaj w Google");
        search.CompleteTurn();
        search.Hear("Następna wypowiedź");
        Assert.False(search.Authorize("Wyszukaj w Google"));
    }

    [Fact]
    public Task AccessibleActionsAndPrivateSessionOnAllModels()
    {
        var result = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var thread = new Thread(() =>
        {
            try { CheckControls(); result.SetResult(); }
            catch (Exception ex) { result.SetException(ex); }
        });
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        return result.Task;
    }

    private static void CheckControls()
    {
        var folder = Directory.CreateDirectory(Path.Combine(AppContext.BaseDirectory,
            "controls-" + Guid.NewGuid().ToString("N"))).FullName;
        var store = new LocalStore(folder);
        var settings = new Settings { Language = "pl", ApiKey = "test", WelcomeCompleted = true };
        store.SaveSettings(settings);
        var mailRequests = 0;
        uint SimulateMail(nuint session, nint owner, in ReportMail.Message message, uint options, uint reserved)
        {
            mailRequests++;
            Assert.Equal(0u, message.AttachmentCount);
            Assert.Equal(nint.Zero, message.Attachments);
            Assert.Equal("Opis próby\r\nDrugi wiersz", message.Body);
            Assert.NotEqual(0u, options & 8u);
            return mailRequests == 1 ? 2u : mailRequests == 2 ? 1u : 0u;
        }
        var window = new MainWindow(false, store, SimulateMail);
        try
        {
            var strings = new Strings("pl");
            var panel = Assert.IsType<DockPanel>(window.Content);
            var page = Assert.IsType<ContentControl>(panel.Children[panel.Children.Count - 1]);
            Button Find(string key) => Assert.IsType<StackPanel>(Assert.IsType<ScrollViewer>(page.Content).Content)
                .Children.OfType<Button>().Single(button => AutomationProperties.GetName(button) == strings[key]);
            var start = Find("start_call");
            var item = Assert.IsType<MenuItem>(Assert.Single(start.ContextMenu.Items.Cast<object>()));
            Assert.Equal("Rozpocznij rozmowę bez zapisywania", item.Header);
            Assert.Contains("Shift+F10", AutomationProperties.GetHelpText(start));
            Find("help").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            var report = new ButtonAutomationPeer(Find("help_report_problem"));
            Assert.Equal(AutomationControlType.Button, report.GetAutomationControlType());
            Assert.Equal("Zgłoś problem", report.GetName());
            Assert.True(string.IsNullOrEmpty(report.GetHelpText()));
            Find("help_report_problem").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            StackPanel Editor() => Assert.IsType<StackPanel>(Assert.IsType<ScrollViewer>(page.Content).Content);
            var editor = Editor();
            var description = Assert.Single(editor.Children.OfType<TextBox>());
            var logs = Assert.Single(editor.Children.OfType<CheckBox>());
            var mail = Find("help_report_mail");
            Assert.Equal("Opis problemu", AutomationProperties.GetName(description));
            Assert.True(description.AcceptsReturn);
            Assert.False(description.AcceptsTab);
            Assert.Equal("Dołącz logi techniczne", AutomationProperties.GetName(logs));
            Assert.True(logs.IsChecked);
            Assert.Equal(strings["help_report_hint"], AutomationProperties.GetHelpText(mail));
            Assert.True(editor.Children.IndexOf(description) < editor.Children.IndexOf(logs));
            Assert.True(editor.Children.IndexOf(logs) < editor.Children.IndexOf(mail));
            Assert.True(editor.Children.IndexOf(mail) < editor.Children.IndexOf(Find("cancel")));
            Assert.False(mail.IsEnabled);
            description.Text = " \t\r\n";
            Assert.False(mail.IsEnabled);
            description.Text = "Opis próby\r\nDrugi wiersz";
            Assert.True(mail.IsEnabled);
            logs.IsChecked = false;
            Assert.Equal("", AutomationProperties.GetHelpText(mail));
            // Ani błąd poczty, ani anulowanie szkicu nie powinny usuwać opisu.
            for (int attempt = 1; attempt <= 2; attempt++)
            {
                mail.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                Assert.Equal(attempt, mailRequests);
                Assert.Same(editor, Editor());
                Assert.Equal("Opis próby\r\nDrugi wiersz", description.Text);
                Assert.False(logs.IsChecked);
                Assert.True(mail.IsEnabled);
            }
            mail.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Assert.Equal(3, mailRequests);
            Find("help_report_problem").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Assert.True(Assert.Single(Editor().Children.OfType<CheckBox>()).IsChecked);
            Assert.Empty(Assert.Single(Editor().Children.OfType<TextBox>()).Text);
            Find("cancel").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Assert.NotNull(Find("help_report_problem"));
            Assert.Equal(3, mailRequests);

            var conversation = Conversation.New(keepHistory: false);
            using var output = new CallOutput();
            const BindingFlags flags = BindingFlags.Instance | BindingFlags.NonPublic;
            var showCall = typeof(MainWindow).GetMethod("ShowCall", flags)!;
            var transcript = typeof(LiveCall).GetMethod("SetTranscript", flags)!;
            foreach (var provider in new[] { "gemini", "openai", "duplex", "live" })
            {
                var call = new LiveCall(Dispatcher.CurrentDispatcher, store, settings with { WindowsLiveProvider = provider },
                    output, "test", "", conversation, 0);
                showCall.Invoke(window, [call, false, false, 1, provider != "gemini"]);
                var grid = Assert.IsType<Grid>(page.Content);
                var label = Assert.IsType<TextBlock>(Assert.IsType<StackPanel>(grid.Children[0]).Children[0]);
                Assert.True(label.Focusable && KeyboardNavigation.GetIsTabStop(label));
                var name = provider switch { "openai" => OpenAiLiveProtocol.Name, "duplex" => DuplexLive.Name, "live" => "Gemini Live 1", _ => "Gemini 4 Live" };
                Assert.Equal($"Rozmawiasz z {name}.", new TextBlockAutomationPeer(label).GetName());
                transcript.Invoke(call, [false, "TEST_PRYWATNY"]);
                conversation = call.Conversation;
                Assert.False(conversation.KeepHistory);
                call.End();
                Assert.Empty(store.ReadConversations());
            }
            Assert.Equal(4, conversation.Transcript.Count);
            Assert.DoesNotContain("TEST_PRYWATNY", File.ReadAllText(Path.Combine(folder, "settings.json")));
        }
        finally
        {
            window.Close();
            var diagnostics = Path.Combine(folder, "Diagnostics");
            File.Delete(Path.Combine(folder, "settings.json"));
            File.Delete(Path.Combine(diagnostics, "events.log"));
            Directory.Delete(diagnostics);
            Directory.Delete(folder);
        }
    }
}
