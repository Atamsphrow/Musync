; L'installateur de Musync pour Windows (Inno Setup 6.3 ou plus récent).
;
;   flutter build windows --release
;   iscc /DAppVersion=2.15.0 windows\installer\musync.iss
;
; Pour l'utilisateur seul, sans droits d'administrateur. La bibliothèque, les
; favoris et les réglages vivent ailleurs (%APPDATA%\com.atamsphrow) : ni une
; mise à jour ni une désinstallation n'y touchent. Ce que le karaoké a
; téléchargé et préparé, qui peut peser 3 Go, part avec Musync.

#ifndef AppVersion
  #error Donnez la version : iscc /DAppVersion=x.y.z musync.iss
#endif
#ifndef Release
  #define Release "..\..\build\windows\x64\runner\Release"
#endif

[Setup]
; Ne jamais changer : c'est à lui que Windows reconnaît une mise à jour.
AppId={{6C1B5E0A-3F0D-4B7C-9A52-8E1D6F2C4B93}
AppName=Musync
AppVersion={#AppVersion}
AppVerName=Musync {#AppVersion}
AppPublisher=Atamsphrow
VersionInfoVersion={#AppVersion}
DefaultDirName={autopf}\Musync
DisableProgramGroupPage=yes
DisableDirPage=auto
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\musync.exe
UninstallDisplayName=Musync
OutputDir=..\..\build\windows\installer
OutputBaseFilename=Musync-{#AppVersion}-setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
; Musync resté près de l'horloge est fermé pour être remplacé.
CloseApplications=yes
RestartApplications=no
ChangesAssociations=yes

[Languages]
Name: "fr"; MessagesFile: "compiler:Languages\French.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; Flags: unchecked

[InstallDelete]
; Les ressources d'une version précédente ne doivent pas s'accumuler.
Type: filesandordirs; Name: "{app}\data"

[UninstallDelete]
; Voir karaokeFolderProvider.
Type: filesandordirs; Name: "{localappdata}\com.atamsphrow\Musync\karaoke"

[Files]
Source: "{#Release}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Musync"; Filename: "{app}\musync.exe"
Name: "{autodesktop}\Musync"; Filename: "{app}\musync.exe"; Tasks: desktopicon

[Registry]
; « Ouvrir avec › Musync », sans prendre la place du lecteur habituel : c'est
; à l'utilisateur de le choisir par défaut.
#define Classes "Software\Classes"
#define OpenCommand '""{app}\musync.exe"" ""%1""'
Root: HKA; Subkey: "{#Classes}\Musync.Audio"; ValueType: string; ValueData: "Morceau de musique"; Flags: uninsdeletekey
Root: HKA; Subkey: "{#Classes}\Musync.Audio\DefaultIcon"; ValueType: string; ValueData: "{app}\musync.exe,0"
Root: HKA; Subkey: "{#Classes}\Musync.Audio\shell\open"; ValueType: string; ValueName: "MultiSelectModel"; ValueData: "Player"
Root: HKA; Subkey: "{#Classes}\Musync.Audio\shell\open\command"; ValueType: string; ValueData: "{#OpenCommand}"
Root: HKA; Subkey: "{#Classes}\Applications\musync.exe"; ValueType: string; ValueName: "FriendlyAppName"; ValueData: "Musync"; Flags: uninsdeletekey
Root: HKA; Subkey: "{#Classes}\Applications\musync.exe\shell\open\command"; ValueType: string; ValueData: "{#OpenCommand}"
; Paramètres de Windows › Applications par défaut.
#define Capabilities "Software\com.atamsphrow\Musync\Capabilities"
Root: HKA; Subkey: "{#Capabilities}"; ValueType: string; ValueName: "ApplicationName"; ValueData: "Musync"; Flags: uninsdeletekey
Root: HKA; Subkey: "{#Capabilities}"; ValueType: string; ValueName: "ApplicationDescription"; ValueData: "Lecteur de musique avec paroles"
Root: HKA; Subkey: "Software\RegisteredApplications"; ValueType: string; ValueName: "Musync"; ValueData: "{#Capabilities}"; Flags: uninsdeletevalue

; Les mêmes extensions que DesktopAudioQuery.extensions.
#dim Extensions[9] {".mp3", ".m4a", ".flac", ".ogg", ".oga", ".opus", ".wav", ".aac", ".wma"}
#define I 0
#sub Extension
Root: HKA; Subkey: "{#Classes}\{#Extensions[I]}\OpenWithProgids"; ValueType: string; ValueName: "Musync.Audio"; ValueData: ""; Flags: uninsdeletevalue
Root: HKA; Subkey: "{#Classes}\Applications\musync.exe\SupportedTypes"; ValueType: string; ValueName: "{#Extensions[I]}"; ValueData: ""
Root: HKA; Subkey: "{#Capabilities}\FileAssociations"; ValueType: string; ValueName: "{#Extensions[I]}"; ValueData: "Musync.Audio"
#endsub
#for {I = 0; I < 9; I++} Extension

[Run]
Filename: "{app}\musync.exe"; Description: "{cm:LaunchProgram,Musync}"; Flags: nowait postinstall skipifsilent

[Code]
{ Le nom que pose windows/runner/single_instance.cpp. }
function InitializeUninstall(): Boolean;
begin
  Result := True;
  while Result and CheckForMutexes('Local\com.atamsphrow.musync') do
    Result := SuppressibleMsgBox(
      'Musync est encore ouvert, peut-être près de l’horloge.' + #13#10 +
      'Quittez-le (clic droit sur son icône › Quitter), puis réessayez.',
      mbError, MB_RETRYCANCEL, IDCANCEL) = IDRETRY;
end;
