{$I Defines.inc}
unit VisCompActions;

interface
uses Windows, MixTypes, VisCompCtrl, VisCompFiles;

function RunFileAction(Action :TMessages; Item :TCmpFileItem; Side :Integer;
  const DefaultDest :TString; var Changed :Boolean) :Boolean;

implementation
uses MixUtils, MixStrings, MixFormat, MixWinUtils, Far_API, FarCtrl;

const
  ReparsePoint = $400;

type
  // The bundled ShellAPI unit packs this structure even on Win64.
  TFolderOperation = packed record
    Owner :HWND;
    Operation :UINT;
    {$ifdef b64}
    AlignSource :DWORD;
    {$endif}
    Source, Target :PWideChar;
    Flags :Word;
    {$ifdef b64}
    AlignCancelled :Word;
    {$endif}
    Cancelled :BOOL;
    Mappings :Pointer;
    Title :PWideChar;
  end;

function ShellOperation(var Op :TFolderOperation) :Integer; stdcall;
  external 'shell32.dll' name 'SHFileOperationW';

function FolderAction(const Src, Dst :TString; Delete :Boolean) :Boolean;
const
  FO_COPY = 2; FO_DELETE = 3;
  FOF_MULTIDESTFILES = 1; FOF_SILENT = 4; FOF_NOCONFIRMATION = 16;
  FOF_NOERRORUI = 1024; FOF_NORECURSEREPARSE = $8000;
var
  Op :TFolderOperation;
  S, D :TString;
  Err :Integer;
begin
  if (SizeOf(Pointer) = 8) and (SizeOf(Op) <> 56) then begin
    ShowMessage('Visual Compare', 'Invalid SHFILEOPSTRUCT size');
    Result := False;
    Exit;
  end;
  FillChar(Op, SizeOf(Op), 0);
  S := Src + #0;
  Op.Source := PWideChar(S);
  Op.Flags := FOF_SILENT or FOF_NOERRORUI or FOF_NORECURSEREPARSE;
  if Delete then begin
    Op.Operation := FO_DELETE;
    Op.Flags := Op.Flags or FOF_NOCONFIRMATION;
  end else begin
    Op.Operation := FO_COPY;
    D := Dst + #0;
    Op.Target := PWideChar(D);
    Op.Flags := Op.Flags or FOF_MULTIDESTFILES;
  end;
  Err := ShellOperation(Op);
  Result := (Err = 0) and not Op.Cancelled;
  if not Result then
    ShowMessage(VisCompCtrl.GetMsgStr(strOpFailed), Src + #10 + Dst + #10 +
      Format('Shell: %d', [Err]), FMSG_WARNING or FMSG_MB_OK);
end;

function Confirm(Action, Question :TMessages; const Paths :TString) :Boolean;
begin
  Result := ShowMessageBut(VisCompCtrl.GetMsgStr(Action), VisCompCtrl.GetMsgStr(Question) + #10 + Paths,
    [VisCompCtrl.GetMsgStr(strYes), VisCompCtrl.GetMsgStr(strNo)], FMSG_WARNING) = 0;
end;

function Canonical(const Path :TString) :TString;
var
  Buf :array[0..32767] of WideChar;
  N :DWORD;
  Part :PWideChar;
begin
  Result := '';
  if (Copy(Path,2,2) <> ':\') and (Copy(Path,1,2) <> '\\') then Exit;
  if (Path = '') or (ChrPos('*', Path) <> 0) or (ChrPos('?', Path) <> 0)
    or (Copy(Path,1,4) = '\\.\') then Exit;
  N := GetFullPathNameW(PWideChar(Path), Length(Buf), @Buf[0], Part);
  if (N > 0) and (N < Length(Buf)) and (Part <> nil) then
    Result := PWideChar(@Buf[0]);
end;

function SameObject(const Src, Dst :TString) :Boolean;
  function Info(const Path :TString; var Data :TByHandleFileInformation) :Boolean;
  var H :THandle;
  begin
    H := CreateFileW(PWideChar(Path), 0, FILE_SHARE_READ or FILE_SHARE_WRITE or
      FILE_SHARE_DELETE, nil, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, 0);
    Result := H <> INVALID_HANDLE_VALUE;
    if Result then begin
      Result := GetFileInformationByHandle(H, Data);
      CloseHandle(H);
    end;
  end;
var A, B :TByHandleFileInformation;
begin
  Result := Info(Src,A) and Info(Dst,B) and
    (A.dwVolumeSerialNumber = B.dwVolumeSerialNumber) and
    (A.nFileIndexHigh = B.nFileIndexHigh) and (A.nFileIndexLow = B.nFileIndexLow);
end;

// Copy into a new sibling before replacing an existing file. A failed copy
// (for example, a full disk) must not truncate the previous destination.
function CopyReplacing(const Src, Dst :TString) :Boolean;
var
  Temp :TString;
  Err :DWORD;
  I :Integer;
begin
  Result := False;
  for I := 1 to 32 do begin
    Temp := Dst + Format('.viscomp-%d-%d.tmp',[GetCurrentProcessId, I]);
    if CopyFileW(PWideChar(Src), PWideChar(Temp), True) then begin
      Result := MoveFileExW(PWideChar(Temp), PWideChar(Dst), MOVEFILE_REPLACE_EXISTING);
      if not Result then begin
        Err := GetLastError;
        SetFileAttributesW(PWideChar(Temp), FILE_ATTRIBUTE_NORMAL);
        DeleteFileW(PWideChar(Temp));
        SetLastError(Err);
      end;
      Exit;
    end;
    if GetLastError <> ERROR_FILE_EXISTS then Exit;
  end;
end;

function RunFileAction(Action :TMessages; Item :TCmpFileItem; Side :Integer;
  const DefaultDest :TString; var Changed :Boolean) :Boolean;
var
  Src, Dst, Prompt :TString;
  Attr, TargetAttr, Flags, Err :DWORD;
  IsDir, Exists :Boolean;
  Question :TMessages;
  procedure Warn(Msg :TMessages);
  begin
    ShowMessage(VisCompCtrl.GetMsgStr(Action), VisCompCtrl.GetMsgStr(Msg) + #10 + Src + #10 + Dst,
      FMSG_WARNING or FMSG_MB_OK);
  end;
begin
  Result := False;
  Src := Canonical(RemoveBackSlash(Item.GetFullFileName(Side)));
  if Src = '' then begin Warn(strOpUnsafe); Exit end;
  Attr := GetFileAttributesW(PWideChar(Src));
  IsDir := (Attr and FILE_ATTRIBUTE_DIRECTORY) <> 0;
  if (Attr = DWORD(-1)) or ((Attr and ReparsePoint) <> 0)
    or (IsDir <> ((Item.Attr[Side] and faDirectory) <> 0)) then begin
    Warn(strOpUnsafe); Exit;
  end;
  if Action = strOpDelete then begin
    if IsDir then Question := strOpRemoveTree else Question := strOpRemove;
    if not Confirm(Action, Question, Src) then Exit;
    Changed := True;
    if IsDir then begin
      Result := FolderAction(Src, '', True);
      Exit;
    end;
    Result := DeleteFileW(PWideChar(Src));
  end else begin
    Dst := DefaultDest;
    Prompt := VisCompCtrl.GetMsgStr(strOpDest) + ': ' + ExtractFileName(Src);
    if not FarInputBox(VisCompCtrl.GetMsg(Action), PTChar(Prompt), Dst, FIB_BUTTONS or FIB_NOUSELASTHISTORY) then Exit;
    if (Dst = '') or (Length(Dst) >= 1023) then begin Warn(strOpUnsafe); Exit end;
    if (ChrPos('\', Dst) = 0) and (ChrPos('/', Dst) = 0) and (ChrPos(':', Dst) = 0) then
      Dst := AddFileName(ExtractFilePath(Src), Dst)
    else if (Copy(Dst,2,2) <> ':\') and (Copy(Dst,1,2) <> '\\') then begin
      Warn(strOpUnsafe); Exit;
    end;
    if Dst[Length(Dst)] = '\' then Dst := Dst + ExtractFileName(Src);
    Dst := Canonical(Dst);
    if (Dst = '') or (ChrPos(':', Copy(Dst,3,MaxInt)) <> 0) then begin Warn(strOpUnsafe); Exit end;
    TargetAttr := GetFileAttributesW(PWideChar(Dst));
    Exists := TargetAttr <> DWORD(-1);
    if StrEqual(Src,Dst) or (Exists and SameObject(Src,Dst)) then begin Warn(strOpSame); Exit end;
    if (Exists and (IsDir or ((TargetAttr and (FILE_ATTRIBUTE_DIRECTORY or ReparsePoint)) <> 0)))
      or (IsDir and StrEqual(Copy(Dst,1,Length(Src)+1), AddBackSlash(Src))) then begin
      Warn(strOpUnsafe); Exit;
    end;
    if Exists and not Confirm(Action, strOpReplace, Src + #10 + Dst) then Exit;
    // An unpaired subdirectory has no opposite TCmpFolder path. Only
    // create the suggested relative path after the user has confirmed it.
    if not Exists and StrEqual(Dst, DefaultDest) and
      not CreateFolders(ExtractFilePath(Dst, True)) then begin
      Warn(strOpFailed); Exit;
    end;
    Changed := True;
    if Action = strOpMove then begin
      Flags := MOVEFILE_COPY_ALLOWED;
      if Exists then Flags := Flags or MOVEFILE_REPLACE_EXISTING;
      Result := MoveFileExW(PWideChar(Src), PWideChar(Dst), Flags);
    end else if IsDir then begin
      Result := FolderAction(Src,Dst,False);
      Exit;
    end else if Exists then
      Result := CopyReplacing(Src, Dst)
    else
      Result := CopyFileW(PWideChar(Src), PWideChar(Dst), True);
  end;
  if not Result then begin
    Err := GetLastError;
    ShowMessage(VisCompCtrl.GetMsgStr(strOpFailed), Src + #10 + Dst + #10 + SysErrorMessage(Err),
      FMSG_WARNING or FMSG_MB_OK);
  end;
end;

end.
