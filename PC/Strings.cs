using System.Globalization;
using System.Xml.Linq;

namespace Proactiview;

internal sealed class Strings
{
    public static readonly string[] Languages =
        ["pl", "en", "ar", "bn", "zh-Hans", "fr", "hi", "es", "id", "ja", "de", "pt", "ru", "ur"];

    private readonly Dictionary<string, string> english = Read("en");
    private readonly Dictionary<string, string> current;
    public string Language { get; }
    public CultureInfo Culture { get; }

    public Strings(string? language)
    {
        var culture = CultureInfo.CurrentUICulture;
        var suggested = culture.TwoLetterISOLanguageName == "zh" ? "zh-Hans" : culture.TwoLetterISOLanguageName;
        Language = Languages.Contains(language) ? language! : Languages.Contains(suggested) ? suggested : "en";
        Culture = CultureInfo.GetCultureInfo(Language);
        current = Language == "en" ? english : Read(Language);
    }

    public string this[string key] => current.GetValueOrDefault(key) ?? english.GetValueOrDefault(key) ?? key;

    public string Format(string key, params object?[] values) => string.Format(Culture, this[key], values);

    private static Dictionary<string, string> Read(string language)
    {
        using var stream = typeof(Strings).Assembly.GetManifestResourceStream($"Proactiview.Resources.{language}.xml")
            ?? throw new InvalidOperationException($"Missing language resource {language}.");
        return XDocument.Load(stream).Root!.Elements("string")
            .ToDictionary(item => (string)item.Attribute("name")!, item => item.Value);
    }
}
