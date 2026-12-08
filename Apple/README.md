# Proactiview for Apple platforms

This directory contains the native SwiftUI implementation of Proactiview for iPhone, iPad, and Mac. It shares the product behavior and Gemini Live protocol with the Android and Windows applications while following Apple platform conventions and accessibility APIs.

## Highlights

- Gemini Live voice conversations with immediate user interruption.
- Camera streaming, camera switching, flashlight control, and photo capture on iPhone and iPad.
- Primary-screen sharing, photo capture, and configurable call shortcuts on Mac.
- Background audio conversations on iPhone and iPad, subject to iOS camera suspension rules.
- Local conversation history, favorites, portable archives, and conversation continuation.
- Assistant voice discovery and seven-day sample caching.
- Fourteen interface languages with per-language system instructions.
- VoiceOver labels, values, custom actions, predictable focus order, and reduced navigation cost.
- API keys stored in Apple Keychain; no API key is included in this repository.

## Requirements

- macOS 14 or later for development.
- Xcode 16 or later with the iOS 17 and macOS 14 SDKs.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) 2.38 or later.
- An Apple Development team for device builds.
- A Gemini API key entered by the user at runtime.

The deployed applications support iOS and iPadOS 17 or later and macOS 14 or later.

## Generate and open the project

```bash
cd Apple
xcodegen generate
open Proactiview.xcodeproj
```

Select your development team in Xcode before running on a physical device. The committed production bundle identifier is `pl.proactivelive.app`; the iOS Debug configuration uses `pl.proactivelive.app.debug` so a development build can coexist with TestFlight.

For a compile-only validation that does not require signing:

```bash
xcodebuild \
  -project Proactiview.xcodeproj \
  -scheme Proactiview-iOS \
  -configuration Debug \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO \
  build

xcodebuild \
  -project Proactiview.xcodeproj \
  -scheme Proactiview-macOS \
  -configuration Debug \
  -destination 'generic/platform=macOS' \
  CODE_SIGNING_ALLOWED=NO \
  build
```

Run the `Proactiview-iOS` test plan from Xcode to execute the portable archive tests and the VoiceOver-oriented UI checks.

## Project layout

- `Sources/App` contains the SwiftUI application, navigation, and screen composition.
- `Sources/Core` contains settings, localization, conversation models, persistence, and portable archives.
- `Sources/Services` contains Gemini Live transport, audio, camera, screen capture, shortcuts, Keychain storage, and accessibility announcements.
- `Resources` contains localized strings, the privacy manifest, app icons, and call sounds.
- `Tests` and `UITests` contain portable archive and accessibility checks.
- `Supporting` contains sandbox entitlements and App Store export settings.
- `project.yml` is the canonical XcodeGen project definition. Generated Xcode project files are intentionally ignored.

## Privacy and security

The application connects directly to Google's Gemini API over encrypted connections. The API key is stored in Apple Keychain and is never written to conversation history or diagnostic output. Text transcripts and preferences are stored locally. Call audio, camera frames, and screen frames are not added to conversation history.

The privacy manifest is in `Resources/PrivacyInfo.xcprivacy`. The public Apple-platform privacy policy source is in `docs/privacy-policy.html`.

Never commit API keys, signing certificates, provisioning profiles, exported archives, App Store credentials, or device logs.

## Accessibility

Accessibility is a release requirement, not a follow-up task. Changes to interactive views should be tested with VoiceOver on a physical iPhone and with VoiceOver on Mac. Preserve concise labels, meaningful values, custom actions for secondary commands, and direct navigation between conversation entries. Additional implementation notes are available in `docs/DOSTEPNOSC.md`.
