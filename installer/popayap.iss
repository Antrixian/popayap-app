; Windows installer for PopaYap (Inno Setup 6).
; CI builds it with:
;   ISCC /DAppVersion=1.1.0 /DSourceDir=<Release folder> /DOutDir=<dir> installer\popayap.iss
;
; Installs once for all Windows accounts, into C:\Program Files\PopaYap.
; Windows asks for an administrator (UAC) at each install and update.
; Chats and settings live in each account's %APPDATA%\PopaYap and are not
; touched, so each account is its own PopaYap user.
; Up to 1.4.5 PopaYap installed per account, into
; %LOCALAPPDATA%\Programs\PopaYap. The app removes that old copy when it
; first runs from the new place (lib/core/old_install.dart).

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
DefaultDirName={autopf}\PopaYap
DisableDirPage=yes
DisableProgramGroupPage=yes
DisableReadyPage=yes
PrivilegesRequired=admin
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
; PopaYap keeps running in the tray. The [Code] section below waits for
; it to quit (mutex PopaYapSingleInstance, see windows/runner/main.cpp)
; before files are copied.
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

[Code]
// In-app updates run this installer with /SILENT /UPDATE=1 and then quit
// the app. Setup then waits for the app to end, ends it after 20 s if it
// is still running, installs, and opens PopaYap again (also when the
// install failed, so the user is never left without the app).
const
  AppMutexName = 'PopaYapSingleInstance';

var
  Relaunch: Boolean;

function IsUpdate: Boolean;
begin
  Result := ExpandConstant('{param:UPDATE|0}') = '1';
end;

function WaitForAppToQuit(Seconds: Integer): Boolean;
var
  I: Integer;
begin
  I := 0;
  while CheckForMutexes(AppMutexName) and (I < Seconds * 4) do
  begin
    Sleep(250);
    I := I + 1;
  end;
  Result := not CheckForMutexes(AppMutexName);
end;

procedure EndApp;
var
  Code: Integer;
begin
  Log('PopaYap still running: ending it');
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /IM popayap.exe', '', SW_HIDE, ewWaitUntilTerminated, Code);
  WaitForAppToQuit(10);
end;

// Another Windows account can be signed in at the same time (fast user
// switching) and run PopaYap from the same folder. Setup cannot see its
// mutex, and Windows does not let us replace files in use, so end all
// copies. Chats are safe, and transfers continue later.
procedure EndAppInAllAccounts;
var
  Code: Integer;
begin
  if not FileExists(ExpandConstant('{app}\popayap.exe')) then
    Exit;
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /IM popayap.exe', '', SW_HIDE, ewWaitUntilTerminated, Code);
  Log(Format('Ended PopaYap in all accounts (taskkill %d)', [Code]));
  if Code = 0 then
    Sleep(1000);
end;

// Lets other computers reach PopaYap on private networks. Without this,
// each new install place shows the Windows Firewall question again, and a
// standard account cannot answer it.
procedure RemoveFirewallRules;
var
  Code: Integer;
begin
  Exec(ExpandConstant('{sys}\netsh.exe'), 'advfirewall firewall delete rule name=all program="' + ExpandConstant('{app}\popayap.exe') + '"',
       '', SW_HIDE, ewWaitUntilTerminated, Code);
end;

procedure AddFirewallRule;
var
  Code: Integer;
begin
  RemoveFirewallRules;
  Exec(ExpandConstant('{sys}\netsh.exe'), 'advfirewall firewall add rule name="PopaYap" dir=in action=allow profile=private,domain program="' + ExpandConstant('{app}\popayap.exe') + '"',
       '', SW_HIDE, ewWaitUntilTerminated, Code);
  Log(Format('Firewall rule added (netsh %d)', [Code]));
end;

function AskUserToQuit(Action: String): Boolean;
begin
  Result := True;
  while CheckForMutexes(AppMutexName) do
  begin
    if MsgBox('PopaYap is running. Quit it first: right-click the PopaYap icon in the taskbar tray and choose Quit PopaYap. Then click OK to ' + Action + '.',
              mbInformation, MB_OKCANCEL) = IDCANCEL then
    begin
      Result := False;
      Exit;
    end;
  end;
end;

function InitializeSetup: Boolean;
var
  Ready: String;
begin
  Result := True;
  // Tells the app that the user allowed the update, so it can quit now.
  // Before this, the app stays open (the user can still say No to Windows).
  Ready := ExpandConstant('{param:READY|}');
  if Ready <> '' then
    SaveStringToFile(Ready, 'ready', False);
  if IsUpdate or WizardSilent then
  begin
    // A silent setup cannot ask, so it ends the app after 20 s.
    Relaunch := IsUpdate;
    Log('Waiting for PopaYap to quit');
    if not WaitForAppToQuit(20) then
      EndApp;
    Sleep(500);
  end
  else
    Result := AskUserToQuit('install');
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  EndAppInAllAccounts;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssPostInstall then
    AddFirewallRule;
end;

function InitializeUninstall: Boolean;
begin
  Result := True;
  if UninstallSilent then
  begin
    if not WaitForAppToQuit(20) then
      EndApp;
  end
  else
    Result := AskUserToQuit('uninstall');
end;

// Removes "start at login" and the notification registration of every
// account that is signed in. In other accounts a "start at login" entry
// can stay; Windows ignores it because the file is gone.
procedure RemoveAccountRegistration;
var
  Sids: TArrayOfString;
  I: Integer;
begin
  if not RegGetSubkeyNames(HKEY_USERS, '', Sids) then
    Exit;
  for I := 0 to GetArrayLength(Sids) - 1 do
  begin
    RegDeleteValue(HKEY_USERS, Sids[I] + '\Software\Microsoft\Windows\CurrentVersion\Run', 'PopaYap');
    RegDeleteKeyIncludingSubkeys(HKEY_USERS, Sids[I] + '\Software\Classes\AppUserModelId\PopaYap.PopaYap.Desktop');
    RegDeleteKeyIncludingSubkeys(HKEY_USERS, Sids[I] + '\Software\Classes\CLSID\{6f0b6a52-8c3e-4d4b-9a8e-2f6f1d6c7b10}');
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then
  begin
    EndAppInAllAccounts;
    RemoveFirewallRules;
    RemoveAccountRegistration;
  end;
end;

procedure DeinitializeSetup;
var
  Exe: String;
  Code: Integer;
begin
  if not Relaunch then
    Exit;
  try
    Exe := ExpandConstant('{app}\popayap.exe');
  except
    Exe := ExpandConstant('{autopf}\PopaYap\popayap.exe');
  end;
  if FileExists(Exe) and not CheckForMutexes(AppMutexName) then
  begin
    Log('Opening ' + Exe);
    // As the user who started the update, not as administrator (that can be
    // another account, with other chats).
    ExecAsOriginalUser(Exe, '', ExtractFileDir(Exe), SW_SHOWNORMAL, ewNoWait, Code);
  end;
end;
