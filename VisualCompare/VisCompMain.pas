{******************************************************************************}
{* (c) 2010 Max Rusov                                                         *}
{*                                                                            *}
{* Visual Compare Far plugin                                                  *}
{******************************************************************************}

{$I Defines.inc}
{$Typedaddress Off}

unit VisCompMain;

interface

  uses
    Windows,
    MixTypes,
    MixUtils,
    MixStrings,
    MixWinUtils,

    Far_API,
    FarCtrl,
    FarPlug,

    VisCompCtrl,
    VisCompFiles,
    VisCompTexts,
    VisCompPromptDlg,
    VisCompFilesDlg,
    VisCompNative,
    VisCompTextsDlg,
    VisCompOptionsDlg;


  type
    TVisCompPlug = class(TFarPlug)
    public
      procedure Init; override;
      procedure Startup; override;
      procedure GetInfo; override;

      procedure Configure; override;
      function Open(AFrom :Integer; AParam :TIntPtr) :THandle; override;
      function OpenMacro(AInt :TIntPtr; AStr :PTChar) :THandle; override;
      function DialogEvent(AEvent :Integer; AParam :PFarDialogEvent) :Integer; override;
      function OpenCmdLine(AStr :PTChar) :THandle; override;
      function EditorEvent(AID :Integer; AEvent :Integer; AParam :Pointer) :Integer; override;
     {$ifdef Far3}
      function ViewerEvent(AID :Integer; AEvent :Integer; AParam :Pointer) :Integer; override;
     {$endif Far3}

    private
      FPluginLock :Integer;
    end;


  function CompareFiles(AFileName1, AFileName2 :PTChar; AOptions :DWORD) :Integer; stdcall;
    { Экспорт, для межплагинного взаимодействия... }

{******************************************************************************}
{******************************} implementation {******************************}
{******************************************************************************}

  uses
    MixDebug;
 

  function CompareFiles(AFileName1, AFileName2 :PTChar; AOptions :DWORD) :Integer;
    { Экспорт, для межплагинного взаимодействия... }
  begin
    try
      CompareTexts(AFileName1, AFileName2);
    except
      on E :Exception do
        HandleError(E);
    end;
    Result := 0;
  end;


  function MakeProvider(const AFolder :TString; ASide :Integer) :TDataProvider;
  begin
    if UpCompareSubStr(cSVNFakeDrive, AFolder) = 0 then
      Result := TSVNProvider.CreateEx(AFolder)
    else
    if UpCompareSubStr(cPlugFakeDrive, AFolder) = 0 then
      Result := TPluginProvider.CreateEx(AFolder, ASide)
    else
      Result := TFileProvider.CreateEx(AFolder);
  end;


  procedure CompareFolders2(const AFolder1, AFolder2 :TString; State :TNativeAction = nil);
  var
    vPath1, vPath2 :TString;
    vSource1, vSource2 :TDataProvider;
    vComp :TComparator;
    vSide :Integer;
  begin
    vSide  := FarPanelGetSide;

    vPath1 := RemoveBackSlash(AFolder1);
    if vPath1 = '' then
      vPath1 := GetPanelDir(vSide = 0);

    vPath2 := RemoveBackSlash(AFolder2);
    if vPath2 = '' then
      vPath2 := GetPanelDir(vSide <> 0);

    if (State = nil) and not CompareDlg(vPath1, vPath2) then
      Exit;

    vSource1 := nil; vSource2 := nil; vComp := nil;
    try
      vSource1 := MakeProvider(vPath1, 0);
      vSource2 := MakeProvider(vPath2, 1);

      vComp := TComparator.CreateEx(vSource1, vSource2);
      vComp.CompareFolders;

      ShowFilesDlg(vComp, State);

    finally
      FreeObj(vComp);
      FreeObj(vSource1);
      FreeObj(vSource2);
    end
  end;


 {-----------------------------------------------------------------------------}
 { TVisCompPlug                                                                }
 {-----------------------------------------------------------------------------}

  procedure TVisCompPlug.Init; {override;}
  begin
    inherited Init;

    FName := cPluginName;
    FDescr := cPluginDescr;
    FAuthor := cPluginAuthor;
    FVersion := GetSelfVerison; 

   {$ifdef Far3}
    FGUID := cPluginID;
   {$else}
//  FID := cPluginID;
   {$endif Far3}

   {$ifdef Far3}
//  FMinFarVer := MakeVersion(3, 0, 2343);    { FCTL_GETPANELDIRECTORY/FCTL_SETPANELDIRECTORY }
//  FMinFarVer := MakeVersion(3, 0, 2572);    { Api changes }
//  FMinFarVer := MakeVersion(3, 0, 2851);    { LUA }
    FMinFarVer := MakeVersion(3, 0, 2927);    { Release }
   {$else}
    FMinFarVer := MakeVersion(2, 0, 1573);    { ACTL_GETFARRECT }
   {$endif Far3}
  end;


  procedure TVisCompPlug.Startup; {override;}
  begin
    hStdin := GetStdHandle(STD_INPUT_HANDLE);
    hStdOut := GetStdHandle(STD_OUTPUT_HANDLE);

    { Получаем Handle консоли Far'а }
    hFarWindow := FarAdvControl(ACTL_GETFARHWND, nil);

    RestoreDefFilesColor;
    RestoreDefTextColor;

    ReadSetup;
    ReadSetupColors;
  end;


  procedure TVisCompPlug.GetInfo; {override;}
  begin
    FFlags := 0 {PF_EDITOR or PF_VIEWER or PF_DIALOG};

    FMenuStr := GetMsg(strTitle);
    FConfigStr := FMenuStr;
   {$ifdef Far3}
    FMenuID := cMenuID;
    FConfigID := cConfigID;
   {$endif Far3}

    FPrefix := cPlugMenuPrefix;
  end;


  procedure TVisCompPlug.Configure; {override;}
  begin
    OptionsDlg;
  end;


  function TVisCompPlug.Open(AFrom :Integer; AParam :TIntPtr) :THandle; {override;}
  begin
    Result := INVALID_HANDLE_VALUE;

    Inc(FPluginLock);
    try
      ReadSetup;
      ReadSetupColors;

      CompareFolders2('', '');

    finally
      Dec(FPluginLock);
    end;
  end;


  function TVisCompPlug.OpenMacro(AInt :TIntPtr; AStr :PTChar) :THandle;
  var
    State :TNativeAction;
  begin
    if (AStr = nil) or not NativeCallback(AStr, Result, State) then begin
      Result := inherited OpenMacro(AInt, AStr);
      Exit;
    end;
    if State = nil then Exit;
    Inc(FPluginLock);
    try
      CompareFolders2(State.Roots[0], State.Roots[1], State);
    finally
      State.Free;
      Dec(FPluginLock);
    end;
  end;

  function TVisCompPlug.DialogEvent(AEvent :Integer; AParam :PFarDialogEvent) :Integer;
  begin
    Result := 0;
    if PendingAction <> nil then PendingAction.WatchDialog(AEvent, AParam);
  end;

  function TVisCompPlug.OpenCmdLine(AStr :PTChar) :THandle; {override;}
  var
    vStr1, vStr2 :TString;
  begin
    Result:= INVALID_HANDLE_VALUE;
    Inc(FPluginLock);
    try
      ReadSetup;
      ReadSetupColors;

      if (AStr <> nil) and (AStr^ <> #0) then begin
        vStr1 := FarExpandFileNameEx(ExtractParamStr(AStr));
        vStr2 := FarExpandFileNameEx(ExtractParamStr(AStr));

        if (vStr1 <> '') and WinFileExists(vStr1) and (vStr2 <> '') and WinFileExists(vStr2) then
          CompareTexts(vStr1, vStr2)
        else
          CompareFolders2(vStr1, vStr2);

      end else
        CompareFolders2('', '');

    finally
      Dec(FPluginLock);
    end;
  end;


 {$ifdef Far3}
  function ViewLeftPos(AColumn, AWidth :Integer) :Integer;
  begin
    Result := 0;
    if (AWidth > 0) and (AColumn >= AWidth) then
      Result := AColumn - AWidth div 2;
  end;


  function TVisCompPlug.ViewerEvent(AID :Integer; AEvent :Integer; AParam :Pointer) :Integer;
  var
    vInfo :TViewerInfo;
    vPos :TViewerSetPosition;
    vCol :Integer;
  begin
    Result := 0;
    if GCompareViewer = nil then Exit;
    with GCompareViewer^ do
      case AEvent of
        VE_READ:
          begin
            if ID <> -1 then Exit;
            vInfo.StructSize := SizeOf(vInfo);
            if FARAPI.ViewerControl(AID, VCTL_GETINFO, 0, @vInfo) = 0 then Exit;
            if not StrEqual(FileName, ViewerControlString(VCTL_GETFILENAME)) then Exit;

            { VF_DISABLEHISTORY skips the file list, but Far also caches
              the viewer position separately when closing the file. }
            ID := AID;
            Saved.StructSize := SizeOf(Saved);
            Saved.Flags := VSP_NOREDRAW;
            Saved.StartPos := vInfo.FilePos;
            Saved.LeftPos := vInfo.LeftPos;
            vPos.StructSize := SizeOf(vPos);
            vPos.Flags := 0;
            vPos.StartPos := Offset;
            vPos.LeftPos := 0;
            if (vInfo.CurMode.ViewMode = VMT_TEXT) and (vInfo.CurMode.Flags and VMF_WRAP = 0)
              and (Column > 0) and (vInfo.TabSize > 0) then begin
              vCol := ChrExpandTabsLen(PTChar(Line), Column, vInfo.TabSize);
              vPos.LeftPos := ViewLeftPos(vCol, vInfo.WindowSizeX);
            end;
            FARAPI.ViewerControl(AID, VCTL_SETPOSITION, 0, @vPos);
          end;
        VE_CLOSE:
          if ID = AID then
            FARAPI.ViewerControl(AID, VCTL_SETPOSITION, 0, @Saved);
      end;
  end;
 {$endif Far3}


  function TVisCompPlug.EditorEvent(AID :Integer; AEvent :Integer; AParam :Pointer) :Integer; {override;}
  var
    vPos :TEditorSetPosition;
   {$ifdef Far3}
    vInfo :TEditorInfo;
   {$endif Far3}
  begin
    Result := 0;
    case AEvent of
      EE_READ:
        if GEditorTopRow <> -1 then begin
         {$ifdef Far3}
          vPos.StructSize := SizeOf(vPos);
         {$endif Far3}
          vPos.TopScreenLine := GEditorTopRow;
          vPos.CurLine := -1; vPos.CurPos := -1; vPos.CurTabPos := -1; vPos.LeftPos := -1; vPos.Overtype := -1;
         {$ifdef Far3}
          vInfo.StructSize := SizeOf(vInfo);
          if FarEditorControl(ECTL_GETINFO, @vInfo) <> 0 then
            vPos.LeftPos := ViewLeftPos(vInfo.CurTabPos, vInfo.WindowSizeX);
         {$endif Far3}
          FarEditorControl(ECTL_SETPOSITION, @vPos);
          GEditorTopRow := -1;
        end;
    end;
  end;


end.
