unit CreatePdfU;

{$mode objfpc}{$H+}

{ Shows every way of creating a PDF from scratch with pdfium4laz (TPdfCreator).
  Each page carries its own description:

    1. A4 portrait    introduction, coordinate system, word-wrapped paragraphs
    2. A4 portrait    text: sizes, colors, Unicode, alignment, a second font
    3. A4 portrait    rectangles: fill, outline, lines, boxes
    4. A4 portrait    images: pixel buffer, alpha channel, scaling, image file
    5. A4 LANDSCAPE   a table and a bar chart
    6. US Letter      standard and custom page sizes
    7. custom size    a small badge

  Page numbers are added at the end through Creator.Document, the document is
  saved to a stream, then reopened as a check. The caller decides what to do
  with the stream: show it, write it to a file, send it. }

interface

uses
  Classes, SysUtils, Graphics;

type
  TLogEvent = procedure(const AText: String) of object;

{ The first common TrueType font found (Arial, DejaVu Sans), or '' }
function FindDefaultFont: String;
{ Milliseconds from an arbitrary origin, to measure elapsed times. }
function NowMs: Double;
{ Writes the document into ADest, which must be empty. APictureFile may be empty:
  a picture is then drawn in memory. ALog receives each step with its duration,
  then the summary of the reopened document; it may be nil. }
procedure CreateDemoPdf(const AFontFile, APictureFile: String; ADest: TMemoryStream; ALog: TLogEvent);

implementation

uses
  {$IFDEF UNIX}Unix,{$ENDIF} FPImage, FPReadPNG, FPReadJPEG, FPReadBMP, PdfiumLib, PdfiumCore, PdfiumCreate;

const
  MARGIN = 50;

type
  TTextAlign = (taLeft, taCenter, taRight);
  TPixelBuffer = array of LongWord; // $AARRGGBB, first row at the top

var
  Creator: TPdfCreator;
  Regular, Bold: TPdfFont;
  cTitle, cText, cMuted, cAccent, cLight: TColor;

{ --------------------------------------------------------------- timing ---- }

{$IFDEF WINDOWS}
// Declared here to avoid the Windows unit; Now is too coarse to time a page.
function QueryPerformanceCounter(out ACount: Int64): LongBool; stdcall; external 'kernel32.dll';
function QueryPerformanceFrequency(out AFrequency: Int64): LongBool; stdcall; external 'kernel32.dll';

function NowMs: Double;
var
  count, frequency: Int64;
begin
  QueryPerformanceFrequency(frequency);
  QueryPerformanceCounter(count);
  Result := count * 1000 / frequency;
end;
{$ELSE}
function NowMs: Double;
var
  tv: TTimeVal;
begin
  fpGetTimeOfDay(@tv, nil); // microseconds; Now stops at milliseconds
  Result := tv.tv_sec * 1000.0 + tv.tv_usec / 1000;
end;
{$ENDIF}

{ Logs the time elapsed since AStart, then restarts AStart for the next step. }
procedure LogStep(ALog: TLogEvent; const AText: String; var AStart: Double);
begin
  if Assigned(ALog) then
    ALog(Format('%s: %.2f ms', [AText, NowMs - AStart]));
  AStart := NowMs;
end;

{ As LogStep, for the page just added: its number and size are included. }
procedure LogPage(ALog: TLogEvent; const ATitle: String; var AStart: Double);
var
  Page: TPdfPage;
  kind: String;
begin
  Page := Creator.Document.Pages[Creator.PageCount - 1];
  if Page.Width > Page.Height then
    kind := 'landscape'
  else
    kind := 'portrait';
  LogStep(ALog, Format('Page %d, %s (%.0f x %.0f pt, %s)',
    [Creator.PageCount, ATitle, Page.Width, Page.Height, kind]), AStart);
end;

{ ---------------------------------------------------------------- fonts ---- }

function FirstExisting(const ACandidates: array of String): String;
var
  i: Integer;
begin
  Result := '';
  for i := Low(ACandidates) to High(ACandidates) do
    if FileExists(ACandidates[i]) then
      exit(ACandidates[i]);
end;

function FindDefaultFont: String;
begin
  Result := FirstExisting([
    'C:\Windows\Fonts\arial.ttf',
    '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
    '/usr/share/fonts/dejavu/DejaVuSans.ttf',
    '/usr/share/fonts/TTF/DejaVuSans.ttf',
    '/Library/Fonts/Arial.ttf',
    '/System/Library/Fonts/Supplemental/Arial.ttf']);
end;

function FindBoldFont: String;
begin
  Result := FirstExisting([
    'C:\Windows\Fonts\arialbd.ttf',
    '/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf',
    '/usr/share/fonts/dejavu/DejaVuSans-Bold.ttf',
    '/usr/share/fonts/TTF/DejaVuSans-Bold.ttf',
    '/Library/Fonts/Arial Bold.ttf',
    '/System/Library/Fonts/Supplemental/Arial Bold.ttf']);
end;

{ Loads the font through a stream (LoadFontFromStream): the same call works with
  a resource (TResourceStream) or a font received from a database. }
function LoadFontViaStream(const AFileName: String): TPdfFont;
var
  ms: TMemoryStream;
begin
  ms := TMemoryStream.Create;
  try
    ms.LoadFromFile(AFileName);
    ms.Position := 0;
    Result := Creator.LoadFontFromStream(ms);
  finally
    ms.Free; // the data has been copied: the stream is no longer needed
  end;
end;

{ -------------------------------------------------------- text helpers ----- }

{ Width in points of AText. TPdfCreator has no measuring method, so a temporary
  text object is built with the raw PDFium functions, measured and destroyed. }
function TextWidth(AFont: TPdfFont; const AText: String; ASize: Double): Double;
var
  obj: FPDF_PAGEOBJECT;
  wide: UnicodeString;
  l, b, r, t: Single;
begin
  Result := 0;
  if AText = '' then
    exit;
  wide := UTF8Decode(AText);
  Creator.Document.Lock.Enter;
  try
    obj := FPDFPageObj_CreateTextObj(Creator.Document.Handle, AFont.Handle, ASize);
    if obj = nil then
      exit;
    try
      if (FPDFText_SetText(obj, PWideChar(wide)) <> 0) and (FPDFPageObj_GetBounds(obj, l, b, r, t) <> 0) then
        Result := r - l;
    finally
      FPDFPageObj_Destroy(obj); // never inserted in a page, so it is ours to free
    end;
  finally
    Creator.Document.Lock.Leave;
  end;
end;

{ AX is the left edge, the center or the right edge, depending on AAlign. }
procedure DrawAligned(APage: TPdfPage; AFont: TPdfFont; const AText: String; AX, AY, ASize: Double;
  AAlign: TTextAlign; AColor: TColor);
begin
  case AAlign of
    taCenter: AX := AX - TextWidth(AFont, AText, ASize) / 2;
    taRight: AX := AX - TextWidth(AFont, AText, ASize);
  end;
  Creator.DrawText(APage, AFont, AText, AX, AY, ASize, AColor);
end;

{ Word-wraps AText inside AMaxWidth points. AY is the baseline of the first line;
  returns the baseline available for whatever comes next. }
function DrawParagraph(APage: TPdfPage; const AText: String; AX, AY, AMaxWidth: Double;
  ASize: Double = 11): Double;
var
  words: TStringList;
  line, candidate: String;
  i: Integer;
begin
  words := TStringList.Create;
  try
    words.Delimiter := ' ';
    words.StrictDelimiter := True;
    words.DelimitedText := AText;
    line := '';
    for i := 0 to words.Count - 1 do
    begin
      if line = '' then
        candidate := words[i]
      else
        candidate := line + ' ' + words[i];
      if (line <> '') and (TextWidth(Regular, candidate, ASize) > AMaxWidth) then
      begin
        Creator.DrawText(APage, Regular, line, AX, AY, ASize, cText);
        AY := AY - ASize * 1.4;
        line := words[i];
      end
      else
        line := candidate;
    end;
    if line <> '' then
    begin
      Creator.DrawText(APage, Regular, line, AX, AY, ASize, cText);
      AY := AY - ASize * 1.4;
    end;
    Result := AY - ASize * 0.6; // paragraph spacing
  finally
    words.Free;
  end;
end;

{ Page title with an accent rule and a description; returns the next baseline. }
function DrawHeader(APage: TPdfPage; const ATitle, ADescription: String): Double;
var
  top, width: Double;
begin
  top := APage.Height - MARGIN;
  width := APage.Width - 2 * MARGIN;
  Creator.DrawText(APage, Bold, ATitle, MARGIN, top - 16, 20, cTitle);
  Creator.DrawRect(APage, MARGIN, top - 28, width, 2, cAccent);
  Result := DrawParagraph(APage, ADescription, MARGIN, top - 50, width);
end;

procedure DrawCaption(APage: TPdfPage; const AText: String; AX, AY: Double);
begin
  Creator.DrawText(APage, Regular, AText, AX, AY, 9, cMuted);
end;

{ ------------------------------------------------------- image helpers ----- }

{ Converts any fcl-image picture to the B,G,R,A buffer DrawImageBGRA expects. }
procedure ImageToBuffer(AImage: TFPCustomImage; out APixels: TPixelBuffer);
var
  x, y: Integer;
  c: TFPColor;
begin
  SetLength(APixels, AImage.Width * AImage.Height);
  for y := 0 to AImage.Height - 1 do
    for x := 0 to AImage.Width - 1 do
    begin
      c := AImage.Colors[x, y];
      APixels[y * AImage.Width + x] := (LongWord(c.Alpha shr 8) shl 24) or (LongWord(c.Red shr 8) shl 16) or
        (LongWord(c.Green shr 8) shl 8) or LongWord(c.Blue shr 8);
    end;
end;

{ ---------------------------------------------------------------- pages ---- }

procedure PageIntroduction;
var
  Page: TPdfPage;
  y, w: Double;
begin
  Page := Creator.AddPage(PDF_PAGE_A4_WIDTH, PDF_PAGE_A4_HEIGHT);
  w := Page.Width - 2 * MARGIN;
  y := DrawHeader(Page, 'Creating PDF files with pdfium4laz',
    'This document is generated entirely by the demo_create program. It uses TPdfCreator to add pages, ' +
    'embed TrueType fonts, draw text, rectangles and bitmap images, and save the result to a stream or a file. ' +
    'Each of the following pages shows one group of features and describes how it is obtained.');

  Creator.DrawText(Page, Bold, 'Coordinate system', MARGIN, y - 10, 13, cTitle);
  y := DrawParagraph(Page,
    'The origin (0, 0) is the bottom-left corner of the page and Y grows upwards. The unit is the point, ' +
    '1/72 of an inch, so 1 mm is about 2.83 points. An A4 portrait page measures 595.28 x 841.89 points. ' +
    'For text, the given position is the left end of the baseline.', MARGIN, y - 30, w);

  { A small diagram of the two axes }
  Creator.DrawRect(Page, 90, y - 160, 180, 1.5, cTitle);
  Creator.DrawRect(Page, 90, y - 160, 1.5, 130, cTitle);
  Creator.DrawRect(Page, 87, y - 163, 8, 8, cAccent);
  Creator.DrawText(Page, Regular, '(0, 0)', 70, y - 178, 10, cText);
  Creator.DrawText(Page, Bold, 'X', 278, y - 164, 11, cTitle);
  Creator.DrawText(Page, Bold, 'Y', 86, y - 24, 11, cTitle);
  y := y - 215;

  Creator.DrawText(Page, Bold, 'Typical sequence', MARGIN, y, 13, cTitle);
  y := y - 22;
  y := DrawParagraph(Page, '1. Creator := TPdfCreator.Create', MARGIN + 10, y, w);
  y := DrawParagraph(Page, '2. Font := Creator.LoadFont(''arial.ttf'')', MARGIN + 10, y + 5, w);
  y := DrawParagraph(Page, '3. Page := Creator.AddPage(width, height)', MARGIN + 10, y + 5, w);
  y := DrawParagraph(Page, '4. Creator.DrawText / DrawRect / DrawImageBGRA', MARGIN + 10, y + 5, w);
  DrawParagraph(Page, '5. Creator.SaveToFile(''out.pdf''), then Creator.Free', MARGIN + 10, y + 5, w);
end;

procedure PageText;
const
  SIZES: array[0..4] of Integer = (8, 11, 14, 20, 28);
var
  Page: TPdfPage;
  i: Integer;
  y, center, right: Double;
  s: String;
begin
  Page := Creator.AddPage(PDF_PAGE_A4_WIDTH, PDF_PAGE_A4_HEIGHT);
  center := Page.Width / 2;
  right := Page.Width - MARGIN;
  y := DrawHeader(Page, 'Text',
    'DrawText writes one line of UTF-8 text with any size and color. The font is embedded in the file, ' +
    'so the document looks the same everywhere. Line breaks and alignment are up to the program: ' +
    'this demo measures the text to center it, to align it to the right and to wrap paragraphs.');

  DrawCaption(Page, 'Sizes', MARGIN, y - 5);
  y := y - 12;
  for i := Low(SIZES) to High(SIZES) do
  begin
    y := y - SIZES[i] * 1.35;
    Creator.DrawText(Page, Regular, Format('%d points - The quick brown fox', [SIZES[i]]), MARGIN, y, SIZES[i], cText);
  end;

  y := y - 34;
  DrawCaption(Page, 'Colors', MARGIN, y);
  y := y - 20;
  Creator.DrawText(Page, Regular, 'Black', 50, y, 14, clBlack);
  Creator.DrawText(Page, Regular, 'Red', 130, y, 14, clRed);
  Creator.DrawText(Page, Regular, 'Green', 200, y, 14, clGreen);
  Creator.DrawText(Page, Regular, 'Blue', 290, y, 14, clBlue);
  Creator.DrawText(Page, Regular, 'Custom RGB', 370, y, 14, RGBToColor(180, 90, 20));
  y := y - 24;
  Creator.DrawRect(Page, MARGIN, y - 6, 200, 22, cTitle);
  Creator.DrawText(Page, Bold, 'White text on a filled box', MARGIN + 8, y, 12, clWhite);

  y := y - 40;
  DrawCaption(Page, 'Unicode characters (those available in the font)', MARGIN, y);
  Creator.DrawText(Page, Regular, 'àèéìòù ÄÖÜß ñ ç ąęłżź   € £ ¥ © ® ° ± × ÷ – — “ ”', MARGIN, y - 20, 13, cText);
  Creator.DrawText(Page, Regular, 'Ελληνικά   Кириллица', MARGIN, y - 40, 13, cText);

  y := y - 80;
  DrawCaption(Page, 'Alignment (the thin line is the reference X)', MARGIN, y);
  y := y - 10;
  Creator.DrawRect(Page, center, y - 62, 0.5, 62, clSilver);
  DrawAligned(Page, Regular, 'Left aligned at the center line', center, y - 14, 12, taLeft, cText);
  DrawAligned(Page, Regular, 'Centered on the line', center, y - 34, 12, taCenter, cText);
  DrawAligned(Page, Regular, 'Right aligned to the line', center, y - 54, 12, taRight, cText);
  DrawAligned(Page, Regular, 'Right aligned to the page margin', right, y - 84, 12, taRight, cText);

  y := y - 120;
  DrawCaption(Page, 'Two fonts in the same line: the measured width gives the position of the next one', MARGIN, y);
  s := 'Total amount: ';
  Creator.DrawText(Page, Regular, s, MARGIN, y - 22, 14, cText);
  { a trailing space has no ink, so it is measured together with a marker character }
  Creator.DrawText(Page, Bold, '€ 1,234.50',
    MARGIN + TextWidth(Regular, s + '.', 14) - TextWidth(Regular, '.', 14), y - 22, 14, cTitle);
end;

procedure PageRectangles;
var
  Page: TPdfPage;
  i, col, row: Integer;
  y, x: Double;
begin
  Page := Creator.AddPage(PDF_PAGE_A4_WIDTH, PDF_PAGE_A4_HEIGHT);
  y := DrawHeader(Page, 'Rectangles and lines',
    'DrawRect takes the bottom-left corner, width, height, fill color, outline color and outline width. ' +
    'Passing clNone removes the fill or the outline. A very thin filled rectangle works as a horizontal ' +
    'or vertical line, which is enough for separators, grids and forms.');

  y := y - 80;
  Creator.DrawRect(Page, 50, y, 140, 60, RGBToColor(70, 130, 180));
  DrawCaption(Page, 'Fill only', 50, y - 14);
  Creator.DrawRect(Page, 225, y, 140, 60, clNone, clBlack, 1);
  DrawCaption(Page, 'Outline only', 225, y - 14);
  Creator.DrawRect(Page, 400, y, 140, 60, RGBToColor(255, 224, 130), RGBToColor(180, 90, 20), 3);
  DrawCaption(Page, 'Fill and outline', 400, y - 14);

  y := y - 50;
  DrawCaption(Page, 'Outline widths', MARGIN, y);
  y := y - 55;
  for i := 1 to 6 do
  begin
    x := 50 + (i - 1) * 84;
    Creator.DrawRect(Page, x, y, 66, 36, clNone, cTitle, i);
    DrawCaption(Page, Format('%d pt', [i]), x, y - 16);
  end;

  y := y - 45;
  DrawCaption(Page, 'Lines made with thin rectangles', MARGIN, y);
  for i := 1 to 4 do
    Creator.DrawRect(Page, MARGIN, y - i * 14, 495, i * 0.5, cText);

  y := y - 90;
  DrawCaption(Page, 'Color grid (painted in order: later objects cover earlier ones)', MARGIN, y);
  for row := 0 to 3 do
    for col := 0 to 11 do
      Creator.DrawRect(Page, 50 + col * 41, y - 40 - row * 30, 37, 26,
        RGBToColor(40 + col * 18, 80 + row * 45, 220 - col * 15));

  y := y - 160;
  DrawCaption(Page, 'A simple form', MARGIN, y);
  y := y - 35;
  Creator.DrawText(Page, Regular, 'Name', MARGIN, y + 6, 11, cText);
  Creator.DrawRect(Page, 110, y, 435, 22, cLight, clSilver);
  y := y - 32;
  Creator.DrawText(Page, Regular, 'Accept', MARGIN, y + 3, 11, cText);
  Creator.DrawRect(Page, 110, y, 14, 14, clNone, clBlack);
  Creator.DrawRect(Page, 113, y + 3, 8, 8, cAccent);
end;

procedure PageImages(const APictureFile: String);
const
  SIZE = 100;
var
  Page: TPdfPage;
  Gradient, Alpha, Checker, FromImage: TPixelBuffer;
  Picture: TFPMemoryImage;
  x, y, d: Integer;
  top, w, h: Double;
begin
  Page := Creator.AddPage(PDF_PAGE_A4_WIDTH, PDF_PAGE_A4_HEIGHT);
  top := DrawHeader(Page, 'Bitmap images',
    'DrawImageBGRA takes 32-bit pixels in B, G, R, A order, first row at the top, and stretches them to the ' +
    'requested rectangle. The pixels are copied, so the buffer can be reused or freed right after the call. ' +
    'The size in pixels and the size on the page are independent: more pixels per point mean a sharper print.');

  SetLength(Gradient, SIZE * SIZE);
  SetLength(Alpha, SIZE * SIZE);
  SetLength(Checker, 8 * 8);
  for y := 0 to SIZE - 1 do
    for x := 0 to SIZE - 1 do
    begin
      Gradient[y * SIZE + x] := $FF000000 or (LongWord(x * 255 div (SIZE - 1)) shl 16) or
        (LongWord(y * 255 div (SIZE - 1)) shl 8) or $22;
      { a red disc whose opacity grows from left to right }
      d := Sqr(x - SIZE div 2) + Sqr(y - SIZE div 2);
      if d <= Sqr(SIZE div 2 - 2) then
        Alpha[y * SIZE + x] := (LongWord(x * 255 div (SIZE - 1)) shl 24) or $00D02020
      else
        Alpha[y * SIZE + x] := 0;
    end;
  for y := 0 to 7 do
    for x := 0 to 7 do
      if Odd(x + y) then
        Checker[y * 8 + x] := $FF303030
      else
        Checker[y * 8 + x] := $FFE0E0E0;

  top := top - 150;
  Creator.DrawImageBGRA(Page, Gradient[0], SIZE, SIZE, 50, top, 140, 140);
  DrawCaption(Page, 'Gradient, 100 x 100 pixels', 50, top - 14);
  Creator.DrawRect(Page, 225, top, 140, 70, cTitle);
  Creator.DrawRect(Page, 225, top + 70, 140, 70, RGBToColor(255, 224, 130));
  Creator.DrawImageBGRA(Page, Alpha[0], SIZE, SIZE, 225, top, 140, 140);
  DrawCaption(Page, 'Alpha channel over rectangles', 225, top - 14);
  Creator.DrawImageBGRA(Page, Checker[0], 8, 8, 400, top, 140, 140);
  DrawCaption(Page, '8 x 8 pixels enlarged', 400, top - 14);

  top := top - 110;
  Creator.DrawImageBGRA(Page, Gradient[0], SIZE, SIZE, 50, top, 495, 60);
  DrawCaption(Page, 'The same buffer stretched to 495 x 60 points', 50, top - 14);

  { An image read with fcl-image: the file given on the command line, or a
    picture drawn in memory when there is none }
  Picture := TFPMemoryImage.Create(1, 1);
  try
    if APictureFile <> '' then
      Picture.LoadFromFile(APictureFile)
    else
    begin
      Picture.SetSize(240, 150);
      for y := 0 to Picture.Height - 1 do
        for x := 0 to Picture.Width - 1 do
          if Sqr(x - 185) + Sqr(y - 40) <= Sqr(22) then
            Picture.Colors[x, y] := FPColor($FFFF, $DDDD, $2222)          // sun
          else if y > 90 + Abs((x mod 120) - 60) - 30 then
            Picture.Colors[x, y] := FPColor($2222, $7777 + y * 64, $3333) // hills
          else
            Picture.Colors[x, y] := FPColor($7777 + y * 160, $BBBB + y * 80, $FFFF); // sky
    end;
    ImageToBuffer(Picture, FromImage);
    { keep the proportions inside a 400 x 250 box }
    w := 400;
    h := w * Picture.Height / Picture.Width;
    if h > 250 then
    begin
      h := 250;
      w := h * Picture.Width / Picture.Height;
    end;
    top := top - 40 - h;
    Creator.DrawImageBGRA(Page, FromImage[0], Picture.Width, Picture.Height, 50, top, w, h);
    DrawCaption(Page, Format('TFPMemoryImage, %d x %d pixels, proportions preserved',
      [Picture.Width, Picture.Height]), 50, top - 14);
  finally
    Picture.Free;
  end;
end;

procedure PageLandscape;
const
  MONTHS: array[0..5] of String = ('January', 'February', 'March', 'April', 'May', 'June');
  SALES: array[0..5] of Integer = (120, 145, 98, 170, 190, 160);
  RETURNS: array[0..5] of Integer = (8, 11, 6, 14, 9, 12);
  ROW_H = 24;
  CHART_H = 250;
var
  Page: TPdfPage;
  i: Integer;
  top, y, x, base, barH: Double;
begin
  { Landscape is simply a page whose width is larger than its height }
  Page := Creator.AddPage(PDF_PAGE_A4_HEIGHT, PDF_PAGE_A4_WIDTH);
  top := DrawHeader(Page, 'A4 landscape: table and chart',
    'A landscape page is obtained by swapping the two A4 dimensions in AddPage. The extra width suits tables, ' +
    'charts and timelines. Here the table and the bar chart are built only with DrawRect and DrawText: ' +
    'numbers are right aligned and the bar heights are proportional to the values.');

  { Table }
  y := top - 25;
  Creator.DrawRect(Page, MARGIN, y - 7, 300, ROW_H, cTitle);
  Creator.DrawText(Page, Bold, 'Month', MARGIN + 8, y, 11, clWhite);
  DrawAligned(Page, Bold, 'Sales', MARGIN + 200, y, 11, taRight, clWhite);
  DrawAligned(Page, Bold, 'Returns', MARGIN + 292, y, 11, taRight, clWhite);
  for i := 0 to High(MONTHS) do
  begin
    y := y - ROW_H;
    if Odd(i) then
      Creator.DrawRect(Page, MARGIN, y - 7, 300, ROW_H, cLight);
    Creator.DrawText(Page, Regular, MONTHS[i], MARGIN + 8, y, 11, cText);
    DrawAligned(Page, Regular, IntToStr(SALES[i]), MARGIN + 200, y, 11, taRight, cText);
    DrawAligned(Page, Regular, IntToStr(RETURNS[i]), MARGIN + 292, y, 11, taRight, cText);
  end;
  Creator.DrawRect(Page, MARGIN, y - 8, 300, 1.5, cTitle);

  { Bar chart, scale 0..200 }
  base := 80;
  Creator.DrawText(Page, Bold, 'Sales per month', 420, base + CHART_H + 20, 12, cTitle);
  for i := 0 to 4 do
  begin
    y := base + i * CHART_H / 4;
    Creator.DrawRect(Page, 420, y, 370, 0.5, clSilver);
    DrawAligned(Page, Regular, IntToStr(i * 50), 414, y - 3, 9, taRight, cMuted);
  end;
  for i := 0 to High(MONTHS) do
  begin
    x := 432 + i * 60;
    barH := SALES[i] * CHART_H / 200;
    Creator.DrawRect(Page, x, base, 38, barH, cAccent);
    DrawAligned(Page, Regular, IntToStr(SALES[i]), x + 19, base + barH + 4, 9, taCenter, cText);
    DrawAligned(Page, Regular, Copy(MONTHS[i], 1, 3), x + 19, base - 14, 10, taCenter, cText);
  end;
end;

procedure PageSizes;
const
  NAMES: array[0..5] of String = ('A3', 'A4', 'A5', 'A6', 'US Letter', 'US Legal');
  W: array[0..5] of Double = (841.89, 595.28, 419.53, 297.64, 612, 612);
  H: array[0..5] of Double = (1190.55, 841.89, 595.28, 419.53, 792, 1008);
  SCALE = 0.11;
var
  Page: TPdfPage;
  i: Integer;
  y, x: Double;
begin
  Page := Creator.AddPage(PDF_PAGE_LETTER_WIDTH, PDF_PAGE_LETTER_HEIGHT);
  y := DrawHeader(Page, 'Page sizes (this page is US Letter)',
    'Every page of a document can have its own size and orientation. The unit offers the constants ' +
    'PDF_PAGE_A4_WIDTH, PDF_PAGE_A4_HEIGHT, PDF_PAGE_LETTER_WIDTH and PDF_PAGE_LETTER_HEIGHT; any other ' +
    'format is obtained by passing its dimensions in points (millimetres x 72 / 25.4).');
  for i := 0 to High(NAMES) do
  begin
    x := 60 + (i mod 3) * 180;
    if i < 3 then
      DrawCaption(Page, Format('%s  %.0f x %.0f pt', [NAMES[i], W[i], H[i]]), x, y - 170)
    else
      DrawCaption(Page, Format('%s  %.0f x %.0f pt', [NAMES[i], W[i], H[i]]), x, y - 330);
    if i < 3 then
      Creator.DrawRect(Page, x, y - 155, W[i] * SCALE, H[i] * SCALE, cLight, cTitle)
    else
      Creator.DrawRect(Page, x, y - 315, W[i] * SCALE, H[i] * SCALE, cLight, cTitle);
  end;
end;

{ A custom format: 90 x 60 mm, landscape }
procedure PageBadge;
var
  Page: TPdfPage;
  w, h: Double;
begin
  w := 90 * 72 / 25.4;
  h := 60 * 72 / 25.4;
  Page := Creator.AddPage(w, h);
  Creator.DrawRect(Page, 0, h - 45, w, 45, cTitle);
  DrawAligned(Page, Bold, 'CUSTOM SIZE', w / 2, h - 29, 16, taCenter, clWhite);
  DrawAligned(Page, Bold, 'John Doe', w / 2, 78, 18, taCenter, cText);
  DrawAligned(Page, Regular, 'A 90 x 60 mm page, for badges,', w / 2, 52, 9, taCenter, cMuted);
  DrawAligned(Page, Regular, 'labels and tickets', w / 2, 40, 9, taCenter, cMuted);
  Creator.DrawRect(Page, 6, 6, w - 12, h - 12, clNone, cAccent, 1.5);
end;

{ Footer on every page, written when the total number of pages is known. It
  shows that pages can still be edited after others have been added. }
procedure DrawPageNumbers;
var
  i: Integer;
  Page: TPdfPage;
begin
  for i := 0 to Creator.PageCount - 1 do
  begin
    Page := Creator.Document.Pages[i];
    DrawAligned(Page, Regular, Format('Page %d of %d', [i + 1, Creator.PageCount]),
      Page.Width / 2, 18, 8, taCenter, cMuted);
  end;
end;

{ Reopens the PDF from memory with TPdfDocument, as a check of the result. }
procedure Verify(AStream: TMemoryStream; ALog: TLogEvent);
var
  Doc: TPdfDocument;
begin
  AStream.Position := 0;
  if not Assigned(ALog) then
    exit;
  Doc := TPdfDocument.Create;
  try
    Doc.LoadFromStream(AStream);
    ALog(Format('Document: %d pages, %d bytes, PDF version %d', [Doc.PageCount, AStream.Size, Doc.FileVersion]));
  finally
    Doc.Free; // before the stream, which the document reads from
  end;
end;

procedure CreateDemoPdf(const AFontFile, APictureFile: String; ADest: TMemoryStream; ALog: TLogEvent);
var
  BoldFile: String;
  start: Double;
begin
  cTitle := RGBToColor(20, 50, 120);
  cText := RGBToColor(30, 30, 30);
  cMuted := RGBToColor(110, 110, 110);
  cAccent := RGBToColor(70, 130, 180);
  cLight := RGBToColor(235, 240, 247);

  start := NowMs;
  Creator := TPdfCreator.Create;
  try
    Regular := Creator.LoadFont(AFontFile);
    BoldFile := FindBoldFont;
    if BoldFile <> '' then
      Bold := LoadFontViaStream(BoldFile)
    else
      Bold := Regular;
    LogStep(ALog, 'New document and fonts', start);

    PageIntroduction;
    LogPage(ALog, 'introduction', start);
    PageText;
    LogPage(ALog, 'text', start);
    PageRectangles;
    LogPage(ALog, 'rectangles', start);
    PageImages(APictureFile);
    LogPage(ALog, 'images', start);
    PageLandscape;
    LogPage(ALog, 'table and chart', start);
    PageSizes;
    LogPage(ALog, 'page sizes', start);
    PageBadge;
    LogPage(ALog, 'badge', start);
    DrawPageNumbers;
    LogStep(ALog, 'Page numbers', start);

    Creator.Document.SetLanguage('en-US');

    Creator.SaveToStream(ADest); // also generates the content of every page
    LogStep(ALog, 'Content generation and save to memory', start);
  finally
    Creator.Free;
  end;
  Verify(ADest, ALog);
end;

end.
