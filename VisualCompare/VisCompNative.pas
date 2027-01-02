{$I Defines.inc}
unit VisCompNative;

interface
uses Windows, MixTypes, MixClasses, Far_API, VisCompCtrl, VisCompFiles;

type
  // No pointers into a scan or a dialog survive the return to Far.
  TNativeAction = class
  private
    Groups, Directories :TStringList;
    Action :TMessages;
    SourceSide, OriginalSide, GroupIndex :Integer;
    PanelPath, PanelCursor :TString;
    PanelTop :Integer;
    PanelMarks :TStringList;
    Prepared, Waiting, Cancelled, Accepted :Boolean;
    Primary :THandle;
    function PrepareGroup :Integer;
    procedure RestorePanel;
    function Destination :TString;
  public
    Roots :array[0..1] of TString;
    Marks :array[0..1] of TStringList;
    Parents :TStringList;
    Cursor, Mask :TString;
    Row, Col, Top, FilterColumn :Integer;
    WholeLine, Unfold :Boolean;
    constructor Create;
    destructor Destroy; override;
    procedure ClearMarks;
    function Start(AAction :TMessages; ASide :Integer; Items :TStringList) :Boolean;
    procedure WatchDialog(Event :Integer; Data :PFarDialogEvent);
  end;

function LuaMacroAvailable :Boolean;
function RelativeName(Item :TCmpFileItem) :TString;
function NativeCallback(const Command :TString; var Response :THandle;
  var Resume :TNativeAction) :Boolean;

var
  PendingAction :TNativeAction;

implementation
uses MixUtils, MixStrings, FarCtrl;

const
  LuaMacroId :TGUID = '{4EBBEFC8-2084-4B7F-94C0-692CE136894D}';
  ReparsePoint = $400;
  TargetEdit = 2; // ID_SC_TARGETEDIT in Far's copy and move dialogs
  CopyFilesId :TGUID = '{FCEF11C4-5490-451D-8B4A-62FA03F52759}';
  MoveFilesId :TGUID = '{431A2F37-AC01-4ECD-BB6F-8CDE584E5A03}';

  DeleteFileFolderId :TGUID = '{6EF09401-6FE1-495A-8539-61B0F761408E}';
  DeleteRecycleId :TGUID = '{85A5F779-A881-4B0B-ACEE-6D05653AE0EB}';
  CopyOverwriteId :TGUID = '{9FBCB7E1-ACA2-475D-B40D-0F7365B632FF}';
  CopyReadOnlyId :TGUID = '{879A8DE6-3108-4BEB-80DE-6F264991CE98}';
  DeleteFolderId :TGUID = '{4E714029-11BF-476F-9B17-9E47AA0DA8EA}';
  DeleteFolderRecycleId :TGUID = '{A318CBDC-DBA9-49E9-A248-E6A9FF8EC849}';
  DeleteReadOnlyId :TGUID = '{8D4E84B3-08F6-47DF-8C40-7130CD31D0E6}';
  // Yield the keyboard to Far while its modal dialogs are open. Never send
  // Enter or answer overwrite/delete prompts. Paths are data, never Lua code.
  RunNative :WideString =
    'local id="AF4DAB38-C00A-4653-900E-7A8230308010" '#10+
    'local function step() '#10+
    '  if not Area.Shell then '#10+
    '    far.Timer(80,function(t) '#10+
    '      if Area.Shell then t:Close();mf.postmacro(step) end '#10+
    '    end) '#10+
    '    return '#10+
    '  end '#10+
    '  local key=Plugin.SyncCall(id,"vc.native.next") '#10+
    '  if key~=5 and key~=6 and key~=8 then Plugin.Call(id,"vc.native.return");return end '#10+
    '  Keys("F"..key) '#10+
    '  mf.postmacro(step) '#10+
    'end step()';

function LuaMacroAvailable :Boolean;
begin
  Result := FarPluginControl(PCTL_FINDPLUGIN, PFM_GUID, @LuaMacroId) <> 0;
end;

procedure TNativeAction.ClearMarks;
begin
  Marks[0].Clear;
  Marks[1].Clear;
end;

function RelativeName(Item :TCmpFileItem) :TString;
begin
  Result := '';
  while Item <> nil do begin
    if Result = '' then Result := Item.Name
    else Result := AddFileName(RemoveBackSlash(Item.Name), Result);
    Item := Item.ParentGroup.ParentItem;
  end;
end;

constructor TNativeAction.Create;
begin
  inherited Create;
  Marks[0] := TStringList.Create;
  Marks[1] := TStringList.Create;
  Marks[0].Sorted := True;
  Marks[1].Sorted := True;
  Parents := TStringList.Create;
  Groups := TStringList.Create;
  Directories := TStringList.Create;
  Directories.Sorted := True;
  PanelMarks := TStringList.Create;
  PanelMarks.Sorted := True;
end;

destructor TNativeAction.Destroy;
var I :Integer;
begin
  if Groups <> nil then
    for I := 0 to Groups.Count-1 do Groups.Objects[I].Free;
  Groups.Free;
  Directories.Free;
  PanelMarks.Free;
  Parents.Free;
  Marks[0].Free;
  Marks[1].Free;
  inherited Destroy;
end;

function FilePanel(Handle :THandle; var Info :TPanelInfo) :Boolean;
begin
  Result := FarGetPanelInfo(Handle, Info) and (Info.PanelType = PTYPE_FILEPANEL)
    and ((Info.Flags and PFLAGS_PLUGIN) = 0) and (Info.Flags and PFLAGS_VISIBLE <> 0);
end;

function TNativeAction.Start(AAction :TMessages; ASide :Integer; Items :TStringList) :Boolean;
var
  I, Index :Integer;
  Item :TCmpFileItem;
  Dir, Name :TString;
  Names :TStringList;
  Macro :TMacroSendMacroText;
  Info :TPanelInfo;
begin
  Result := False;
  Action := AAction;
  SourceSide := ASide;
  if (PendingAction <> nil) or not FilePanel(PANEL_ACTIVE, Info)
    or not FilePanel(PANEL_PASSIVE, Info) then begin
    ShowMessage(VisCompCtrl.GetMsgStr(Action), VisCompCtrl.GetMsgStr(strOpLocal));
    Exit;
  end;

  // Each native operation takes a single directory of origin. Do not
  // flatten the selection: two subdirectories can contain the same name.
  for I := 0 to Items.Count-1 do begin
    Item := Items.Objects[I] as TCmpFileItem;
    Dir := RemoveBackSlash(RelativeName(Item.ParentGroup.ParentItem));
    Name := RemoveBackSlash(Item.Name);
    if (Name = '') or (Name = '.') or (Name = '..') or (ChrPos('\',Name) <> 0)
      or (Item.ParentGroup.GetFolder(ASide) = '') then begin
      ShowMessage(VisCompCtrl.GetMsgStr(Action), VisCompCtrl.GetMsgStr(strOpUnsafe));
      Exit;
    end;
    if (Item.Attr[ASide] and faDirectory) <> 0 then
      Directories.Add(RemoveBackSlash(Item.GetFullFileName(ASide)));
    Index := Groups.IndexOf(Dir);
    if Index < 0 then begin
      Names := TStringList.Create;
      Names.Sorted := True;
      Groups.AddObject(Dir, Names);
    end else
      Names := TStringList(Groups.Objects[Index]);
    Names.Add(Name);
  end;
  if Groups.Count = 0 then Exit;
  FillChar(Macro, SizeOf(Macro), 0);
  Macro.StructSize := SizeOf(Macro);
  Macro.Flags := KMFLAGS_LUA or KMFLAGS_NOSENDKEYSTOPLUGINS;
  Macro.SequenceText := PFarChar(RunNative);
  if FARAPI.MacroControl(PluginID, MCTL_SENDSTRING, MSSC_POST, @Macro) = 0 then begin
    ShowMessage(VisCompCtrl.GetMsgStr(Action), VisCompCtrl.GetMsgStr(strOpFailed));
    Exit;
  end;
  PendingAction := Self;
  Result := True;
end;

function GroupPath(const Root, Sub :TString) :TString;
begin
  Result := Root;
  if Sub <> '' then Result := AddFileName(Root, Sub);
  Result := AddBackSlash(Result);
end;

function TNativeAction.Destination :TString;
begin
  Result := GroupPath(Roots[1-SourceSide], Groups[GroupIndex]);
  // Far splits multi-target copies at unquoted commas and semicolons.
  if (Action = strOpCopy) and ((ChrPos(',',Result) <> 0) or (ChrPos(';',Result) <> 0)) then
    Result := '"' + Result + '"';
end;

function SetMarks(Names :TStringList; const Cursor :TString; Top :Integer) :Boolean;
var
  I, Index, Count :Integer;
  Info :TPanelInfo;
  Redraw :TPanelRedrawInfo;
  Name :TString;
  Actual :TStringList;
begin
  Result := False;
  if not FilePanel(PANEL_ACTIVE, Info) then Exit;
  Count := 0;
  Redraw.StructSize := SizeOf(Redraw);
  Redraw.CurrentItem := Info.CurrentItem;
  Redraw.TopPanelItem := Top;
  if FARAPI.Control(PANEL_ACTIVE, FCTL_BEGINSELECTION, 0, nil) = 0 then Exit;
  try
    for I := 0 to Info.ItemsNumber-1 do begin
      Name := FarPanelItemName(PANEL_ACTIVE, FCTL_GETPANELITEM, I);
      if StrEqual(Cursor, Name) then Redraw.CurrentItem := I;
      Index := Names.IndexOf(Name);
      if (Index >= 0) and (Name = Names[Index]) then begin
        FARAPI.Control(PANEL_ACTIVE, FCTL_SETSELECTION, I, Pointer(1));
        Inc(Count);
      end else
        FARAPI.Control(PANEL_ACTIVE, FCTL_SETSELECTION, I, nil);
    end;
  finally
    FARAPI.Control(PANEL_ACTIVE, FCTL_ENDSELECTION, 0, nil);
  end;
  FARAPI.Control(PANEL_ACTIVE, FCTL_REDRAWPANEL, 0, @Redraw);
  // Far treats an empty selection as the current item. Never dispatch a
  // destructive key on a partial selection (hidden files, panel filters).
  if Count <> Names.Count then Exit;
  Actual := TStringList.Create;
  try
    FarPanelGetSelectedItems(True, Actual);
    if Actual.Count <> Count then Exit;
    for I := 0 to Actual.Count-1 do
      if Names.IndexOf(Actual[I]) < 0 then Exit;
    Result := True;
  finally
    Actual.Free;
  end;
end;

function TNativeAction.PrepareGroup :Integer;
var
  Dir :TString;
  Info :TPanelInfo;
  Names :TStringList;
  I :Integer;
  Attr :DWORD;
begin
  Result := 0;
  if Waiting then begin
    Waiting := False;
    if Cancelled or not Accepted then Exit;
    // A completed batch consumes the comparison selection on both sides.
    // Cancelling the first prompt leaves the marks available for a retry.
    if GroupIndex = 0 then ClearMarks;
    Inc(GroupIndex);
  end;
  if GroupIndex >= Groups.Count then Exit;
  if not FilePanel(PANEL_ACTIVE, Info) or not FilePanel(PANEL_PASSIVE, Info) then Exit;
  if not Prepared then begin
    OriginalSide := FarPanelGetSide;
    if SourceSide <> OriginalSide then
      FARAPI.Control(PANEL_PASSIVE, FCTL_SETACTIVEPANEL, 0, nil);
    if (FarPanelGetSide <> SourceSide) or not FilePanel(PANEL_ACTIVE, Info) then Exit;
    PanelPath := FarPanelGetCurrentDirectory;
    PanelCursor := FarPanelGetCurrentItem(True);
    PanelTop := Info.TopPanelItem;
    FarPanelGetSelectedItems(True, PanelMarks);
    Prepared := True;
  end;
  if FarPanelGetSide <> SourceSide then Exit;
  Dir := GroupPath(Roots[SourceSide], Groups[GroupIndex]);
  Names := TStringList(Groups.Objects[GroupIndex]);
  for I := 0 to Names.Count-1 do begin
    Attr := GetFileAttributesW(PWideChar(Dir + Names[I]));
    if (Attr = DWORD(-1)) or ((Attr and ReparsePoint) <> 0) or
      (((Attr and FILE_ATTRIBUTE_DIRECTORY) <> 0) <> (Directories.IndexOf(Dir + Names[I]) >= 0)) then begin
      ShowMessage(VisCompCtrl.GetMsgStr(Action), VisCompCtrl.GetMsgStr(strOpUnsafe) + #10 + Dir + Names[I]);
      Exit;
    end;
  end;
  FarPanelSetDir(PANEL_ACTIVE, Dir);
  FARAPI.Control(PANEL_ACTIVE, FCTL_UPDATEPANEL, 0, nil);
  if (FarPanelGetSide <> SourceSide) or
    not StrEqual(AddBackSlash(FarPanelGetCurrentDirectory), Dir) or
    not SetMarks(Names, Names[0], 0) then begin
    ShowMessage(VisCompCtrl.GetMsgStr(Action), VisCompCtrl.GetMsgStr(strOpMissing) + #10 + Dir);
    Exit;
  end;
  Primary := 0;
  Waiting := True;
  Accepted := Action = strOpDelete; // Far may have delete confirmation disabled.
  case Action of
    strOpCopy: Result := 5;
    strOpMove: Result := 6;
    strOpDelete: Result := 8;
  end;
end;

procedure TNativeAction.RestorePanel;
begin
  if not Prepared then Exit;
  if FarPanelGetSide <> SourceSide then
    FARAPI.Control(PANEL_PASSIVE, FCTL_SETACTIVEPANEL, 0, nil);
  FarPanelSetDir(PANEL_ACTIVE, PanelPath);
  FARAPI.Control(PANEL_ACTIVE, FCTL_UPDATEPANEL, 0, nil);
  if StrEqual(AddBackSlash(FarPanelGetCurrentDirectory), AddBackSlash(PanelPath)) then
    SetMarks(PanelMarks, PanelCursor, PanelTop);
  if FarPanelGetSide <> OriginalSide then
    FARAPI.Control(PANEL_PASSIVE, FCTL_SETACTIVEPANEL, 0, nil);
  FARAPI.Control(PANEL_PASSIVE, FCTL_UPDATEPANEL, 1, nil);
  FARAPI.Control(PANEL_PASSIVE, FCTL_REDRAWPANEL, 0, nil);
end;

procedure TNativeAction.WatchDialog(Event :Integer; Data :PFarDialogEvent);
var
  Info :TDialogInfo;
  Path :TString;
  Button :TFarDialogItem;

  function IsDialog(const Id :TGUID) :Boolean;
  begin
    Result := CompareMem(@Info.Id, @Id, SizeOf(Id)) = 0;
  end;

begin
  if not Waiting or (Event <> DE_DLGPROCEND) or (Data = nil) then Exit;
  if (Data.Msg <> DN_INITDIALOG) and (Data.Msg <> DN_CLOSE) then Exit;
  Info.StructSize := SizeOf(Info);
  if FarSendDlgMessage(Data.hDlg, DM_GETDIALOGINFO, 0, @Info) = 0 then Exit;
  if Data.Msg = DN_INITDIALOG then begin
    if (Primary = 0) and (((Action = strOpCopy) and IsDialog(CopyFilesId)) or
       ((Action = strOpMove) and IsDialog(MoveFilesId))) then begin
      Primary := Data.hDlg;
      Path := Destination;
      FarSendDlgMessage(Primary, DM_SETTEXTPTR, TargetEdit, PWideChar(Path));
    end else if (Action = strOpDelete) and
      (IsDialog(DeleteFileFolderId) or IsDialog(DeleteRecycleId)) then
      Primary := Data.hDlg;
    Exit;
  end;
  if Data.Result = 0 then Exit;
  // Progress windows also close with -1 on *success*. Only interpret
  // the main prompt and conflict dialogs as a decision by the user.
  if Data.hDlg = Primary then begin
    Accepted := (Data.Param1 >= 0) and
      (FarSendDlgMessage(Primary, DM_GETDLGITEMSHORT, Data.Param1, @Button) <> 0)
      and ((Button.Flags and DIF_DEFAULTBUTTON) <> 0);
    if not Accepted then Cancelled := True;
    Primary := 0;
  end else if IsDialog(CopyOverwriteId) or IsDialog(CopyReadOnlyId)
    or IsDialog(DeleteFolderId) or IsDialog(DeleteFolderRecycleId)
    or IsDialog(DeleteReadOnlyId) then begin
    if (Data.Param1 < 0) or
      (FarSendDlgMessage(Data.hDlg, DM_GETDLGITEMSHORT, Data.Param1+1, @Button) = 0) then
      Cancelled := True;
  end;
end;

function NativeCallback(const Command :TString; var Response :THandle;
  var Resume :TNativeAction) :Boolean;
begin
  Result := True;
  Response := 0;
  Resume := nil;
  if Command = 'vc.native.next' then begin
    if PendingAction <> nil then
      Response := THandle(FarReturnValues([PendingAction.PrepareGroup]));
  end else if Command = 'vc.native.return' then begin
    Resume := PendingAction;
    PendingAction := nil;
    if Resume <> nil then Resume.RestorePanel;
  end else
    Result := False;
end;

finalization
  PendingAction.Free;
end.
