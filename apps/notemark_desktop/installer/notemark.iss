; Cubird Windows 安装包脚本（Inno Setup 6.5+）
; 编译入口：installer\build-installer.ps1
; 也可以手工编译：iscc /DAppVersion=1.0.0 apps\notemark_desktop\installer\notemark.iss
; ChineseSimplified.isl 取自 Inno Setup 上游 Files/Languages/ChineseSimplified.isl（6.5+）。
;
; 覆盖升级：应用退出后 Pi worker（Node）与 Codebase Memory 引擎进程可能仍在运行并占用
; 安装目录，Inno 的“关闭应用程序”（Restart Manager）关不掉这些无窗口子进程。
; 因此 [Code] 段在复制文件前按安装目录路径结束这些进程，见 stop-installed-processes.ps1。

#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif

#define AppName "Cubird"
#define AppExeName "notemark_desktop.exe"
#define AppIdValue "{{90C113CD-AFBB-42E0-8877-63D3EE0FBE5C}"

[Setup]
AppId={#AppIdValue}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher={#AppName}
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
OutputDir=..\dist
OutputBaseFilename=Cubird-{#AppVersion}-setup
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#AppExeName}
UninstallDisplayName={#AppName}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
PrivilegesRequired=lowest
ChangesEnvironment=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
CloseApplications=force
RestartApplications=no
VersionInfoVersion={#AppVersion}.0
VersionInfoProductName={#AppName}
VersionInfoProductVersion={#AppVersion}
VersionInfoDescription={#AppName} Setup

[Languages]
Name: "chinesesimplified"; MessagesFile: "ChineseSimplified.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked
Name: "pipath"; Description: "将 Pi CLI 加入当前用户 PATH"; GroupDescription: "可选组件："; Flags: checkedonce

; 整个 Release 目录必须一起安装：exe 依赖 dll、data\flutter_assets、Pi worker（内置 Pi CLI）、Pi CLI 启动器与 Codebase Memory 引擎。
[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
; 覆盖升级前结束安装目录下的残留进程；不随产品安装，只解包到临时目录供 [Code] 调用。
Source: "stop-installed-processes.ps1"; DestDir: "{tmp}"; Flags: dontcopy

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExeName}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExeName}"; Description: "{cm:LaunchProgram,{#AppName}}"; Flags: nowait postinstall skipifsilent

; 卸载只强制清理安装目录；用户数据与 boxed 释放目录由 [Code] 段在卸载完成后交互确认（静默卸载默认保留）。
[UninstallDelete]
Type: filesandordirs; Name: "{app}"

[Code]
const
  PiCliPathTask = 'pipath';
  AppRegKey = 'Software\Notemark';
  PiCliPathValueName = 'PiCliPathEntry';
  StopScriptName = 'stop-installed-processes.ps1';
  NM_HWND_BROADCAST = $FFFF;
  NM_WM_SETTINGCHANGE = $001A;
  NM_SMTO_ABORTIFHUNG = $0002;

var
  EnvChangedDuringUninstall: Boolean;
  PiPathHintLabel: TNewStaticText;

function SendMessageTimeout(
  hWnd: HWND;
  Msg: UINT;
  wParam: LongInt;
  lParam: string;
  fuFlags: UINT;
  uTimeout: UINT;
  var lpdwResult: Cardinal
): LongInt;
external 'SendMessageTimeoutW@user32.dll stdcall';

const
  NM_GWL_EXSTYLE = -20;
  NM_WS_EX_COMPOSITED = $02000000;

function GetWindowLong(hWnd: HWND; nIndex: Integer): LongInt;
external 'GetWindowLongW@user32.dll stdcall';

function SetWindowLong(hWnd: HWND; nIndex: Integer; dwNewLong: LongInt): LongInt;
external 'SetWindowLongW@user32.dll stdcall';

procedure BroadcastEnvironmentChange;
var
  MsgResult: Cardinal;
begin
  SendMessageTimeout(NM_HWND_BROADCAST, NM_WM_SETTINGCHANGE, 0, 'Environment', NM_SMTO_ABORTIFHUNG, 5000, MsgResult);
end;

// 启用合成双缓冲并把 Pi PATH 的长说明拆到静态文本标签，避免 TasksList 在现代样式下重绘闪烁。
procedure InitializeWizard;
var
  ExStyle: LongInt;
begin
  ExStyle := GetWindowLong(WizardForm.TasksList.Handle, NM_GWL_EXSTYLE);
  SetWindowLong(WizardForm.TasksList.Handle, NM_GWL_EXSTYLE, ExStyle or NM_WS_EX_COMPOSITED);

  WizardForm.TasksList.Height := WizardForm.TasksList.Height - ScaleY(40);
  PiPathHintLabel := TNewStaticText.Create(WizardForm.SelectTasksPage);
  PiPathHintLabel.Parent := WizardForm.SelectTasksPage;
  PiPathHintLabel.Left := WizardForm.TasksList.Left;
  PiPathHintLabel.Top := WizardForm.TasksList.Top + WizardForm.TasksList.Height + ScaleY(8);
  PiPathHintLabel.Width := WizardForm.TasksList.Width;
  PiPathHintLabel.Height := ScaleY(34);
  PiPathHintLabel.AutoSize := False;
  PiPathHintLabel.WordWrap := True;
  PiPathHintLabel.Font.Assign(WizardForm.Font);
  PiPathHintLabel.Font.Color := clGrayText;
  PiPathHintLabel.Caption := '说明：加入 PATH 后可供 magpie 等独立网关识别 Pi CLI；已运行的网关需重启后生效。';
end;

// 结束安装目录下的残留进程。
// 返回 -1 表示脚本没能运行（Exec 失败），否则返回仍存活的进程数。
// CheckOnly 为 True 时只计数，不动任何进程。
function RunStopProcessesScript(const ScriptFile, AppDir: string; CheckOnly: Boolean): Integer;
var
  SafeAppDir: string;
  Params: string;
  ResultCode: Integer;
begin
  SafeAppDir := RemoveBackslashUnlessRoot(AppDir);
  if (Length(SafeAppDir) > 0) and (SafeAppDir[Length(SafeAppDir)] = '\') then
    Delete(SafeAppDir, Length(SafeAppDir), 1);
  Params := '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + ScriptFile + '" -AppDir "' + SafeAppDir + '"';
  if CheckOnly then
    Params := Params + ' -Check';

  if not Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'), Params, '',
              SW_HIDE, ewWaitUntilTerminated, ResultCode) then
  begin
    Result := -1;
    Exit;
  end;
  Result := ResultCode;
end;

// PowerShell 不可用时的兜底：只按本产品独有的映像名结束进程树。
// 不能按 codebase-memory-mcp 的映像名结束，那会误杀单独安装的引擎。
procedure FallbackTaskKill;
var
  ResultCode: Integer;
begin
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /T /IM notemark_desktop.exe', '',
       SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /T /IM notemark_pi_worker.exe', '',
       SW_HIDE, ewWaitUntilTerminated, ResultCode);
end;

function AppStillRunningMessage: string;
begin
  Result :=
    'Cubird 仍在运行，安装目录中的文件被占用，无法覆盖升级。' + #13#10 + #13#10 +
    '请在任务管理器结束以下进程后重试：' + #13#10 +
    'notemark_desktop.exe、notemark_pi_worker.exe、codebase-memory-mcp.exe（位于安装目录内）。';
end;

// 覆盖升级前先结束应用及其子进程：Pi worker 与 Codebase Memory 引擎没有窗口，
// Restart Manager 关不掉，安装会卡在替换 exe 上。这里按安装目录路径过滤，
// 先请求关闭（让应用自行落盘），超时后再强制结束进程树。
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  AppDir: string;
  ScriptFile: string;
  Remaining: Integer;
begin
  Result := '';
  AppDir := ExpandConstant('{app}');
  if not DirExists(AppDir) then
    Exit;

  ScriptFile := ExpandConstant('{tmp}\' + StopScriptName);
  if not FileExists(ScriptFile) then
  begin
    try
      ExtractTemporaryFile(StopScriptName);
    except
      // 解包失败时退回按映像名结束，不阻断安装。
      FallbackTaskKill;
      Exit;
    end;
  end;

  Remaining := RunStopProcessesScript(ScriptFile, AppDir, True);
  if Remaining = 0 then
    Exit;
  if Remaining < 0 then
  begin
    FallbackTaskKill;
    Exit;
  end;

  if not WizardSilent then
  begin
    if MsgBox(
      '检测到 Cubird 正在运行，覆盖升级需要先关闭它和相关后台进程' + #13#10 +
      '（Pi worker、Codebase Memory 引擎）。' + #13#10 + #13#10 +
      '继续将关闭这些进程，未保存的编辑会丢失。是否继续？',
      mbConfirmation, MB_YESNO
    ) <> IDYES then
    begin
      Result := AppStillRunningMessage;
      Exit;
    end;
  end;

  Remaining := RunStopProcessesScript(ScriptFile, AppDir, False);
  if Remaining > 0 then
  begin
    FallbackTaskKill;
    Remaining := RunStopProcessesScript(ScriptFile, AppDir, False);
  end;
  if Remaining > 0 then
    Result := AppStillRunningMessage;
end;

// 归一化 PATH 条目用于判重：去首尾空白与尾随分隔符。
function NormalizePathEntry(const Value: string): string;
begin
  Result := Trim(Value);
  while (Length(Result) > 3) and ((Result[Length(Result)] = '\') or (Result[Length(Result)] = '/')) do
    Delete(Result, Length(Result), 1);
end;

// 判断当前用户 PATH 中是否已存在目标目录（大小写无关、忽略尾随斜杠）。
function UserPathContainsDir(const TargetDir: string): Boolean;
var
  Path: string;
  Rest: string;
  Item: string;
  NormalizedTarget: string;
  P: Integer;
begin
  Result := False;
  NormalizedTarget := NormalizePathEntry(TargetDir);
  if (NormalizedTarget = '') or (not RegQueryStringValue(HKCU, 'Environment', 'Path', Path)) then
    Exit;

  Rest := Path;
  while Rest <> '' do
  begin
    P := Pos(';', Rest);
    if P = 0 then
    begin
      Item := Rest;
      Rest := '';
    end
    else
    begin
      Item := Copy(Rest, 1, P - 1);
      Rest := Copy(Rest, P + 1, Length(Rest));
    end;
    if (Trim(Item) <> '') and (CompareText(NormalizePathEntry(Item), NormalizedTarget) = 0) then
    begin
      Result := True;
      Exit;
    end;
  end;
end;

// 从当前用户 PATH 中移除全部匹配 TargetDir 的条目；不触碰其他 PATH 项与未展开的 %VAR%。
function RemoveDirFromUserPath(const TargetDir: string): Boolean;
var
  Path: string;
  NormalizedTarget: string;
  Rest: string;
  Item: string;
  P: Integer;
begin
  Result := False;
  NormalizedTarget := NormalizePathEntry(TargetDir);
  if (NormalizedTarget = '') or (not RegQueryStringValue(HKCU, 'Environment', 'Path', Path)) then
    Exit;

  Rest := '';
  while Path <> '' do
  begin
    P := Pos(';', Path);
    if P = 0 then
    begin
      Item := Path;
      Path := '';
    end
    else
    begin
      Item := Copy(Path, 1, P - 1);
      Path := Copy(Path, P + 1, Length(Path));
    end;
    if (Trim(Item) <> '') and (CompareText(NormalizePathEntry(Item), NormalizedTarget) = 0) then
      Result := True
    else if Trim(Item) <> '' then
    begin
      if Rest <> '' then
        Rest := Rest + ';' + Item
      else
        Rest := Item;
    end;
  end;
  if Result then
  begin
    if Rest = '' then
      RegDeleteValue(HKCU, 'Environment', 'Path')
    else
      RegWriteExpandStringValue(HKCU, 'Environment', 'Path', Rest);
  end;
end;

// 去掉末尾多余分号再追加，避免原 PATH 以 ';' 结尾时拼出 ';;'。
function AppendUniqueUserPathEntry(const TargetDir: string): Boolean;
var
  Path: string;
  Entry: string;
begin
  Result := False;
  Entry := NormalizePathEntry(TargetDir);
  if Entry = '' then
    Exit;
  if UserPathContainsDir(Entry) then
    Exit;

  if RegQueryStringValue(HKCU, 'Environment', 'Path', Path) then
  begin
    Path := Trim(Path);
    while (Length(Path) > 0) and (Path[Length(Path)] = ';') do
      Delete(Path, Length(Path), 1);
    if Path <> '' then
      Path := Path + ';' + Entry
    else
      Path := Entry;
  end
  else
    Path := Entry;

  RegWriteExpandStringValue(HKCU, 'Environment', 'Path', Path);
  Result := True;
end;

// 安装/覆盖升级时同步 Pi CLI PATH：先清理换目录或取消勾选遗留的旧路径记录，再按当前选择写入。
procedure SyncPiCliUserPath;
var
  CurrentEntry: string;
  PreviousEntry: string;
  Changed: Boolean;
begin
  Changed := False;
  CurrentEntry := NormalizePathEntry(ExpandConstant('{app}\notemark_pi_cli'));
  if not RegQueryStringValue(HKCU, AppRegKey, PiCliPathValueName, PreviousEntry) then
    PreviousEntry := '';
  PreviousEntry := NormalizePathEntry(PreviousEntry);

  if not WizardIsTaskSelected(PiCliPathTask) then
  begin
    if PreviousEntry <> '' then
    begin
      if RemoveDirFromUserPath(PreviousEntry) then
        Changed := True;
      RegDeleteValue(HKCU, AppRegKey, PiCliPathValueName);
      RegDeleteKeyIfEmpty(HKCU, AppRegKey);
    end;
    if Changed then
      BroadcastEnvironmentChange;
    Exit;
  end;

  if (PreviousEntry <> '') and (CompareText(PreviousEntry, CurrentEntry) <> 0) then
  begin
    if RemoveDirFromUserPath(PreviousEntry) then
      Changed := True;
  end;

  if AppendUniqueUserPathEntry(CurrentEntry) then
    Changed := True;

  RegWriteStringValue(HKCU, AppRegKey, PiCliPathValueName, CurrentEntry);
  if Changed then
    BroadcastEnvironmentChange;
end;

// 卸载时移除当前安装目录与安装器曾记录的 Pi CLI PATH 项，并清理安装器注册表记录。
procedure RemoveInstalledPiCliFromUserPath;
var
  CurrentEntry: string;
  RecordedEntry: string;
begin
  CurrentEntry := NormalizePathEntry(ExpandConstant('{app}\notemark_pi_cli'));
  if RemoveDirFromUserPath(CurrentEntry) then
    EnvChangedDuringUninstall := True;

  if RegQueryStringValue(HKCU, AppRegKey, PiCliPathValueName, RecordedEntry) then
  begin
    if (Trim(RecordedEntry) <> '') and (CompareText(NormalizePathEntry(RecordedEntry), CurrentEntry) <> 0) then
    begin
      if RemoveDirFromUserPath(RecordedEntry) then
        EnvChangedDuringUninstall := True;
    end;
    RegDeleteValue(HKCU, AppRegKey, PiCliPathValueName);
  end;
  RegDeleteKeyIfEmpty(HKCU, AppRegKey);
end;

procedure CleanupEmptyParentDir(const ParentDir: string);
var
  FindRec: TFindRec;
  HasEntry: Boolean;
begin
  if not DirExists(ParentDir) then
    Exit;
  HasEntry := False;
  if FindFirst(AddBackslash(ParentDir) + '*', FindRec) then
  begin
    try
      repeat
        if (FindRec.Name <> '.') and (FindRec.Name <> '..') then
        begin
          HasEntry := True;
          Break;
        end;
      until not FindNext(FindRec);
    finally
      FindClose(FindRec);
    end;
  end;
  if not HasEntry then
    RemoveDir(ParentDir);
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssPostInstall then
    SyncPiCliUserPath;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  AppData: string;
  LocalAppData: string;
  DataDir: string;
  AiConfigDir: string;
  BoxedParentDir: string;
  BoxedCliDir: string;
  InstalledCliDir: string;
  InstalledWorkerDir: string;
  HasUserData: Boolean;
  HasBoxedCli: Boolean;
begin
  // 删除文件前先移除本安装器管理的 PATH 项，避免卸载过程中仍被新启动的网关发现。
  if CurUninstallStep = usUninstall then
  begin
    EnvChangedDuringUninstall := False;
    RemoveInstalledPiCliFromUserPath;
    Exit;
  end;

  if CurUninstallStep <> usPostUninstall then
    Exit;

  // 静默卸载不弹窗，默认保留用户数据与 boxed 释放目录。
  if not UninstallSilent then
  begin
    AppData := ExpandConstant('{appdata}');
    DataDir := AddBackslash(AppData) + 'Notemark';
    AiConfigDir := AddBackslash(AppData) + 'com.notemark';
    HasUserData := DirExists(DataDir) or DirExists(AiConfigDir);
    if HasUserData then
    begin
      if MsgBox(
        '是否同时删除用户数据（%APPDATA%\Notemark 与 %APPDATA%\com.notemark）？' + #13#10 +
        '此操作不可撤销。选择“否”将保留所有笔记与配置。',
        mbConfirmation,
        MB_YESNO or MB_DEFBUTTON2
      ) = IDYES then
      begin
        if DirExists(DataDir) then
          DelTree(DataDir, True, True, True);
        if DirExists(AiConfigDir) then
          DelTree(AiConfigDir, True, True, True);
      end;
    end;

    LocalAppData := ExpandConstant('{localappdata}');
    BoxedParentDir := AddBackslash(LocalAppData) + 'Notemark';
    BoxedCliDir := AddBackslash(BoxedParentDir) + 'pi-cli';
    HasBoxedCli := DirExists(BoxedCliDir) or UserPathContainsDir(BoxedCliDir);
    if HasBoxedCli then
    begin
      if MsgBox(
        '检测到单文件版（boxed）释放的 Pi CLI 目录或对应 PATH：' + #13#10 +
        BoxedCliDir + #13#10 + #13#10 +
        '是否同时删除该目录并从当前用户 PATH 中移除？' + #13#10 +
        '如果仍需使用单文件版，请选择“否”。',
        mbConfirmation,
        MB_YESNO or MB_DEFBUTTON2
      ) = IDYES then
      begin
        if RemoveDirFromUserPath(BoxedCliDir) then
          EnvChangedDuringUninstall := True;
        if DirExists(BoxedCliDir) then
          DelTree(BoxedCliDir, True, True, True);
        CleanupEmptyParentDir(BoxedParentDir);
      end;
    end;
  end;

  if EnvChangedDuringUninstall then
    BroadcastEnvironmentChange;

  if not UninstallSilent then
  begin
    InstalledCliDir := ExpandConstant('{app}\notemark_pi_cli');
    InstalledWorkerDir := ExpandConstant('{app}\notemark_pi_worker');
    if DirExists(InstalledCliDir) or DirExists(InstalledWorkerDir) then
    begin
      MsgBox(
        '部分 Pi 运行时文件仍被占用，未能完全移除：' + #13#10 +
        ExpandConstant('{app}') + #13#10 + #13#10 +
        '请退出正在运行的 pi 会话或重启 magpie 后，手动删除上述残留目录。',
        mbInformation,
        MB_OK
      );
    end;
  end;
end;
