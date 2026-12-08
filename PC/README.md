# Proactiview for Windows

Proactiview connects blind and low-vision users to Gemini 4 Live. With Proactive Video, Gemini can describe useful changes in the camera view without waiting for a question. [Gemini Live API documentation](https://aistudio.google.com/docs/live-api/capabilities#proactive-video)

[Download the latest Windows x64 release](https://github.com/paoscripts/Proactiview/releases/latest/download/Proactiview-Windows-x64.zip)

## Get started

1. Extract the ZIP to a writable folder and run `Proactiview.exe`. The package includes .NET.
2. Paste a Gemini API key with **Ctrl+V** on the welcome screen and select **Save**. You can also import a Proactiview data file. [Get a Gemini API key](https://aistudio.google.com/apikey)
3. Select **Start conversation**. Both the microphone and the camera start on. Proactiview uses the last selected camera, or prefers a rear camera on first use.
4. Wait for the connection sound before speaking. Separate sounds indicate when the call ends and when you turn the microphone or camera on or off. To hang up by voice, say “Gemini, end this call.”

If a device is unavailable, check the permissions for desktop apps in Windows privacy settings. A call stays active when the window is minimized and ends when the window is closed.

With the camera on, select **Take photo** or press **Ctrl+Shift+P**. You can also say “Gemini, take a photo and name it letter,” “Take a photo when my whole face is in frame,” or “Take a screenshot.” A sound confirms the save. Photo filenames begin with `img`, and screenshot filenames begin with `screen`. Settings lets you control automatic descriptions and date and time separately. The default folder is **Pictures/Proactiview**. Open it or choose a different folder in Settings.

Proactiview checks GitHub at startup and downloads verified updates. **Open update** opens the ZIP. Close the app before replacing the executable in the same folder as your `settings.json`.

## Use the keyboard

- **Tab** and **Shift+Tab** move between controls. **Alt+Left Arrow** returns to the previous view.
- During a call, **Ctrl+Shift+M** toggles the microphone, **Ctrl+Shift+O** the camera, **Ctrl+Shift+P** takes a photo, **Ctrl+Shift+S** toggles screen sharing, and **Ctrl+Shift+H** ends the call.
- In history, **Enter** opens the selected conversation and **Delete** deletes it after confirmation. In Favorites, **Delete** removes it from Favorites. **Shift+F10** opens conversation actions. When selecting multiple entries, **Delete** acts on the checked entries.
- In a transcript, **Up/Down** moves by line. **Ctrl+Up/Down** moves between messages and announces the message to a screen reader. **Ctrl+Left/Right** moves by word. **Ctrl+Home/End** goes to the start or end. In a saved conversation, **Tab** goes directly from the transcript to **Continue conversation**. Expand **Live transcript** to read the current call.
- Select **Continue conversation** below a saved transcript to provide Gemini with the latest portion as context. New turns appear in the same history entry.

## Settings

- Select a voice to hear a sample. The voice list uses the selected interface language when Gemini provides a catalog for it. Proactiview caches samples locally for up to seven days.
- Edit the system instruction for the selected language. **Restore default** fills in the default instruction. **Save** applies the changes.
- Open **Keyboard shortcuts during calls** to change the key combinations or make individual shortcuts global.
- If Gemini repeatedly interrupts itself, enable **Extra echo protection** before the next call. The app pauses microphone transmission while Gemini speaks.
- **Check credit balance in Google AI Studio** opens the billing page. [Gemini API billing](https://aistudio.google.com/docs/billing)
- Use **Create Start menu call shortcut** to launch `Proactiview.exe --call` from Start. Create the shortcut again if you move the app.

## Data file

`settings.json` next to `Proactiview.exe` stores settings, the API key, and conversation history. You can copy it to a phone and choose **Import history and settings** in Proactiview on Android. The file contains the key and transcripts in readable form. Store it securely.

Use **Export history and settings** for a portable copy. The **Include the API key** checkbox above the export button is selected by default. Clear it to export without the key. Importing that copy preserves the destination device's key.

On upgrade, the app reads earlier settings from beside the executable or from `%LOCALAPPDATA%\Proactiview\settings.json` and copies history from `%LOCALAPPDATA%\Proactiview\History` into the combined file.

## Build

Install the .NET 10 SDK. From the `PC` folder, run `dotnet run --project Proactiview.csproj`. To publish the self-contained Windows x64 executable, run this command.

```powershell
dotnet publish Proactiview.csproj -c Release -r win-x64 --self-contained -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:EnableCompressionInSingleFile=true -p:DebugType=None -o release
```

