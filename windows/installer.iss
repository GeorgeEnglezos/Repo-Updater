; Packs the release build into one setup exe. build.bat and build.sh compile
; this after `flutter build windows` and choose the output folder with -O.

#define AppName "Repo Updater"
#define AppExe "repo_updater.exe"
#define BuildDir SourcePath + "..\build\windows\x64\runner\Release"
; ISCC is 32-bit, so System32 would hand it the 32-bit DLLs from SysWOW64.
#define Runtime GetEnv("SystemRoot") + "\Sysnative"

[Setup]
; Identifies the app across versions, so never change it.
AppId={{F18F8CDC-8E20-45C3-80F7-45BFABB14389}
AppName={#AppName}
AppVersion={#GetVersionNumbersString(BuildDir + "\" + AppExe)}
AppPublisher=George Englezos
; Per-user install: no admin prompt.
PrivilegesRequired=lowest
DefaultDirName={autopf}\{#AppName}
DisableProgramGroupPage=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputBaseFilename=repo-updater-setup
SetupIconFile=runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#AppExe}
WizardStyle=modern
; Closing the window only hides the app in the tray, so it has to be forced.
CloseApplications=force

[Tasks]
Name: desktopicon; Description: "{cm:CreateDesktopIcon}"; Flags: unchecked

[Files]
Source: "{#BuildDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs
; The app won't start on a PC without the Visual C++ runtime.
Source: "{#Runtime}\msvcp140.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Runtime}\vcruntime140.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Runtime}\vcruntime140_1.dll"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon

[Registry]
; The app's launch at login entry, which would outlive it otherwise.
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueName: "{#AppName}"; Flags: dontcreatekey uninsdeletevalue
; The notification registration the app made for itself.
Root: HKCU; Subkey: "Software\Classes\AppUserModelId\RepoUpdater.RepoUpdater"; Flags: dontcreatekey uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\CLSID\{{6F0C1E0A-3B57-4C3F-9A55-2D1E7B8C4F10}"; Flags: dontcreatekey uninsdeletekey

[Run]
Filename: "{app}\{#AppExe}"; Description: "{cm:LaunchProgram,{#AppName}}"; Flags: nowait postinstall skipifsilent

[Code]
// The library and the saved sign-ins stay unless the user says otherwise. A
// silent uninstall, as an update may run, keeps them.
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if (CurUninstallStep = usPostUninstall) and not UninstallSilent and
     (SuppressibleMsgBox('Also remove your library and saved sign-ins?',
        mbConfirmation, MB_YESNO or MB_DEFBUTTON2, IDNO) = IDYES) then
    DelTree(ExpandConstant('{userappdata}\com.georgeenglezos\{#AppName}'), True, True, True);
end;

[UninstallRun]
Filename: "{sys}\taskkill.exe"; Parameters: "/f /im {#AppExe}"; Flags: runhidden; RunOnceId: "StopApp"
