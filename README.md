# Proactiview

Proactiview helps blind and low-vision people understand their surroundings through live voice conversations with an AI assistant. Ask about what the camera sees, hear descriptions and get guidance on how to frame an object. Proactiview runs on Android, Windows, iPhone, iPad and Mac. It supports Google’s Gemini 4 Live, Gemini Live 1 and Gemini Live Duplex 1, and OpenAI’s GPT-Live-1.2.

## Privacy and support

Ray-Ban Meta camera support requires a Meta beta invitation and Android 10 or later or iOS 17.2 or later. Pair the glasses in Meta AI, connect in Settings and grant access to the glasses camera. On Android, select **Test glasses camera without a call** in the glasses settings to check the feed locally. The test sends no images to the AI provider.

Read the [privacy policy](https://proactiview.github.io/privacy.html), [terms of service](https://proactiview.github.io/terms.html) and [data deletion instructions](https://proactiview.github.io/delete-data.html). Platform-specific policies are available for [Android](https://proactiview.github.io/privacy-android.html) and [Apple platforms](https://proactiview.github.io/privacy-apple.html).

## Download

- [Latest Android version (APK)](https://github.com/paoscripts/Proactiview/releases/latest/download/Proactiview-Android.apk)
- [Latest Windows x64 version (ZIP)](https://github.com/paoscripts/Proactiview/releases/latest/download/Proactiview-Windows-x64.zip)
- iPhone, iPad, and Mac beta builds are distributed through TestFlight. Install TestFlight and open your Proactiview invitation on the device you want to use. Existing testers can update from the Proactiview entry in TestFlight. Proactiview supports iOS and iPadOS 17.2 or later and macOS 14 or later. [Apple’s TestFlight instructions](https://testflight.apple.com/) · [Proactiview for Apple platforms](Apple/README.md#install-the-apple-beta)

Install the APK on Android 8.0 or later. The GitHub and Google Play downloads use the same Android application ID. When switching between APKs with different signing certificates, export your Proactiview history and settings before reinstalling. On Windows, extract the ZIP to a writable folder and run `Proactiview.exe`. The Windows package includes .NET.

The Windows GitHub build checks for updates at startup, including newer builds of the same version. It downloads a newer release in the background and verifies the file against the SHA-256 digest published by GitHub. Open the downloaded update from the app, close Proactiview, and extract the ZIP into the existing app folder to keep your `settings.json` there.

## Start a conversation

1. On the welcome screen, set the model order, enter at least one API key and select **Get started**. You can also import a Proactiview data file. [Gemini API keys](https://aistudio.google.com/apikey) · [OpenAI Platform API keys](https://platform.openai.com/api-keys)
2. Select **Start conversation** and allow access to the microphone and camera. Both are on at the start of a call. Proactiview selects a rear camera when one is available and no other camera has been selected.
3. Wait for the connection sound. You can mute the microphone, turn the camera off, or switch cameras during the call. Open the live transcript to read the conversation as it happens. To hang up by voice, say “End this call.”

Choose **Talk to a model of your choice** on the home screen to select a model for one conversation. The normal start button uses your saved model order. On Android and iOS, its label includes the Ray-Ban Meta camera when the glasses are connected and camera access is granted.

**Save conversations in history** is on by default. Use the screen reader actions on either start button or on the end button to change the choice for a single call. On Windows, press **Shift+F10** on the button. Ending a continued call without saving keeps the earlier history intact.

Open a saved conversation and select **Continue conversation** to give the selected model the latest portion of its transcript. If you save the conversation, new turns are added to the same entry.

## Choose and switch models

All four models accept live audio and camera input. To use GPT-Live-1.2, enter an OpenAI Platform project key with access to GPT-Live. On Windows, GPT-Live uses Microsoft Edge WebView2 Runtime. [GPT-Live-1.2 documentation](https://developers.openai.com/api/docs/models/gpt-live-1.2) · [WebView2 Runtime](https://developer.microsoft.com/microsoft-edge/webview2/)

In **Settings > Models and API key configuration > Model order**, put your preferred model first. Use **Move up** or **Move down** in the screen reader actions on a model. You can also select it to open the menu. On Windows, focus the list and use **Shift+Up** or **Shift+Down**, then save Settings. Proactiview normally skips models without credentials and tries the next configured model if a connection fails or the provider reports a quota limit. On Android, if you start with Gemini Live Duplex 1, a missing key or a failed initial connection shows an error and stops the attempt. **Switch model** moves to the next configured model during a call and passes recent messages as context.

Gemini Live 1 supports proactive video. Gemini Live 1 and Gemini Live Duplex 1 can each use Gemini 4 Live settings or a separate API key, voice, instruction and search preference. You can switch models during a manual pause. Resume the call to restore the previous media settings. [Gemini Live 1](https://aistudio.google.com/docs/models/gemini-live-1) · [Proactive video](https://aistudio.google.com/docs/live-api/capabilities#proactive-video)

## Conversation controls

Use **Share conversation** to send a saved transcript as plain text. Open **Help and contact** for voice commands, release notes and support. On Windows, use **Help** on the home screen.

For Gemini 4 Live, Gemini Live 1 and GPT-Live, choose **Write a message** under **More conversation controls** on Android, iPhone, iPad or Mac. Android also offers a screen reader action and pauses video while the message editor is open. On Windows, use the message field and press Enter or select **Send**.

When web search is enabled, ask “Search the web for where I can buy something like this.” The active model can use the camera view to identify the item. In **Settings > Models and API key configuration**, change **Allow web search** for the model you use. On Windows, select **Save** to apply the change. Turning off search may reduce response time.

In Settings, choose a voice and preview it for the selected model. The Gemini voice list uses the interface language when a matching catalog is available. You can also edit the system instruction. A filled API key field shows a link to the provider’s billing page. Android saves Settings changes automatically. On Windows, select **Save** to apply them. Extra echo protection pauses microphone transmission while the assistant speaks.

Proactiview has 96 interface languages. The available voices depend on the selected model and language.

- Afrikaans, Akan, Albanian, Amharic, Arabic, Armenian, Assamese, Azerbaijani, Basque, Belarusian, Bengali, Bosnian
- Brazilian Portuguese, Bulgarian, Burmese, Catalan, Cebuano, Croatian, Czech, Danish, Dutch, English, Estonian, European Portuguese
- Faroese, Filipino, Finnish, French, Galician, Georgian, German, Greek, Gujarati, Hausa, Hebrew, Hindi
- Hungarian, Icelandic, Indonesian, Irish, Italian, Japanese, Kannada, Kazakh, Khmer, Kinyarwanda, Korean, Kurdish
- Latvian, Lithuanian, Macedonian, Malay, Malayalam, Maltese, Marathi, Mongolian, Māori, Nepali, Norwegian (Bokmål), Odia
- Oromo, Pashto, Persian, Polish, Punjabi, Quechua, Romanian, Romansh, Russian, Serbian, Simplified Chinese, Sindhi
- Sinhala, Slovak, Slovenian, Somali, Southern Sotho, Spanish, Swahili, Swedish, Tajik, Tamil, Telugu, Thai
- Traditional Chinese, Tswana, Turkish, Turkmen, Ukrainian, Urdu, Uzbek, Vietnamese, Welsh, Western Frisian, Wolof, Yoruba

Select **Share screen** under **More conversation controls** on Android, iPhone or iPad. On Mac, use **Share primary screen** in that same group. On Windows, select **Share primary screen** on the call screen. The shared screen replaces camera video. Android asks which screen or app to share. Select **Stop sharing screen** or **Turn on camera** to change the source again.

On Android and iPhone, Proactiview can turn on the flashlight when the rear-camera view becomes very dark during a call. Turning it off manually stops automatic lighting until the next call. The TalkBack actions on **More conversation controls** include **Toggle flashlight**. You can use those actions directly from the button.

You can switch to another app during a call. On Android, the Proactiview notification lets you reopen or end the call. On iPhone and iPad, the audio conversation continues in the background while iOS may pause camera capture.

On Android and iPhone, shake the phone during a call to pause the microphone, camera and screen sharing and turn off the flashlight. The assistant can finish the current reply. Shake again to restore the previous state. You can disable the gesture or change **Shake sensitivity** in Settings. On Android, a TalkBack request to lower the volume temporarily lets the reply continue. An incoming phone call interrupts it.

With the camera on, select **Take photo** during a call. On Android it is under **More conversation controls** and in the TalkBack actions for that button. The app’s menu keeps the selected control in place after a toggle. With the microphone on, try “Take a photo and name it letter,” “Take a photo when my whole face is in frame,” or “Take a screenshot.” Android asks for permission if the screen is not already shared. A name you say is kept when automatic naming is off.

A sound confirms that the image was saved. On Android and Windows, photo filenames begin with `img`, and screenshot filenames begin with `screen`. Settings has separate switches for automatic descriptions and the date and time in names. Both are on by default. Select **Open captured images** on the home screen to open the folder. You can choose a different folder in Settings on Android and Windows. The default is **Pictures/Proactiview**. On Android, Settings displays the shared storage path, typically `/storage/emulated/0/Pictures/Proactiview`. On Android 8 and 9, allow storage access to save to the default folder. Photos use the camera feed, which is around 640 × 480 on Android and has a longest side of up to 640 pixels on Windows. Screenshots are saved as JPEGs with a longest side of up to 1280 pixels. On iPhone and iPad, **Open captured images** shows Proactiview captures from the Photos library when access is allowed. On Mac, it opens **Pictures/Proactiview** in Finder.

## Shortcuts and keyboard controls

- On Android, open the launcher shortcut **Start conversation** from the app icon. You can also pin the shortcut from Settings. Open TalkBack's actions menu on a conversation to open, continue, rename, share, favorite, delete, or select it. You can also open these actions by long-pressing the conversation.
- On the Android call screen, hold Volume Up to capture the camera view or the shared screen. Hold Volume Down to end the call. A short press adjusts volume. In Settings, you can assign either hold to changing the model, flashlight, microphone, or camera, ending the call, capturing an image, or sending a preset message.
- On iPhone and iPad, open **Settings** or **Help and contact** and choose **Shortcuts and widget**. Open Apple Shortcuts to find **Start conversation**, **Shortcut 1** and **Shortcut 2**. The last two work during a call. By default, the first takes a photo and the second ends the call. Change either action in Proactiview settings. [How to set up Back Tap or a widget](Apple/README.md#shortcuts-and-widget)
- On Windows, create a Start menu conversation shortcut from Settings.
- During a Windows call, **Ctrl+Shift+M** toggles the microphone, **Ctrl+Shift+O** toggles the camera, **Ctrl+Shift+P** takes a photo, **Ctrl+Shift+S** toggles screen sharing, and **Ctrl+Shift+H** ends the call. Press **Ctrl+Shift+A** to pause the microphone and active video source, then press it again to restore them. Use **Settings > Keyboard shortcuts during calls** to change the combinations or let them work while another app is active.
- Mac uses the same call shortcuts as Windows, including **Control+Shift+P** for a photo. Each shortcut can be enabled globally in Settings.
- In Windows conversation history, **Delete** deletes the selected conversation after confirmation. In Favorites, **Delete** removes it from Favorites. Press **Shift+F10** for more actions. In a transcript, **Up/Down** moves by line. **Ctrl+Up/Down** moves between messages and announces the message to a screen reader. **Ctrl+Left/Right** moves by word. **Ctrl+Home/End** goes to the start or end.

## Move data between devices

Use **Export history and settings** and **Import history and settings** in Settings. Select **Include API keys** to include the configured keys in the export. Clear it to create a copy without keys. Importing that copy preserves the keys saved on the destination device. Import replaces the settings included in the file and adds conversations that are missing on the device. Conversations with matching IDs keep their local content.

During a call, the app sends microphone audio and frames from the active video source to the selected provider. The app stores saved transcripts locally. Exports contain readable transcripts and can include readable API keys.

The data file is UTF-8 JSON, up to 32 MiB. Its top-level fields are `format` (`"Proactiview"`), `version` (`1`), `settings`, and `conversations`.

- `settings` contains preferences such as `modelOrder`, `saveHistory`, `liveUseGemini`, `duplexUseGemini`, `voice` for Gemini, `openAiVoice` for GPT-Live, `duplexVoice` for Gemini Live Duplex 1, and `language`. The `prompts` object maps language tags to system instructions. An export with credentials can contain `apiKey` for Gemini, `openAiApiKey` for OpenAI, `liveApiKey` for Gemini Live 1 and `duplexApiKey` for Gemini Live Duplex 1.
- Mobile exports can also contain `callShortcutsMobile`. It stores both shortcut assignments and preset messages. Windows and Mac preserve it when importing and exporting the file.
- Each conversation contains `id` (UUID), `updatedAt` (Unix milliseconds), `name`, `favorite`, and `transcript`. Each transcript entry has `gemini` and `text`. Entries are stored in conversation order.

## Build from source

### Android

Use the JDK LTS version in [`.java-version`](.java-version) and install Android SDK Platform 37 with Build Tools 36.0.0. The Gradle wrapper verifies the distribution checksum. The Android Gradle plugin compiles Java and Kotlin for JVM 17.

From the repository root, run `gradlew.bat :app:testDebugUnitTest :app:assembleDebug :app:lintDebug` on Windows or `./gradlew :app:testDebugUnitTest :app:assembleDebug :app:lintDebug` on macOS and Linux. The APK is written to `app/build/outputs/apk/debug/app-debug.apk`. The debug app installs alongside the Google Play app.

### Windows

Install the .NET 10 SDK. Run `dotnet run --project PC/Proactiview.csproj` from the repository root.

To publish a self-contained executable, run this command.

```powershell
dotnet publish PC/Proactiview.csproj -c Release -r win-x64 --self-contained -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:EnableCompressionInSingleFile=true -p:DebugType=None -o PC/release
```

### iPhone, iPad, and Mac

The native SwiftUI implementation is maintained in [`Apple/`](Apple/). Install Xcode 16 or later and XcodeGen 2.38 or later, then follow the [Apple build and architecture guide](Apple/README.md).

