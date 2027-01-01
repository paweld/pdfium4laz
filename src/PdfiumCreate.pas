unit PdfiumCreate;

{$mode objfpc}{$H+}{$inline on}

{ Building a new PDF from scratch: pages, TrueType text, vector rectangles and
  bitmap images, on top of TPdfDocument.

  Page space follows the PDF convention: the origin (0, 0) is the BOTTOM-LEFT
  corner and the unit is the point (1/72 inch). An A4 page is 595.28 x 841.89,
  so a title near the top sits at a large Y (e.g. 780).

  Typical use:

    Creator := TPdfCreator.Create;
    try
      Page := Creator.AddPage(PDF_PAGE_A4_WIDTH, PDF_PAGE_A4_HEIGHT);
      Font := Creator.LoadFont('C:\Windows\Fonts\arial.ttf');
      Creator.DrawText(Page, Font, 'Hello', 50, 780, 20, clNavy);
      Creator.SaveToFile('hello.pdf');
    finally
      Creator.Free;
    end;

  Everything drawn is kept in memory by PDFium until SaveToFile/SaveToStream. }

interface

uses
  Classes, SysUtils, Graphics, contnrs, PdfiumLib, PdfiumCore;

const
  PDF_PAGE_A4_WIDTH = 595.28;
  PDF_PAGE_A4_HEIGHT = 841.89;
  PDF_PAGE_LETTER_WIDTH = 612.0;
  PDF_PAGE_LETTER_HEIGHT = 792.0;

type
  TPdfCreator = class;

  { A TrueType font embedded into the document being created. Obtained from
    TPdfCreator.LoadFont and owned by that TPdfCreator - never free it yourself. }
  TPdfFont = class
  private
    FOwner: TPdfCreator;
    FHandle: FPDF_FONT;
    FData: TBytes; // kept alive for as long as PDFium may refer to it
    constructor Create(AOwner: TPdfCreator; const AData: TBytes);
  public
    destructor Destroy; override;
    property Handle: FPDF_FONT read FHandle;
  end;

  TPdfCreator = class
  private
    FDoc: TPdfDocument;
    FFonts: TObjectList;
    FImages: TObjectList;
    FPageCount: Integer;      // pages added by AddPage
    procedure CheckPage(APage: TPdfPage);
    function CreateFont(const AData: TBytes): TPdfFont;
    procedure GenerateAllContent;
  public
    { Raises EPdfiumError if the loaded PDFium library lacks the page-content
      creation functions (see PdfiumEditingAvailable in PdfiumLib.pas). }
    constructor Create(const ALibraryPath: String = '');
    destructor Destroy; override;

    { Appends a blank page of AWidth x AHeight points and returns it. The page is
      owned by Document (do not free it). }
    function AddPage(AWidth, AHeight: Double): TPdfPage;

    { TrueType (.ttf) only. The font is embedded in the PDF and maps the full
      Unicode range, so accented letters and symbols present in the font work. }
    function LoadFont(const AFileName: String): TPdfFont;
    function LoadFontFromStream(AStream: TStream): TPdfFont;

    { AText is UTF-8. (AX, AY) is the left end of the text BASELINE. }
    procedure DrawText(APage: TPdfPage; AFont: TPdfFont; const AText: String; AX, AY, ASize: Double;
      AColor: TColor = clBlack);

    { Rectangle with its bottom-left corner at (AX, AY). Pass clNone as
      AFillColor for no fill and/or as AStrokeColor for no outline. }
    procedure DrawRect(APage: TPdfPage; AX, AY, AWidth, AHeight: Double; AFillColor: TColor;
      AStrokeColor: TColor = clNone; AStrokeWidth: Double = 1.0);

    { APixels points to APixelWidth * APixelHeight 32-bit pixels in B,G,R,A byte
      order (a Pascal LongWord $AARRGGBB on little-endian CPUs), first row at the
      TOP. The pixels are copied. The image is stretched to AWidth x AHeight
      points with its bottom-left corner at (AX, AY). }
    procedure DrawImageBGRA(APage: TPdfPage; const APixels; APixelWidth, APixelHeight: Integer;
      AX, AY, AWidth, AHeight: Double);

    { Finalises every page and writes the PDF. Needs at least one page. }
    procedure SaveToStream(ADest: TStream);
    procedure SaveToFile(const AFileName: String; AVersion: Integer = 0);

    property Document: TPdfDocument read FDoc;
    property PageCount: Integer read FPageCount;
  end;

implementation

type
  { Pixel buffer + PDFium bitmap handle of one image added with DrawImageBGRA.
    Kept until the creator is destroyed, since PDFium may still refer to the
    pixels until the document has been saved. }
  TImageHold = class
  public
    Pixels: TBytes;
    Bitmap: FPDF_BITMAP;
    destructor Destroy; override;
  end;

destructor TImageHold.Destroy;
begin
  if (Bitmap <> nil) and Assigned(FPDFBitmap_Destroy) then
    FPDFBitmap_Destroy(Bitmap);
  inherited Destroy;
end;

procedure SplitColor(AColor: TColor; out R, G, B: LongWord);
var
  c: Cardinal;
begin
  c := Cardinal(ColorToRGB(AColor));
  R := c and $FF;
  G := (c shr 8) and $FF;
  B := (c shr 16) and $FF;
end;

{ TPdfFont }

constructor TPdfFont.Create(AOwner: TPdfCreator; const AData: TBytes);
begin
  inherited Create;
  FOwner := AOwner;
  FData := AData;
  if Length(FData) = 0 then
    raise EPdfiumError.Create('LoadFont: the font data is empty.');
  FOwner.FDoc.Lock.Enter;
  try
    FHandle := FPDFText_LoadFont(FOwner.FDoc.Handle, @FData[0], LongWord(Length(FData)), FPDF_FONT_TRUETYPE, 1);
  finally
    FOwner.FDoc.Lock.Leave;
  end;
  if FHandle = nil then
    raise EPdfiumError.Create('LoadFont: PDFium could not load the font (only TrueType .ttf fonts are supported).');
end;

destructor TPdfFont.Destroy;
begin
  if (FHandle <> nil) and Assigned(FPDFFont_Close) then
  begin
    FOwner.FDoc.Lock.Enter;
    try
      FPDFFont_Close(FHandle);
    finally
      FOwner.FDoc.Lock.Leave;
    end;
  end;
  inherited Destroy;
end;

{ TPdfCreator }

constructor TPdfCreator.Create(const ALibraryPath: String);
begin
  inherited Create;
  FFonts := TObjectList.Create(True);
  FImages := TObjectList.Create(True);
  FDoc := TPdfDocument.Create(ALibraryPath);
  if not PdfiumEditingAvailable then
    raise EPdfiumError.Create('The loaded PDFium library does not export the page-content creation functions.');
  FDoc.CreateNew;
end;

destructor TPdfCreator.Destroy;
begin
  { Order matters: fonts are closed while the document is still open. }
  FImages.Free;
  FFonts.Free;
  FDoc.Free;
  inherited Destroy;
end;

procedure TPdfCreator.CheckPage(APage: TPdfPage);
begin
  if (APage = nil) or (APage.Document <> FDoc) then
    raise EPdfiumError.Create('The page does not belong to this document.');
end;

function TPdfCreator.AddPage(AWidth, AHeight: Double): TPdfPage;
var
  h: FPDF_PAGE;
  index: Integer;
begin
  if (AWidth <= 0) or (AHeight <= 0) then
    raise EPdfiumError.Create('AddPage: the page size must be positive.');
  index := FPageCount;
  FDoc.Lock.Enter;
  try
    h := FPDFPage_New(FDoc.Handle, index, AWidth, AHeight);
    if h = nil then
      raise EPdfiumError.Create('AddPage: PDFium could not create the page.');
    { TPdfDocument keeps its own page handle; use that one for all editing. }
    FPDF_ClosePage(h);
  finally
    FDoc.Lock.Leave;
  end;
  Result := FDoc.Pages[index];
  Inc(FPageCount);
end;

function TPdfCreator.CreateFont(const AData: TBytes): TPdfFont;
begin
  Result := TPdfFont.Create(Self, AData);
  FFonts.Add(Result);
end;

function TPdfCreator.LoadFont(const AFileName: String): TPdfFont;
var
  fs: TFileStream;
begin
  fs := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
  try
    Result := LoadFontFromStream(fs);
  finally
    fs.Free;
  end;
end;

function TPdfCreator.LoadFontFromStream(AStream: TStream): TPdfFont;
var
  data: TBytes;
  size: Int64;
begin
  if AStream = nil then
    raise EPdfiumError.Create('LoadFontFromStream: AStream must not be nil.');
  size := AStream.Size - AStream.Position;
  SetLength(data, size);
  if size > 0 then
    AStream.ReadBuffer(data[0], Longint(size));
  Result := CreateFont(data);
end;

procedure TPdfCreator.DrawText(APage: TPdfPage; AFont: TPdfFont; const AText: String; AX, AY, ASize: Double;
  AColor: TColor);
var
  obj: FPDF_PAGEOBJECT;
  wide: UnicodeString;
  r, g, b: LongWord;
begin
  CheckPage(APage);
  if (AFont = nil) or (AFont.FOwner <> Self) then
    raise EPdfiumError.Create('DrawText: the font does not belong to this document.');
  if ASize <= 0 then
    raise EPdfiumError.Create('DrawText: the font size must be positive.');
  wide := UTF8Decode(AText);
  SplitColor(AColor, r, g, b);
  FDoc.Lock.Enter;
  try
    obj := FPDFPageObj_CreateTextObj(FDoc.Handle, AFont.Handle, ASize);
    if obj = nil then
      raise EPdfiumError.Create('DrawText: PDFium could not create the text object.');
    if FPDFText_SetText(obj, PWideChar(wide)) = 0 then
    begin
      FPDFPageObj_Destroy(obj);
      raise EPdfiumError.Create('DrawText: PDFium could not set the text.');
    end;
    FPDFPageObj_SetFillColor(obj, r, g, b, 255);
    FPDFPageObj_Transform(obj, 1, 0, 0, 1, AX, AY);
    FPDFPage_InsertObject(APage.Handle, obj);
  finally
    FDoc.Lock.Leave;
  end;
end;

procedure TPdfCreator.DrawRect(APage: TPdfPage; AX, AY, AWidth, AHeight: Double; AFillColor, AStrokeColor: TColor;
  AStrokeWidth: Double);
var
  obj: FPDF_PAGEOBJECT;
  r, g, b: LongWord;
  hasFill, hasStroke: Boolean;
  fillMode: Integer;
begin
  CheckPage(APage);
  hasFill := AFillColor <> clNone;
  hasStroke := AStrokeColor <> clNone;
  FDoc.Lock.Enter;
  try
    obj := FPDFPageObj_CreateNewPath(AX, AY);
    if obj = nil then
      raise EPdfiumError.Create('DrawRect: PDFium could not create the path.');
    FPDFPath_LineTo(obj, AX + AWidth, AY);
    FPDFPath_LineTo(obj, AX + AWidth, AY + AHeight);
    FPDFPath_LineTo(obj, AX, AY + AHeight);
    FPDFPath_Close(obj);
    if hasFill then
    begin
      SplitColor(AFillColor, r, g, b);
      FPDFPageObj_SetFillColor(obj, r, g, b, 255);
      fillMode := FPDF_FILLMODE_ALTERNATE;
    end
    else
      fillMode := FPDF_FILLMODE_NONE;
    if hasStroke then
    begin
      SplitColor(AStrokeColor, r, g, b);
      FPDFPageObj_SetStrokeColor(obj, r, g, b, 255);
      FPDFPageObj_SetStrokeWidth(obj, AStrokeWidth);
    end;
    FPDFPath_SetDrawMode(obj, fillMode, Ord(hasStroke));
    FPDFPage_InsertObject(APage.Handle, obj);
  finally
    FDoc.Lock.Leave;
  end;
end;

procedure TPdfCreator.DrawImageBGRA(APage: TPdfPage; const APixels; APixelWidth, APixelHeight: Integer;
  AX, AY, AWidth, AHeight: Double);
var
  hold: TImageHold;
  obj: FPDF_PAGEOBJECT;
  byteCount: Integer;
begin
  CheckPage(APage);
  if (APixelWidth <= 0) or (APixelHeight <= 0) then
    raise EPdfiumError.Create('DrawImageBGRA: the image size must be positive.');
  byteCount := APixelWidth * APixelHeight * 4;
  hold := TImageHold.Create;
  FImages.Add(hold); // owned from here on, released with the creator even if an error follows
  SetLength(hold.Pixels, byteCount);
  Move(APixels, hold.Pixels[0], byteCount);
  FDoc.Lock.Enter;
  try
    hold.Bitmap := FPDFBitmap_CreateEx(APixelWidth, APixelHeight, FPDFBitmap_BGRA, @hold.Pixels[0], APixelWidth * 4);
    if hold.Bitmap = nil then
      raise EPdfiumError.Create('DrawImageBGRA: PDFium could not create the bitmap.');
    obj := FPDFPageObj_NewImageObj(FDoc.Handle);
    if obj = nil then
      raise EPdfiumError.Create('DrawImageBGRA: PDFium could not create the image object.');
    if FPDFImageObj_SetBitmap(nil, 0, obj, hold.Bitmap) = 0 then
    begin
      FPDFPageObj_Destroy(obj);
      raise EPdfiumError.Create('DrawImageBGRA: PDFium could not attach the bitmap.');
    end;
    { A new image object covers the unit square; this scales and places it. }
    FPDFPageObj_Transform(obj, AWidth, 0, 0, AHeight, AX, AY);
    FPDFPage_InsertObject(APage.Handle, obj);
  finally
    FDoc.Lock.Leave;
  end;
end;

procedure TPdfCreator.GenerateAllContent;
var
  i: Integer;
  page: TPdfPage;
begin
  if FPageCount = 0 then
    raise EPdfiumError.Create('Save: the document has no pages - call AddPage first.');
  { Mandatory: without it the objects inserted on a page are not written. }
  for i := 0 to FPageCount - 1 do
  begin
    page := FDoc.Pages[i];
    FDoc.Lock.Enter;
    try
      if FPDFPage_GenerateContent(page.Handle) = 0 then
        raise EPdfiumError.Create(Format('Save: PDFium could not generate the content of page %d.', [i + 1]));
    finally
      FDoc.Lock.Leave;
    end;
  end;
end;

procedure TPdfCreator.SaveToStream(ADest: TStream);
begin
  GenerateAllContent;
  FDoc.SaveToStream(ADest);
end;

procedure TPdfCreator.SaveToFile(const AFileName: String; AVersion: Integer);
begin
  GenerateAllContent;
  FDoc.SaveToFile(AFileName, AVersion);
end;

end.
