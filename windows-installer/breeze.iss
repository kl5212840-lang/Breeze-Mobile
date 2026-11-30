; Local Inno Setup 6.3+ / 7 installer for the x64 Breeze Mobile payload.
#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef VersionQuad
  #define VersionQuad "0.0.0.0"
#endif
#ifndef StageDir
  #define StageDir "..\build\windows\x64\runner\Release"
#endif
#ifndef OutputDir
  #define OutputDir "..\build\windows\installer"
#endif

[Setup]
AppId={{B7E3D0F4-6C1A-4F3E-9B2A-8D5C7E1F4A60}
AppName=Breeze
AppVersion={#AppVersion}
AppPublisher=Breeze
AppPublisherURL=https://github.com/kl5212840-lang/Breeze-Mobile
DefaultDirName={code:GetDefaultDir}
DefaultGroupName=Breeze
DisableProgramGroupPage=yes
UsePreviousAppDir=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
MinVersion=10.0
OutputDir={#OutputDir}
OutputBaseFilename=windows-installer
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\Release\zephyr.exe
UninstallDisplayName=Breeze
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
RestartApplications=no
VersionInfoCompany=Breeze
VersionInfoProductName=Breeze
VersionInfoVersion={#VersionQuad}
VersionInfoProductVersion={#VersionQuad}

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"
Name: "chinesesimplified"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"

[CustomMessages]
en.CloseBreeze=Close Breeze from its tray menu, then retry.
chinesesimplified.CloseBreeze=请从系统托盘退出 Breeze 后重试。

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "{#StageDir}\*"; DestDir: "{app}\Release"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{userprograms}\Breeze"; Filename: "{app}\Release\zephyr.exe"; WorkingDir: "{app}\Release"
Name: "{userdesktop}\Breeze"; Filename: "{app}\Release\zephyr.exe"; WorkingDir: "{app}\Release"; Tasks: desktopicon

[Run]
Filename: "{app}\Release\zephyr.exe"; WorkingDir: "{app}\Release"; Description: "{cm:LaunchProgram,Breeze}"; Flags: nowait postinstall skipifsilent

[Code]
const
  LegacyUninstallKey =
    'Software\Microsoft\Windows\CurrentVersion\Uninstall\Breeze';

function FindRunnerWindow(const ClassName, WindowName: String): HWND;
  external 'FindWindowW@user32.dll stdcall';

function ReadLegacyDir(var Dir: String): Boolean;
var
  Command, LegacyScript: String;
begin
  Result := False;
  if not RegQueryStringValue(HKCU, LegacyUninstallKey, 'InstallLocation', Dir)
     or (Dir = '')
     or not RegQueryStringValue(HKCU, LegacyUninstallKey, 'UninstallString', Command) then
    Exit;
  Dir := RemoveBackslashUnlessRoot(Dir);
  LegacyScript := AddBackslash(Dir) + 'uninstall.bat';
  Result := (CompareText(RemoveQuotes(Command), LegacyScript) = 0)
    and FileExists(AddBackslash(Dir) + 'Release\zephyr.exe');
end;

function GetDefaultDir(Param: String): String;
var
  Dir: String;
begin
  if ReadLegacyDir(Dir) then
    Result := Dir
  else
    Result := ExpandConstant('{localappdata}\breeze');
end;

function RequestBreezeExit: Boolean;
var
  Attempt, ResultCode: Integer;
begin
  Result := FindRunnerWindow('FLUTTER_RUNNER_WIN32_WINDOW', 'zephyr') = 0;
  if Result then
    Exit;

  { Any connection to this pipe requests the app's own graceful shutdown. }
  Exec(ExpandConstant('{cmd}'),
    '/c echo. > \\.\pipe\zephyr_shutdown_signal',
    '', SW_HIDE, ewWaitUntilTerminated, ResultCode);

  for Attempt := 1 to 20 do
  begin
    Sleep(500);
    Result := FindRunnerWindow('FLUTTER_RUNNER_WIN32_WINDOW', 'zephyr') = 0;
    if Result then
      Exit;
  end;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  if not RequestBreezeExit then
    Result := CustomMessage('CloseBreeze');
end;

function InitializeUninstall: Boolean;
begin
  Result := RequestBreezeExit;
  if not Result then
    SuppressibleMsgBox(CustomMessage('CloseBreeze'), mbError, MB_OK, IDOK);
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  OldDir, AppDir, OldPrefix, AppPrefix: String;
begin
  if (CurStep <> ssPostInstall) or not ReadLegacyDir(OldDir) then
    Exit;

  AppDir := RemoveBackslashUnlessRoot(ExpandConstant('{app}'));
  OldPrefix := Uppercase(AddBackslash(OldDir));
  AppPrefix := Uppercase(AddBackslash(AppDir));
  { Retire the old uninstaller only if its recursive deletion could reach
    this installation or the two roots share content. Leave files in place. }
  if (Pos(OldPrefix, AppPrefix) = 1) or (Pos(AppPrefix, OldPrefix) = 1) then
  begin
    DeleteFile(AddBackslash(OldDir) + 'uninstall.bat');
    RegDeleteKeyIncludingSubkeys(HKCU, LegacyUninstallKey);
  end;
end;
