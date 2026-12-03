#ifndef AppVersion
  #error Run tool/build_windows_installer.ps1 to supply the version and build paths.
#endif
#ifndef AppVersionInfo
  #error AppVersionInfo is required.
#endif
#ifndef ReleaseDir
  #error ReleaseDir is required.
#endif
#ifndef RepoRoot
  #error RepoRoot is required.
#endif
#ifndef InstallerOutputDir
  #error InstallerOutputDir is required.
#endif

[Setup]
AppId={{6483DA54-ACAB-47A7-887B-C32C22A18D80}
AppName=WorkInsight Tracker
AppVersion={#AppVersion}
VersionInfoVersion={#AppVersionInfo}
AppPublisher=Kodex Technologies
DefaultDirName={localappdata}\Programs\WorkInsight Tracker
DefaultGroupName=WorkInsight Tracker
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64
ArchitecturesInstallIn64BitMode=x64
MinVersion=10.0
OutputDir={#InstallerOutputDir}
OutputBaseFilename=WorkInsightTracker-Setup-{#AppVersion}
SetupIconFile={#RepoRoot}\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\witrack.exe
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
CloseApplicationsFilter=witrack.exe,*.dll
RestartApplications=no
AppMutex=Local\WorkInsightTracker_SingleInstance_Mutex
ChangesAssociations=yes

[Tasks]
Name: "desktopicon"; Description: "Create a Desktop shortcut"; GroupDescription: "Additional shortcuts:"; Flags: unchecked

[Files]
Source: "{#ReleaseDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\WorkInsight Tracker"; Filename: "{app}\witrack.exe"; WorkingDir: "{app}"
Name: "{autodesktop}\WorkInsight Tracker"; Filename: "{app}\witrack.exe"; WorkingDir: "{app}"; Tasks: desktopicon

[Registry]
Root: HKCU; Subkey: "Software\Classes\witrack"; ValueType: string; ValueName: ""; ValueData: "URL:WorkInsight Tracker Protocol"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\witrack"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\witrack\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\witrack.exe"" ""%1"""
Root: HKCU; Subkey: "Software\Classes\workinsighttracker"; ValueType: string; ValueName: ""; ValueData: "URL:WorkInsight Tracker Protocol"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\workinsighttracker"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\workinsighttracker\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\witrack.exe"" ""%1"""

[Run]
Filename: "{app}\witrack.exe"; WorkingDir: "{app}"; Description: "Launch WorkInsight Tracker"; Flags: nowait postinstall skipifsilent

[Code]
function CloseTracker(Silent: Boolean): Boolean;
var
  ExitCode: Integer;
begin
  Result := True;
  if not CheckForMutexes('Local\WorkInsightTracker_SingleInstance_Mutex') then
    Exit;
  if not Silent then
    if MsgBox('Stop tracking and save your work before continuing. Setup needs to close WorkInsight Tracker.',
      mbConfirmation, MB_OKCANCEL) <> IDOK then
    begin
      Result := False;
      Exit;
    end;

  Exec(ExpandConstant('{sys}\taskkill.exe'), '/IM witrack.exe', '',
    SW_HIDE, ewWaitUntilTerminated, ExitCode);
  if CheckForMutexes('Local\WorkInsightTracker_SingleInstance_Mutex') then
  begin
    Result := False;
    if not Silent then
      if MsgBox('WorkInsight Tracker is still running. Force it to close? Unsaved tracking updates may be lost.',
        mbConfirmation, MB_YESNO) = IDYES then
      begin
        Exec(ExpandConstant('{sys}\taskkill.exe'), '/IM witrack.exe /F', '',
          SW_HIDE, ewWaitUntilTerminated, ExitCode);
        Result := not CheckForMutexes('Local\WorkInsightTracker_SingleInstance_Mutex');
      end;
    if not Result then
    begin
      Log('WorkInsight Tracker is still running; installation/uninstallation cancelled.');
      if not Silent then
        MsgBox('Close WorkInsight Tracker, then run Setup or uninstall again.', mbError, MB_OK);
    end;
  end;
end;

function InitializeSetup(): Boolean;
begin
  Result := CloseTracker(WizardSilent);
end;

function InitializeUninstall(): Boolean;
begin
  Result := CloseTracker(UninstallSilent);
end;