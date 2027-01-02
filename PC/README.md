# Proactiview for Windows

Proactiview lets blind and low-vision people ask about their surroundings and hear live descriptions of the camera view. It supports Google’s Gemini 4 Live, Gemini Live 1 and Gemini Live Duplex 1, and OpenAI’s GPT-Live-1.2.

[Download the latest Windows x64 release](https://github.com/paoscripts/Proactiview/releases/latest/download/Proactiview-Windows-x64.zip)

## GPT-Live-1.2

Enter an OpenAI Platform API key for a project that can use Live sessions. In **Settings > Models and API key configuration**, choose the OpenAI tab and select a voice to hear a sample. [OpenAI Platform API keys](https://platform.openai.com/api-keys) · [GPT-Live-1.2](https://developers.openai.com/api/docs/models/gpt-live-1.2)

GPT-Live audio, camera and screen sharing use Microsoft Edge WebView2 Runtime. Each provider has its own API key, selected voice and web search setting. OpenAI web search starts off. [WebView2 Runtime](https://developer.microsoft.com/microsoft-edge/webview2/)

## Model order and switching

Use **Shift+Up** or **Shift+Down** to move a model in the list. Proactiview starts with the first model that has a key. Gemini Live 1 and Gemini Live Duplex 1 use the Gemini 4 Live settings by default. Each can have its own key, voice, instructions and search preference. Use **Switch model** during a call to move to the next configured model. Proactiview can also switch automatically after a connection failure or a quota limit.

Choose **Talk to a model of your choice** on the home screen to select a model for one call. You can switch models during a manual pause. Use **Shift+F10** on either start button or on the end button to change whether to save the current call. Set the default in Settings.

## Get started

1. Extract the ZIP to a writable folder and run `Proactiview.exe`. The package includes .NET.
2. On the welcome screen, set the model order, paste at least one API key with **Ctrl+V** and select **Get started**. You can also import a Proactiview data file. [Gemini API keys](https://aistudio.google.com/apikey) · [OpenAI Platform API keys](https://platform.openai.com/api-keys)
3. Select **Start conversation**. Both the microphone and the camera start on. Proactiview uses the last selected camera, or prefers a rear camera on first use.
4. Wait for the connection sound before speaking. Separate sounds indicate when the call ends and when you turn the microphone or camera on or off. To hang up by voice, say “End this call.”

If a device is unavailable, check the permissions for desktop apps in Windows privacy settings. A call stays active when the window is minimized and ends when the window is closed.

For Gemini 4 Live, Gemini Live 1 and GPT-Live, enter text in the message field during a call. Press Enter or select **Send**. Gemini Live Duplex 1 uses voice input.

With the camera on, select **Take photo** or press **Ctrl+Shift+P**. You can also say “Take a photo and name it letter,” “Take a photo when my whole face is in frame,” or “Take a screenshot.” A sound confirms the save. Photo filenames begin with `img`, and screenshot filenames begin with `screen`. Settings lets you control automatic descriptions and date and time separately. The default folder is **Pictures/Proactiview**. Select **Open captured images** on the home screen to open it. Use Settings to choose a different folder.

Proactiview checks GitHub at startup and downloads verified updates, including newer builds of the same version. **Open update** opens the ZIP. Close the app before replacing the executable in the same folder as your `settings.json`.

## Use the keyboard

- **Tab** and **Shift+Tab** move between controls. **Alt+Left Arrow** returns to the previous view.
- During a call, **Ctrl+Shift+M** toggles the microphone, **Ctrl+Shift+O** the camera, **Ctrl+Shift+P** takes a photo, and **Ctrl+Shift+S** toggles screen sharing. **Ctrl+Shift+A** pauses the microphone and active video source and restores them on the next press. **Ctrl+Shift+H** ends the call.
- In history, **Enter** opens the selected conversation and **Delete** deletes it after confirmation. In Favorites, **Delete** removes it from Favorites. **Shift+F10** opens conversation actions. When selecting multiple entries, **Delete** acts on the checked entries.
- In a transcript, **Up/Down** moves by line. **Ctrl+Up/Down** moves between messages and announces the message to a screen reader. **Ctrl+Left/Right** moves by word. **Ctrl+Home/End** goes to the start or end. In a saved conversation, **Tab** goes directly from the transcript to **Continue conversation**. Expand **Live transcript** to read the current call.
- Select **Continue conversation** below a saved transcript to give the selected model the latest portion as context. New turns appear in the same history entry.

## Settings

- Select a voice to hear a sample. The voice list uses the selected interface language when Gemini provides a catalog for it. Proactiview caches samples locally for up to seven days.
- Edit the system instruction for the selected language. **Restore default** appears when the instruction differs from the default. **Save** applies the changes.
- Open **Keyboard shortcuts during calls** to change the key combinations or make individual shortcuts global.
- If the assistant repeatedly interrupts itself, enable **Extra echo protection**. The app pauses microphone transmission while the assistant speaks.
- Clear **Allow web search** for the selected model and save to turn off searching in new conversations.
- The credit balance button opens the billing page for the chosen provider. [Gemini billing](https://aistudio.google.com/billing) · [OpenAI billing](https://platform.openai.com/settings/organization/billing/overview)
- Use **Create Start menu call shortcut** to launch `Proactiview.exe --call` from Start. Create the shortcut again if you move the app.

## Data file

`settings.json` next to `Proactiview.exe` stores settings, credentials and conversation history. The Gemini key and transcripts are readable in this file. The OpenAI key and any separate Live 1 or Duplex key are protected for the current Windows user. Use the export option to move keys between devices.

Use **Export history and settings** for a portable copy. The **Include API keys** checkbox above the export button is selected by default. Clear it to export without keys. Importing that copy preserves the destination device's keys.

On upgrade, the app reads earlier settings from beside the executable or from `%LOCALAPPDATA%\Proactiview\settings.json` and copies history from `%LOCALAPPDATA%\Proactiview\History` into the combined file.

## Build

Install the .NET 10 SDK. From the `PC` folder, run `dotnet run --project Proactiview.csproj`. To publish the self-contained Windows x64 executable, run this command.

```powershell
dotnet publish Proactiview.csproj -c Release -r win-x64 --self-contained -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:EnableCompressionInSingleFile=true -p:DebugType=None -o release
```

