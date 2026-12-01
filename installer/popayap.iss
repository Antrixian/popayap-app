; Windows installer for PopaYap (Inno Setup 6).
; CI builds it with:
;   ISCC /DAppVersion=1.1.0 /DSourceDir=<Release folder> /DOutDir=<dir> installer\popayap.iss
;
; Installs for the current user only (no admin rights), into
; %LOCALAPPDATA%\Programs\PopaYap, so the in-app updater can replace files.
; Chats and settings live in %APPDATA%\PopaYap and are not touched.

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\build\windows\x64\runner\Release"
#endif
#ifndef OutDir
  #define OutDir "."
#endif

[Setup]
AppId={{8C1E2B47-3D5A-4F7B-9E61-2A0C5B9D4E13}
AppName=PopaYap
AppVersion={#AppVersion}
AppVerName=PopaYap {#AppVersion}
AppPublisher=PopaYap
AppPublisherURL=https://github.com/Antrixian/popayap-app
DefaultDirName={localappdata}\Programs\PopaYap
DisableDirPage=yes
DisableProgramGroupPage=yes
DisableReadyPage=yes
PrivilegesRequired=lowest
OutputDir={#OutDir}
OutputBaseFilename=PopaYap-windows-setup
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\popayap.exe
UninstallDisplayName=PopaYap
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64
ArchitecturesInstallIn64BitMode=x64
; PopaYap keeps running in the tray. Setup asks the user to quit it
; (tray icon, Quit PopaYap) before it copies files.
AppMutex=PopaYapSingleInstance
CloseApplications=no

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: unchecked

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion

[Icons]
; The AppUserModelID must match Notifier.windowsAppId in lib/ui/notifier.dart.
Name: "{autoprograms}\PopaYap"; Filename: "{app}\popayap.exe"; AppUserModelID: "PopaYap.PopaYap.Desktop"
Name: "{autodesktop}\PopaYap"; Filename: "{app}\popayap.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\popayap.exe"; Description: "Open PopaYap"; Flags: nowait postinstall skipifsilent

[Registry]
; Remove "start at login" and the notification registration on uninstall.
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: none; ValueName: "PopaYap"; Flags: uninsdeletevalue dontcreatekey
Root: HKCU; Subkey: "Software\Classes\AppUserModelId\PopaYap.PopaYap.Desktop"; Flags: uninsdeletekey dontcreatekey
Root: HKCU; Subkey: "Software\Classes\CLSID\{{6f0b6a52-8c3e-4d4b-9a8e-2f6f1d6c7b10}"; Flags: uninsdeletekey dontcreatekey
