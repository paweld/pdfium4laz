unit DocInfoU;

{$mode ObjFPC}{$H+}

interface

uses
  Classes, SysUtils, Forms, Controls, Graphics, Dialogs, ExtCtrls, StdCtrls, ComCtrls, LCLType,
  PdfiumCore, PdfiumPdfA, PdfiumAttachments;

type

  { TDocInfoF }

  TDocInfoF = class(TForm)
    bClose: TButton;
    lvInfo: TListView;
    Panel1: TPanel;
    procedure bCloseClick(Sender: TObject);
    procedure FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
  private
    procedure AddSection(const ACaption: String);
    procedure AddValue(const AName, AValue: String);
  public
    procedure ShowDocumentInfo(ADoc: TPdfDocument);
  end;

var
  DocInfoF: TDocInfoF;

implementation

{$R *.lfm}

const
  PERMISSION_NAMES: array[TPdfPermission] of String = ('print', 'modify', 'copy', 'annotate', 'fill forms',
    'extract', 'assemble', 'print high quality');
  FORM_TYPE_NAMES: array[TPdfFormType] of String = ('none', 'AcroForm', 'XFA (full)', 'XFA (foreground)');

{ "D:YYYYMMDDHHmmSS+HH'mm'" -> "YYYY-MM-DD HH:mm:SS +HH:mm"; the raw value if it does not match. }
function PdfDateToText(const AValue: String): String;
var
  s, zone: String;
begin
  Result := AValue;
  s := AValue;
  if Copy(s, 1, 2) = 'D:' then
    Delete(s, 1, 2);
  if (Length(s) < 8) or (StrToIntDef(Copy(s, 1, 8), -1) < 0) then
    exit;
  Result := Copy(s, 1, 4) + '-' + Copy(s, 5, 2) + '-' + Copy(s, 7, 2);
  if Length(s) >= 14 then
    Result := Result + ' ' + Copy(s, 9, 2) + ':' + Copy(s, 11, 2) + ':' + Copy(s, 13, 2);
  zone := Copy(s, 15, MaxInt);
  if zone = 'Z' then
    Result := Result + ' UTC'
  else if (Length(zone) >= 3) and (zone[1] in ['+', '-']) then
    Result := Result + ' ' + Copy(zone, 1, 3) + ':' + Copy(StringReplace(Copy(zone, 4, MaxInt), '''', '', [rfReplaceAll]), 1, 2);
end;

function FileSizeText(const AFileName: String): String;
var
  info: TSearchRec;
begin
  Result := '';
  if FindFirst(AFileName, faAnyFile, info) = 0 then
  begin
    if info.Size >= 1024 * 1024 then
      Result := Format('%.1f MB (%d bytes)', [info.Size / (1024 * 1024), info.Size])
    else if info.Size >= 1024 then
      Result := Format('%.1f KB (%d bytes)', [info.Size / 1024, info.Size])
    else
      Result := Format('%d bytes', [info.Size]);
  end;
  FindClose(info);
end;

function BytesToHex(const AValue: TBytes): String;
var
  i: Integer;
begin
  Result := '';
  for i := 0 to High(AValue) do
    Result := Result + IntToHex(AValue[i], 2);
end;

function TextOrNotSet(const AValue: String): String;
begin
  if AValue = '' then
    Result := '(not set)'
  else
    Result := AValue;
end;

function YesNo(AValue: Boolean; const AReason: String = ''): String;
begin
  if AValue then
    Result := 'yes'
  else if AReason <> '' then
    Result := 'no - ' + AReason
  else
    Result := 'no';
end;

{ TDocInfoF }

procedure TDocInfoF.bCloseClick(Sender: TObject);
begin
  Close;
end;

procedure TDocInfoF.FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if Key = VK_ESCAPE then
    Close;
end;

procedure TDocInfoF.AddSection(const ACaption: String);
var
  item: TListItem;
begin
  if lvInfo.Items.Count > 0 then
    lvInfo.Items.Add.Caption := '';
  item := lvInfo.Items.Add;
  item.Caption := '[' + ACaption + ']';
  item.SubItems.Add('');
end;

procedure TDocInfoF.AddValue(const AName, AValue: String);
var
  item: TListItem;
begin
  item := lvInfo.Items.Add;
  item.Caption := AName;
  item.SubItems.Add(AValue);
end;

procedure TDocInfoF.ShowDocumentInfo(ADoc: TPdfDocument);
var
  meta: TPdfMetadata;
  size: TPdfPageSize;
  perm: TPdfPermission;
  perms: TPdfPermissions;
  permText, reason: String;
  level: TPdfA3Conformance;
  attachments: TPdfAttachmentList;
  ok: Boolean;
begin
  Screen.Cursor := crHourGlass;
  lvInfo.Items.BeginUpdate;
  try
    lvInfo.Items.Clear;

    AddSection('File');
    AddValue('File name', TextOrNotSet(ExtractFileName(ADoc.FileName)));
    AddValue('Folder', TextOrNotSet(ExtractFileDir(ADoc.FileName)));
    if ADoc.FileName <> '' then
      AddValue('File size', FileSizeText(ADoc.FileName));

    AddSection('Metadata');
    meta := ADoc.Metadata;
    AddValue('Title', TextOrNotSet(meta.Title));
    AddValue('Author', TextOrNotSet(meta.Author));
    AddValue('Subject', TextOrNotSet(meta.Subject));
    AddValue('Keywords', TextOrNotSet(meta.Keywords));
    AddValue('Creator', TextOrNotSet(meta.Creator));
    AddValue('Producer', TextOrNotSet(meta.Producer));
    AddValue('Created', TextOrNotSet(PdfDateToText(meta.CreationDate)));
    AddValue('Modified', TextOrNotSet(PdfDateToText(meta.ModDate)));

    AddSection('Document');
    if ADoc.FileVersion > 0 then
      AddValue('PDF version', Format('%d.%d', [ADoc.FileVersion div 10, ADoc.FileVersion mod 10]))
    else
      AddValue('PDF version', 'unknown');
    AddValue('Pages', IntToStr(ADoc.PageCount));
    if ADoc.PageCount > 0 then
    begin
      size := ADoc.PageSizes[0];
      AddValue('Page size (first page)', Format('%.0f x %.0f pt (%.0f x %.0f mm)',
        [size.Width, size.Height, size.Width * 25.4 / 72, size.Height * 25.4 / 72]));
    end;
    AddValue('Language', TextOrNotSet(ADoc.Language));
    AddValue('Form type', FORM_TYPE_NAMES[ADoc.FormType]);
    attachments := TPdfAttachmentList.Create(ADoc);
    try
      AddValue('Attachments', IntToStr(attachments.Count));
    finally
      attachments.Free;
    end;
    AddValue('Encrypted', YesNo(ADoc.IsEncrypted));
    perms := ADoc.Permissions;
    permText := '';
    for perm := Low(TPdfPermission) to High(TPdfPermission) do
    begin
      if perm in perms then
      begin
        if permText <> '' then
          permText := permText + ', ';
        permText := permText + PERMISSION_NAMES[perm];
      end;
    end;
    AddValue('Permissions', TextOrNotSet(permText));
    AddValue('File identifier', TextOrNotSet(BytesToHex(ADoc.FileIdentifier)));

    AddSection('PDF/A');
    level := ADoc.PdfA3Conformance(reason);
    if level = pdfaNone then
      AddValue('PDF/A-3 conformance', 'none - ' + reason)
    else
      AddValue('PDF/A-3 conformance', PDFA3_CONFORMANCE_NAMES[level]);
    ok := ADoc.HasAllFontsEmbedded(reason);
    AddValue('All fonts embedded', YesNo(ok, reason));
    ok := ADoc.HasUnicodeMapping(reason);
    AddValue('Unicode mapping of fonts', YesNo(ok, reason));
  finally
    lvInfo.Items.EndUpdate;
    Screen.Cursor := crDefault;
  end;
end;

end.
