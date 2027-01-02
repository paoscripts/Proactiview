import json
import re
import sys
from collections import Counter
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BASELINE = ROOT / ".github/localization-baseline.json"
QUALITY_BASELINE = ROOT / ".github/localization-quality-baseline.json"
MAJOR_ANDROID_LOCALES = {
    "ar", "de", "es", "fr", "hi", "it", "ja", "ko", "pl", "pt", "pt-rPT", "ru", "uk",
    "b+zh+Hans", "b+zh+Hant",
}
MAJOR_APPLE_LOCALES = {
    "ar", "de", "es", "fr", "hi", "it", "ja", "ko", "pl", "pt", "pt-PT", "ru", "uk",
    "zh-Hans", "zh-Hant",
}
FORMAT_PATTERN = re.compile(r"%(?:\d+\$)?(?:@|[a-zA-Z])")


def android_entries(path):
    root = ET.parse(path).getroot()
    return {
        element.attrib["name"]: "".join(element.itertext()).strip()
        for element in root
        if "name" in element.attrib and element.attrib.get("translatable", "true") != "false"
    }


def apple_entries(path):
    pattern = re.compile(r'^\s*"((?:\\.|[^"\\])*)"\s*=\s*"((?:\\.|[^"\\])*)"\s*;', re.MULTILINE)
    return dict(pattern.findall(path.read_text(encoding="utf-8-sig")))


def quality_issues(path, base, localized, check_english=False):
    issues = []
    relative = str(path.relative_to(ROOT)).replace("\\", "/")
    for key in sorted(base.keys() & localized.keys()):
        source = base[key]
        translation = localized[key]
        if source and not translation:
            issues.append(f"{relative}#{key}: empty value")
        if Counter(FORMAT_PATTERN.findall(source)) != Counter(FORMAT_PATTERN.findall(translation)):
            issues.append(f"{relative}#{key}: format placeholders differ")
        if (check_english and len(source) >= 4 and translation == source
                and re.search(r"[A-Za-z]", FORMAT_PATTERN.sub("", source))):
            issues.append(f"{relative}#{key}: identical to English")
    return issues


def check_release_notes():
    # XML decodes Windows character references once. Android and Apple
    # interpret the backslash escapes when compiling their resources.
    for pattern, separator in (
        ("app/src/main/res/values*/information.xml", r"\n"),
        ("Apple/Resources/*.lproj/Localizable.strings", r"\n"),
        ("PC/Resources/*.xml", "\n"),
    ):
        for path in sorted(ROOT.glob(pattern)):
            entries = apple_entries(path) if path.suffix == ".strings" else android_entries(path)
            notes = entries.get("release_notes")
            if notes is None:
                continue
            if r"\\n" in notes or "&#10;" in notes or "&#xA;" in notes:
                raise SystemExit(f"{path}: double-escaped line break in release_notes")
            if separator not in notes:
                raise SystemExit(f"{path}: missing line break in release_notes")


check_release_notes()
missing_by_file = {}
quality = []
android_base = android_entries(ROOT / "app/src/main/res/values/strings.xml")
for path in sorted((ROOT / "app/src/main/res").glob("values-*/strings.xml")):
    localized = android_entries(path)
    missing = sorted(android_base.keys() - localized.keys())
    if missing:
        missing_by_file[str(path.relative_to(ROOT)).replace("\\", "/")] = missing
    locale = path.parent.name.removeprefix("values-")
    quality.extend(quality_issues(path, android_base, localized, locale in MAJOR_ANDROID_LOCALES))

for filename in ("Localizable.strings", "InfoPlist.strings"):
    base = apple_entries(ROOT / "Apple/Resources/en.lproj" / filename)
    for path in sorted((ROOT / "Apple/Resources").glob(f"*.lproj/{filename}")):
        localized = apple_entries(path)
        missing = sorted(base.keys() - localized.keys())
        if missing:
            missing_by_file[str(path.relative_to(ROOT)).replace("\\", "/")] = missing
        locale = path.parent.name.removesuffix(".lproj")
        quality.extend(quality_issues(path, base, localized, locale in MAJOR_APPLE_LOCALES and locale != "en"))

if "--write-baseline" in sys.argv:
    BASELINE.write_text(
        json.dumps(missing_by_file, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    print(f"Wrote localization baseline for {len(missing_by_file)} files.")
    sys.exit(0)

if "--write-quality-baseline" in sys.argv:
    QUALITY_BASELINE.write_text(
        json.dumps(sorted(quality), ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    print(f"Wrote localization quality baseline with {len(quality)} known issues.")
    sys.exit(0)

baseline = json.loads(BASELINE.read_text(encoding="utf-8"))
errors = []
for path, missing in missing_by_file.items():
    new_missing = sorted(set(missing) - set(baseline.get(path, [])))
    if new_missing:
        errors.append(f"{path}: newly missing {', '.join(new_missing)}")

if errors:
    print("Localization validation failed:")
    print("\n".join(errors))
    sys.exit(1)

quality_baseline = set(json.loads(QUALITY_BASELINE.read_text(encoding="utf-8")))
new_quality_issues = sorted(set(quality) - quality_baseline)
if new_quality_issues:
    print("Localization quality validation failed:")
    print("\n".join(new_quality_issues))
    sys.exit(1)

print("Localization validation passed.")
