import re
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
errors = []


def require(text, marker, description):
    if marker not in text:
        errors.append(description)


android_path = ROOT / "app/src/main/java/pl/proactivelive/app/MainActivity.java"
android = android_path.read_text(encoding="utf-8")
for marker, description in (
    ("setContentDescription", "Android controls must expose content descriptions."),
    ("setNavigationContentDescription", "Android navigation must expose an accessible label."),
    ("setAccessibilityDelegate", "Android conversation controls must keep custom accessibility actions."),
    ("AccessibilityNodeInfo.AccessibilityAction", "Android custom actions must remain named for TalkBack."),
    ("announceForAccessibility", "Android asynchronous status must remain announced."),
):
    require(android, marker, description)

edit_text_count = len(re.findall(r"new\s+EditText\s*\(", android))
hint_count = len(re.findall(r"\.setHint\s*\(", android))
if hint_count < edit_text_count:
    errors.append(
        f"Android has {edit_text_count} editable fields but only {hint_count} accessible hints."
    )

apple_path = ROOT / "Apple/Sources/App/RootView.swift"
apple = apple_path.read_text(encoding="utf-8")
for marker, description in (
    (".accessibilityLabel(", "Apple controls must expose explicit accessibility labels where needed."),
    (".accessibilityAction(named:", "Apple conversation rows must keep named VoiceOver actions."),
):
    require(apple, marker, description)

if 'Menu(L("history.selected_menu"))' in apple:
    errors.append(
        "The selected-conversations toolbar control must not use a nested Menu that VoiceOver announces as button twice."
    )

windows_files = sorted((ROOT / "PC").glob("*.cs"))
windows = "\n".join(path.read_text(encoding="utf-8-sig") for path in windows_files)
for marker, description in (
    ("AutomationProperties.SetName", "Windows controls must expose automation names."),
    ("AutomationProperties.SetLiveSetting", "Windows status updates must remain live regions."),
    ("AutomationProperties.SetHeadingLevel", "Windows views must retain semantic heading levels."),
    ("AutomationProperties.SetAcceleratorKey", "Windows call controls must expose keyboard shortcuts."),
):
    require(windows, marker, description)

for path in windows_files:
    source = path.read_text(encoding="utf-8-sig")
    if re.search(r"new\s+(?:TextBox|ComboBox)\b", source) and "AutomationProperties.SetName" not in source:
        errors.append(f"{path.relative_to(ROOT)} creates an editable control without an automation name.")

if errors:
    print("Accessibility contract validation failed:")
    print("\n".join(f"- {error}" for error in errors))
    sys.exit(1)

print("Android and Windows accessibility contracts passed.")
