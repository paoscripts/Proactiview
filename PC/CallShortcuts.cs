using System.Runtime.InteropServices;
using System.Globalization;
using System.Text;
using System.Text.Json.Serialization;
using System.Windows.Input;
using System.Windows.Interop;

namespace Proactiview;

internal enum CallAction { Microphone, Camera, HangUp, ScreenShare, TakePhoto }

internal readonly record struct CallShortcut(
    [property: JsonConverter(typeof(JsonStringEnumConverter<Key>))] Key Key,
    [property: JsonConverter(typeof(JsonStringEnumConverter<ModifierKeys>))] ModifierKeys Modifiers,
    bool Global = false)
{
    [JsonIgnore]
    public bool IsValid => Enum.IsDefined(Key) && KeyInterop.VirtualKeyFromKey(Key) != 0 && !IsModifier(Key)
        && Key != Key.Escape
        && (Modifiers & ~(ModifierKeys.Control | ModifierKeys.Alt | ModifierKeys.Shift | ModifierKeys.Windows)) == 0
        && ((Modifiers & (ModifierKeys.Control | ModifierKeys.Alt | ModifierKeys.Windows)) != 0
            || Key is >= Key.F1 and <= Key.F24)
        && !(Modifiers == ModifierKeys.Alt && Key == Key.Left)
        && !(Modifiers == ModifierKeys.Control && Key is Key.Left or Key.Right or Key.Up or Key.Down or Key.Home or Key.End);

    public static Key PressedKey(KeyEventArgs args) => args.Key == Key.System ? args.SystemKey : args.Key;

    public static bool IsModifier(Key key) => key is Key.LeftCtrl or Key.RightCtrl or Key.LeftAlt or Key.RightAlt
        or Key.LeftShift or Key.RightShift or Key.LWin or Key.RWin;

    public string Label(Strings strings)
    {
        var fallback = Key switch
        {
            Key.Oem1 => ";", Key.OemPlus => "+", Key.OemComma => ",", Key.OemMinus => "-",
            Key.OemPeriod => ".", Key.Oem2 => Modifiers.HasFlag(ModifierKeys.Shift) ? "?" : "/",
            Key.Oem3 => "`", Key.Oem4 => "[", Key.Oem5 => "\\", Key.Oem6 => "]", Key.Oem7 => "'",
            Key.Oem102 => "<", _ => null
        };
        if (fallback is null && Key != Key.Oem8)
            return new KeyGesture(Key, Modifiers).GetDisplayStringForCulture(strings.Culture);
        var state = new byte[256];
        if (Modifiers.HasFlag(ModifierKeys.Shift)) state[0x10] = 0x80;
        var virtualKey = (uint)KeyInterop.VirtualKeyFromKey(Key);
        var glyph = new StringBuilder(8);
        const uint PreserveKeyboardState = 4;
        var length = ToUnicode(virtualKey, MapVirtualKey(virtualKey, 0), state, glyph, glyph.Capacity, PreserveKeyboardState);
        var name = (length != 0 && glyph.Length > 0 ? glyph.ToString() : fallback) switch
        {
            "?" => strings["key_question_mark"],
            "/" => strings["key_slash"],
            { } value => value,
            _ => strings["key_punctuation"]
        };
        var prefix = new ModifierKeysConverter().ConvertToString(null, strings.Culture, Modifiers);
        return string.IsNullOrEmpty(prefix) ? name : $"{prefix}+{name}";
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern uint MapVirtualKey(uint code, uint kind);

    [DllImport("user32.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
    private static extern int ToUnicode(uint key, uint scanCode, byte[] keyboardState, StringBuilder buffer,
        int bufferSize, uint flags);

    public static CallShortcut? Parse(string text)
    {
        try
        {
            if (new KeyGestureConverter().ConvertFrom(null, CultureInfo.InvariantCulture, text.Trim()) is KeyGesture gesture)
            {
                var shortcut = new CallShortcut(gesture.Key, gesture.Modifiers);
                if (shortcut.IsValid) return shortcut;
            }
        }
        catch (Exception ex) when (ex is NotSupportedException or ArgumentException or FormatException) { }
        return null;
    }
}

internal sealed record CallShortcuts
{
    private const ModifierKeys DefaultModifiers = ModifierKeys.Control | ModifierKeys.Shift;
    private static readonly CallShortcut[] ScreenDefaults =
        [new(Key.S, DefaultModifiers), new(Key.S, DefaultModifiers | ModifierKeys.Alt),
            new(Key.F8, DefaultModifiers), new(Key.F9, DefaultModifiers)];
    private static readonly CallShortcut[] PhotoDefaults =
        [new(Key.P, DefaultModifiers), new(Key.P, DefaultModifiers | ModifierKeys.Alt),
            new(Key.F10, DefaultModifiers), new(Key.F11, DefaultModifiers), new(Key.F12, DefaultModifiers)];
    public static readonly CallShortcuts Defaults = new();
    public static readonly CallAction[] Actions = Enum.GetValues<CallAction>();

    public CallShortcut Microphone { get; init; } = new(Key.M, DefaultModifiers);
    public CallShortcut Camera { get; init; } = new(Key.O, DefaultModifiers);
    public CallShortcut HangUp { get; init; } = new(Key.H, DefaultModifiers);
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public CallShortcut? ScreenShare { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public CallShortcut? Photo { get; init; }

    [JsonIgnore]
    public CallShortcut ScreenBinding => ScreenShare ?? ScreenDefaults.First(candidate =>
        !SameChord(candidate, Microphone) && !SameChord(candidate, Camera) && !SameChord(candidate, HangUp));

    [JsonIgnore]
    public CallShortcut PhotoBinding => Photo ?? PhotoDefaults.First(candidate => !SameChord(candidate, Microphone)
        && !SameChord(candidate, Camera) && !SameChord(candidate, HangUp) && !SameChord(candidate, ScreenBinding));

    private static bool SameChord(CallShortcut left, CallShortcut right) =>
        left.Key == right.Key && left.Modifiers == right.Modifiers;

    public CallShortcut For(CallAction action) => action switch
    {
        CallAction.Microphone => Microphone,
        CallAction.Camera => Camera,
        CallAction.HangUp => HangUp,
        CallAction.ScreenShare => ScreenBinding,
        CallAction.TakePhoto => PhotoBinding,
        _ => throw new ArgumentOutOfRangeException(nameof(action))
    };

    [JsonIgnore]
    public bool IsValid => Actions.Select(For).All(shortcut => shortcut.IsValid)
        && Actions.Select(action => (For(action).Key, For(action).Modifiers)).Distinct().Count() == Actions.Length;
}

internal sealed class GlobalCallShortcuts : IDisposable
{
    private const int HotkeyMessage = 0x0312;
    private const uint NoRepeat = 0x4000;
    private readonly HwndSource source;
    private readonly Action<CallAction> invoke;
    private readonly Dictionary<int, CallAction> registered = [];
    private int nextId = 0x5000;

    public GlobalCallShortcuts(HwndSource source, Action<CallAction> invoke)
    {
        this.source = source;
        this.invoke = invoke;
        source.AddHook(Receive);
    }

    public List<CallAction> Register(CallShortcuts shortcuts)
    {
        Unregister();
        var failed = new List<CallAction>();
        foreach (var action in CallShortcuts.Actions)
        {
            var shortcut = shortcuts.For(action);
            if (!shortcut.Global) continue;
            var id = nextId;
            // A new ID keeps queued messages from a previous call from applying to the next call.
            nextId = nextId == 0xBFFF ? 0x5000 : nextId + 1;
            if (RegisterHotKey(source.Handle, id, ToNativeModifiers(shortcut.Modifiers),
                (uint)KeyInterop.VirtualKeyFromKey(shortcut.Key)))
                registered.Add(id, action);
            else failed.Add(action);
        }
        return failed;
    }

    public bool IsRegistered(CallAction action) => registered.ContainsValue(action);

    public void Unregister()
    {
        if (!source.IsDisposed)
            foreach (var id in registered.Keys) UnregisterHotKey(source.Handle, id);
        registered.Clear();
    }

    private nint Receive(nint window, int message, nint id, nint data, ref bool handled)
    {
        if (message == HotkeyMessage && registered.TryGetValue((int)id, out var action))
        {
            handled = true;
            invoke(action);
        }
        return 0;
    }

    internal static uint ToNativeModifiers(ModifierKeys modifiers)
    {
        var native = NoRepeat;
        if ((modifiers & ModifierKeys.Alt) != 0) native |= 0x0001;
        if ((modifiers & ModifierKeys.Control) != 0) native |= 0x0002;
        if ((modifiers & ModifierKeys.Shift) != 0) native |= 0x0004;
        if ((modifiers & ModifierKeys.Windows) != 0) native |= 0x0008;
        return native;
    }

    public void Dispose()
    {
        Unregister();
        if (!source.IsDisposed) source.RemoveHook(Receive);
    }

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool RegisterHotKey(nint window, int id, uint modifiers, uint key);

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool UnregisterHotKey(nint window, int id);
}
