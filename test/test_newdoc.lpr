program test_newdoc;

{$mode objfpc}{$H+}
{$APPTYPE CONSOLE}

{ Checks that FPDF_CreateNewDocument, used by TPdfCreator and by the split
  functions, works with the PDFium build in use. Every call is
  printed BEFORE it runs, so after a crash the last line names the culprit.

  Usage: test_newdoc [font.ttf] [path of the PDFium library]

  Writes test_newdoc.pdf in the current folder. }

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Classes, SysUtils, PdfiumLib, PdfiumCore;

const
  REPEATS = 100;

type
  TStreamWriter = record
    Base: FPDF_FILEWRITE; // must be the first field
    Stream: TStream;
  end;
  PStreamWriter = ^TStreamWriter;

var
  Verbose: Boolean = True;
  FontData: TMemoryStream;

procedure Step(const AText: String);
begin
  if Verbose then
  begin
    WriteLn('  ', AText);
    Flush(Output);
  end;
end;

procedure Check(ACondition: Boolean; const AText: String);
begin
  if not ACondition then
    raise Exception.Create('failed: ' + AText);
end;

function WriteBlock(AThis: PFPDF_FILEWRITE; AData: Pointer; ASize: FPDF_ULONG): Integer; cdecl;
begin
  PStreamWriter(AThis)^.Stream.WriteBuffer(AData^, ASize);
  Result := 1;
end;

{ AVersion = 0 uses FPDF_SaveAsCopy, i.e. no version is forced }
procedure SaveDoc(ADoc: FPDF_DOCUMENT; ADest: TMemoryStream; AVersion: Integer);
var
  writer: TStreamWriter;
begin
  ADest.Clear;
  FillChar(writer, SizeOf(writer), 0);
  writer.Base.version := 1;
  writer.Base.WriteBlock := @WriteBlock;
  writer.Stream := ADest;
  if AVersion = 0 then
  begin
    Step('FPDF_SaveAsCopy');
    Check(FPDF_SaveAsCopy(ADoc, @writer.Base, 0) <> 0, 'FPDF_SaveAsCopy');
  end
  else
  begin
    Step('FPDF_SaveWithVersion');
    Check(FPDF_SaveWithVersion(ADoc, @writer.Base, 0, AVersion) <> 0, 'FPDF_SaveWithVersion');
  end;
end;

function Header(AStream: TMemoryStream): String;
begin
  SetString(Result, PAnsiChar(AStream.Memory), 8);
end;

procedure DocumentQueries(ADoc: FPDF_DOCUMENT);
var
  version: Integer;
  buf: array[0..255] of Byte;
begin
  Step('FPDF_GetPageCount');
  Check(FPDF_GetPageCount(ADoc) = 0, 'a new document should have no pages');
  Step('FPDF_GetFileVersion');
  version := 0;
  FPDF_GetFileVersion(ADoc, version); // may legitimately return nothing here
  Step('FPDF_GetDocPermissions');
  FPDF_GetDocPermissions(ADoc);
  Step('FPDF_GetMetaText');
  FPDF_GetMetaText(ADoc, 'Title', @buf, SizeOf(buf));
  Step('FPDF_GetFormType');
  FPDF_GetFormType(ADoc);
end;

procedure AddTextPage(ADoc: FPDF_DOCUMENT);
var
  page: FPDF_PAGE;
  font: FPDF_FONT;
  obj: FPDF_PAGEOBJECT;
  bitmap: FPDF_BITMAP;
  text: UnicodeString;
begin
  Step('FPDFPage_New');
  page := FPDFPage_New(ADoc, 0, 595, 842);
  Check(page <> nil, 'FPDFPage_New');
  Step('FPDFText_LoadFont');
  font := FPDFText_LoadFont(ADoc, FontData.Memory, FontData.Size, FPDF_FONT_TRUETYPE, 1);
  Check(font <> nil, 'FPDFText_LoadFont');
  Step('FPDFPageObj_CreateTextObj');
  obj := FPDFPageObj_CreateTextObj(ADoc, font, 20);
  Check(obj <> nil, 'FPDFPageObj_CreateTextObj');
  text := 'Document created with FPDF_CreateNewDocument';
  Step('FPDFText_SetText');
  Check(FPDFText_SetText(obj, PWideChar(text)) <> 0, 'FPDFText_SetText');
  FPDFPageObj_Transform(obj, 1, 0, 0, 1, 50, 780);
  Step('FPDFPage_InsertObject');
  FPDFPage_InsertObject(page, obj);
  Step('FPDFPage_GenerateContent');
  Check(FPDFPage_GenerateContent(page) <> 0, 'FPDFPage_GenerateContent');
  FPDF_ClosePage(page);

  Step('FPDF_LoadPage + FPDF_RenderPageBitmap');
  page := FPDF_LoadPage(ADoc, 0);
  Check(page <> nil, 'FPDF_LoadPage');
  bitmap := FPDFBitmap_CreateEx(200, 283, FPDFBitmap_BGRA, nil, 0);
  Check(bitmap <> nil, 'FPDFBitmap_CreateEx');
  FPDFBitmap_FillRect(bitmap, 0, 0, 200, 283, $FFFFFFFF);
  FPDF_RenderPageBitmap(bitmap, page, 0, 0, 200, 283, 0, 0);
  FPDFBitmap_Destroy(bitmap);
  FPDF_ClosePage(page);

  Step('FPDFFont_Close');
  FPDFFont_Close(font);
end;

procedure ImportTest(ASource: TMemoryStream);
var
  src, dest: FPDF_DOCUMENT;
begin
  Step('FPDF_LoadMemDocument64 (source of the import)');
  src := FPDF_LoadMemDocument64(ASource.Memory, ASource.Size, nil);
  Check(src <> nil, 'FPDF_LoadMemDocument64');
  try
    Step('FPDF_CreateNewDocument (destination)');
    dest := FPDF_CreateNewDocument();
    Check(dest <> nil, 'FPDF_CreateNewDocument');
    try
      Step('FPDF_ImportPages');
      Check(FPDF_ImportPages(dest, src, nil, 0) <> 0, 'FPDF_ImportPages');
      Check(FPDF_GetPageCount(dest) = 1, 'page count after the import');
    finally
      FPDF_CloseDocument(dest);
    end;
  finally
    FPDF_CloseDocument(src);
  end;
end;

procedure RunOnce(AResult: TMemoryStream);
var
  doc: FPDF_DOCUMENT;
  forced: TMemoryStream;
begin
  Step('FPDF_CreateNewDocument');
  doc := FPDF_CreateNewDocument();
  Check(doc <> nil, 'FPDF_CreateNewDocument');
  DocumentQueries(doc);
  AddTextPage(doc);
  SaveDoc(doc, AResult, 0);
  Step('header without forcing a version: ' + Header(AResult));
  forced := TMemoryStream.Create;
  try
    SaveDoc(doc, forced, 17);
  finally
    forced.Free;
  end;
  Step('FPDF_CloseDocument');
  FPDF_CloseDocument(doc);
  ImportTest(AResult);
end;

procedure WrapperTest(AStream: TMemoryStream);
var
  doc: TPdfDocument;
begin
  Step('TPdfDocument.LoadFromStream');
  AStream.Position := 0;
  doc := TPdfDocument.Create;
  try
    doc.LoadFromStream(AStream);
    Check(doc.PageCount = 1, 'page count seen by TPdfDocument');
  finally
    doc.Free;
  end;
end;

function FindFont: String;
const
  CANDIDATES: array[0..3] of String = (
    'C:\Windows\Fonts\arial.ttf',
    '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
    '/usr/share/fonts/TTF/DejaVuSans.ttf',
    '/System/Library/Fonts/Supplemental/Arial.ttf');
var
  i: Integer;
begin
  if ParamCount >= 1 then
    exit(ParamStr(1));
  Result := '';
  for i := Low(CANDIDATES) to High(CANDIDATES) do
    if FileExists(CANDIDATES[i]) then
      exit(CANDIDATES[i]);
end;

var
  pdf: TMemoryStream;
  i: Integer = 0;
begin
  try
    FontData := TMemoryStream.Create;
    pdf := TMemoryStream.Create;
    try
      FontData.LoadFromFile(FindFont);
      if ParamCount >= 2 then
        PdfiumInitialize(ParamStr(2))
      else
        PdfiumEnsureInitialized;
      Check(PdfiumEditingAvailable, 'the library lacks the editing functions');
      WriteLn('Platform: ', {$I %FPCTARGETCPU%}, '-', {$I %FPCTARGETOS%},
        ', FPC ', {$I %FPCVERSION%});

      WriteLn('First run, step by step:');
      RunOnce(pdf);
      WrapperTest(pdf);
      pdf.SaveToFile('test_newdoc.pdf');

      WriteLn('Repeating ', REPEATS, ' times...');
      Verbose := False;
      while i < REPEATS do
      begin
        Inc(i);
        RunOnce(pdf);
      end;

      WriteLn('RESULT: OK, no crash. Saved header (no version forced): ', Header(pdf));
    finally
      pdf.Free;
      FontData.Free;
    end;
  except
    on E: Exception do
    begin
      WriteLn('RESULT: ', E.ClassName, ': ', E.Message, '  (repetition ', i, ')');
      ExitCode := 1;
    end;
  end;
end.
