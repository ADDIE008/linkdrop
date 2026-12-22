; Builds the Windows installer with Inno Setup 6 (https://jrsoftware.org).
; Run installer\package.ps1, which builds the app first.

#define Port "53317"

[Setup]
AppId={{6F1C2B9A-4E57-4B0C-9D3E-2A7C51B8E4D1}
AppName=LinkDrop
AppVersion=1.0.0
DefaultDirName={autopf}\LinkDrop
DefaultGroupName=LinkDrop
DisableProgramGroupPage=yes
UninstallDisplayIcon={app}\linkdrop.exe
OutputDir=..\dist
OutputBaseFilename=LinkDrop-Setup-1.0.0
Compression=lzma2
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; Needed to add the firewall rule.
PrivilegesRequired=admin
; The mutex the app holds while running.
AppMutex=LinkDrop.SingleInstance

[Tasks]
Name: desktopicon; Description: "Create a desktop shortcut"

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

[Icons]
Name: "{group}\LinkDrop"; Filename: "{app}\linkdrop.exe"
Name: "{autodesktop}\LinkDrop"; Filename: "{app}\linkdrop.exe"; Tasks: desktopicon

[Run]
; Remove old rules first: a "block" left by the Windows prompt would win.
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=all program=""{app}\linkdrop.exe"""; Flags: runhidden
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall add rule name=""LinkDrop"" dir=in action=allow program=""{app}\linkdrop.exe"" protocol=TCP localport={#Port} remoteip=localsubnet profile=any"; Flags: runhidden
; Not as administrator, or Windows would refuse files dragged onto it.
Filename: "{app}\linkdrop.exe"; Description: "Open LinkDrop"; Flags: nowait postinstall skipifsilent runasoriginaluser

[UninstallRun]
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=all program=""{app}\linkdrop.exe"""; Flags: runhidden; RunOnceId: "firewall"
