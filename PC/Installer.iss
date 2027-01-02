#ifndef MyAppVersion
  #define MyAppVersion "5.3.4.12"
#endif
#ifndef PublishDir
  #define PublishDir "bin\Release\net10.0-windows10.0.19041.0\win-x64\publish"
#endif
#ifndef OutputDir
  #define OutputDir "..\artifacts"
#endif

[Setup]
AppId={{8E98B119-106D-4CD9-96AD-63E52AABF0D8}
AppName=Proactiview
AppVersion={#MyAppVersion}
AppPublisher=Paulina Gajoch and Kazimierz Parzych
DefaultDirName={localappdata}\Programs\Proactiview
DefaultGroupName=Proactiview
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputDir={#OutputDir}
OutputBaseFilename=Proactiview-Windows-{#MyAppVersion}-Setup
SetupIconFile=Resources\Proactiview.ico
UninstallDisplayIcon={app}\Proactiview.exe
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible

[Languages]
Name: "polish"; MessagesFile: "compiler:Languages\Polish.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Files]
Source: "{#PublishDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Proactiview"; Filename: "{app}\Proactiview.exe"

[Run]
Filename: "{app}\Proactiview.exe"; Description: "Uruchom Proactiview"; Flags: nowait postinstall skipifsilent
