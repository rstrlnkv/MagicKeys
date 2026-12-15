; Generated with validated definitions by candidate.py. Isolated Windows VM only.
[Setup]
AppId={#Product}.Inno
AppName={#Product}
AppVersion={#Version}
AppVerName={#Product} {#Version} ({#Number})
VersionInfoVersion={#Version}.0
DefaultDirName={autopf}\{#Product}
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
#if (Product == "DIIISPL") && (Channel == "DEV")
; The Explorer DLL route cannot opt into a user-writable installation.
PrivilegesRequired=admin
#else
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
UsePreviousPrivileges=yes
#endif
UsePreviousAppDir=yes
UsePreviousTasks=yes
DisableProgramGroupPage=yes
DisableDirPage=yes
CloseApplications=no
RestartApplications=no
SetupLogging=no
OutputDir=.
OutputBaseFilename={#Stem}
UninstallDisplayIcon={app}\{#Product}.exe

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"
Name: "ru"; MessagesFile: "compiler:Languages\Russian.isl"

[CustomMessages]
en.Shortcut=Create a Start menu shortcut
ru.Shortcut=Создать ярлык в меню «Пуск»
en.Blocked=The installation is incompatible or could not be verified. Existing files were left in place.
ru.Blocked=Не удалось подтвердить совместимость установки. Существующие файлы сохранены.
en.Legacy=An MSI installation was detected. Use the supported MSI update route.
ru.Legacy=Обнаружена установка MSI. Обновите программу через установленную версию.

[Tasks]
Name: "shortcut"; Description: "{cm:Shortcut}"

#ifdef MigrationLab
; The marker reserves the directory before Inno records ownership.
; Remove only the empty application folder at uninstall.
[Dirs]
Name: "{app}"; Flags: uninsalwaysuninstall
#endif

[Files]
#ifdef MigrationLab
Source: "payload\{#Product}.exe"; DestDir: "{app}"; Flags: replacesameversion; AfterInstall: CommitProgram
#else
Source: "payload\{#Product}.exe"; DestDir: "{app}"; Flags: replacesameversion
#endif
Source: "payload\LICENSE.txt"; DestDir: "{app}"; Flags: ignoreversion
Source: "payload\README.md"; DestDir: "{app}"; Flags: ignoreversion
#if Product == "MagicKeys"
Source: "payload\layouts\*.xml"; DestDir: "{app}\layouts"; Flags: ignoreversion
#else
Source: "payload\MANUAL.md"; DestDir: "{app}"; Flags: ignoreversion
#if Channel == "DEV"
Source: "payload\DIIISPL.ExplorerTAP.dll"; DestDir: "{app}"; Flags: replacesameversion
#endif
#endif

[Icons]
Name: "{autoprograms}\{#Product}"; Filename: "{app}\{#Product}.exe"; Tasks: shortcut

[Registry]
Root: HKA; Subkey: "Software\{#Product}\Inno"; ValueType: string; ValueName: "InstallDir"; ValueData: "{app}"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\{#Product}\Inno"; ValueType: string; ValueName: "Version"; ValueData: "{#Version}"
Root: HKA; Subkey: "Software\{#Product}\Inno"; ValueType: string; ValueName: "Build"; ValueData: "{#Number}"
Root: HKA; Subkey: "Software\{#Product}\Inno"; ValueType: string; ValueName: "Phase"; ValueData: "{#Channel}"

[Code]
const
  StateKey = 'Software\{#Product}\Inno';

#ifdef MigrationLab
function OpenProgram(FileName: String; Access, Share, Security, Disposition, Flags: LongWord; Template: THandle): THandle;
  external 'CreateFileW@kernel32.dll stdcall';
function FlushProgram(FileHandle: THandle): Boolean;
  external 'FlushFileBuffers@kernel32.dll stdcall';
function CloseProgram(FileHandle: THandle): Boolean;
  external 'CloseHandle@kernel32.dll stdcall';

procedure CommitProgram;
var
  ProgramFile: THandle;
begin
  // Flush the actual first payload before proceeding to supporting files.
  // Never create a missing file or follow a reparse point.
  ProgramFile := OpenProgram(ExpandConstant('{app}\{#Product}.exe'), $40000000, 1, 0, 3, $00200000, 0);
  try
    if not FlushProgram(ProgramFile) then RaiseException(CustomMessage('Blocked'));
  finally
    CloseProgram(ProgramFile);
  end;
end;
#endif

function NewerBuild(const OldBuild: String): Boolean;
var
  I: Integer;
  Candidate: String;
begin
  Result := False;
  if OldBuild = '' then Exit;
  if OldBuild[1] = '0' then Exit;
  for I := 1 to Length(OldBuild) do
    if (OldBuild[I] < '0') or (OldBuild[I] > '9') then Exit;
  Candidate := '{#Number}';
  Result := (Length(Candidate) > Length(OldBuild)) or
    ((Length(Candidate) = Length(OldBuild)) and (CompareStr(Candidate, OldBuild) > 0));
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Installer, Products: Variant;
  Root, Other: Integer;
  PreviousDir, PreviousVersion, PreviousBuild, PreviousPhase, SelectedDir: String;
  OldVersion, CandidateVersion: Int64;
#ifdef MigrationLab
  Attempt, Parent, Prepared: String;
  Ticket: AnsiString;
  I: Integer;
#endif
begin
  Result := CustomMessage('Blocked');
  try
    Installer := CreateOleObject('WindowsInstaller.Installer');
    Products := Installer.RelatedProducts('{' + '{#Family}' + '}');
    if (Products.Count <> 0) or RegValueExists(HKLM64, 'Software\{#Product}', 'InstallFolder') then
    begin
      Result := CustomMessage('Legacy');
      Exit;
    end;
    if IsAdminInstallMode then
    begin
      Root := HKLM64;
      Other := HKCU;
    end
    else
    begin
      Root := HKCU;
      Other := HKLM64;
    end;
    if RegKeyExists(Other, StateKey) then Exit;
    SelectedDir := ExpandConstant('{app}');
    // An elevated installation must never reuse a user-selected writable directory.
    if CompareText(SelectedDir, ExpandConstant('{autopf}\{#Product}')) <> 0 then Exit;
    if RegKeyExists(Root, StateKey) then
    begin
      if not RegQueryStringValue(Root, StateKey, 'InstallDir', PreviousDir) then Exit;
      if CompareText(SelectedDir, PreviousDir) <> 0 then Exit;
      if not RegQueryStringValue(Root, StateKey, 'Version', PreviousVersion) then Exit;
      if not RegQueryStringValue(Root, StateKey, 'Build', PreviousBuild) then Exit;
      if not RegQueryStringValue(Root, StateKey, 'Phase', PreviousPhase) then Exit;
      if (PreviousPhase <> 'DEV') and (PreviousPhase <> 'STABLE') then Exit;
      if not StrToVersion(PreviousVersion, OldVersion) then Exit;
      if not StrToVersion('{#Version}', CandidateVersion) then Exit;
      // A higher reservation cannot downgrade Stable to Dev or replace a frozen Stable.
      if (ComparePackedVersion(CandidateVersion, OldVersion) = 0) and (PreviousPhase = 'STABLE') then Exit;
      if (ComparePackedVersion(CandidateVersion, OldVersion) < 0) or not NewerBuild(PreviousBuild) then Exit;
    end
    else if DirExists(SelectedDir) then Exit;
#if (Product == "DIIISPL") && (Channel != "DEV")
    if FileExists(SelectedDir + '\DIIISPL.ExplorerTAP.dll') then Exit;
#endif
#ifdef MigrationLab
    if not RegKeyExists(Root, StateKey) then
    begin
      if not IsAdminInstallMode then Exit;
      Attempt := ExpandConstant('{param:MIGRATIONID|}');
      if Length(Attempt) <> 32 then Exit;
      for I := 1 to 32 do
        if Pos(Attempt[I], '0123456789abcdef') = 0 then Exit;
      Parent := SelectedDir + '.Migration\' + Attempt;
      if CompareText(ExpandConstant('{src}'), Parent) <> 0 then Exit;
      Prepared := Parent + '\prepared';
      if not LoadStringFromFile(Prepared + '\.migration-id', Ticket) then Exit;
      if String(Ticket) <> Attempt then Exit;
      // The controller flushed the ticket before removing the old owner.
      // Rename never merges with an existing application directory.
      if not RenameFile(Prepared, SelectedDir) then Exit;
    end;
#endif
    Result := '';
  except
    Result := CustomMessage('Blocked');
  end;
end;
