; Inno Setup script for the Cave Restaurants Windows installer.
; Build: flutter build windows --release, then
;   ISCC.exe /DAppVersion=1.2.0 windows\installer\cave_restaurants.iss
; Output: build\installer\CaveRestaurants-<version>-windows-x64-setup.exe

#ifndef AppVersion
  #define AppVersion "1.2.0"
#endif

[Setup]
; Reverse-DNS identifier, matching the macOS and Linux bundle IDs.
AppId=technology.cave.restaurants
AppName=Cave Restaurants
AppVersion={#AppVersion}
AppPublisher=Cave
AppPublisherURL=https://disabled.invalid
AppSupportURL=https://disabled.invalid
AppUpdatesURL=https://disabled.invalid
DefaultDirName={autopf}\Cave Restaurants
DefaultGroupName=Cave Restaurants
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\..\build\installer
OutputBaseFilename=CaveRestaurants-{#AppVersion}-windows-x64-setup
SetupIconFile=cave_restaurants_setup.ico
UninstallDisplayIcon={app}\cave_restaurants.exe
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a &desktop shortcut"; GroupDescription: "Additional shortcuts:"

[Files]
Source: "..\..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

[Icons]
Name: "{group}\Cave Restaurants"; Filename: "{app}\cave_restaurants.exe"
Name: "{autodesktop}\Cave Restaurants"; Filename: "{app}\cave_restaurants.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\cave_restaurants.exe"; Description: "Launch Cave Restaurants"; Flags: nowait postinstall skipifsilent
