; cspell:words autopf autoprograms filesandordirs ignoreversion postinstall recursesubdirs skipifsilent
; The Windows installer, built with Inno Setup by scripts/windows-package.bash, which defines
; AppVersion, BundleDir, OutputDir and OutputName, and Sign when there is a certificate.

[Setup]
; Never change this: it is how an update finds the version already installed.
AppId={{6E0B7F3C-52C5-4C0B-9C53-6E3C0A6D8B51}
AppName=Quark by AutoButler
AppVersion={#AppVersion}
AppPublisher=Autobutler LLC
VersionInfoVersion={#AppVersion}
; Installs for this user only, so it never asks for an administrator.
PrivilegesRequired=lowest
DefaultDirName={autopf}\Quark
DisableProgramGroupPage=yes
; The desktop app supports Windows 11 on x64, and on Arm under emulation.
MinVersion=10.0.22000
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\quark.exe
UninstallDisplayName=Quark by AutoButler
WizardStyle=modern
OutputDir={#OutputDir}
OutputBaseFilename={#OutputName}
#ifdef Sign
SignTool=quark
SignedUninstaller=yes
#endif

[InstallDelete]
; An update must not leave behind what the new version no longer ships.
Type: files; Name: "{app}\*.dll"
Type: filesandordirs; Name: "{app}\data"

[Files]
Source: "{#BundleDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs

[Icons]
Name: "{autoprograms}\Quark by AutoButler"; Filename: "{app}\quark.exe"

[Run]
Filename: "{app}\quark.exe"; Description: "Open Quark"; Flags: nowait postinstall skipifsilent
