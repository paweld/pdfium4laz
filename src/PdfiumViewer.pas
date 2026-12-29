unit PdfiumViewer;

{$mode objfpc}{$H+}{$inline on}
{$modeswitch advancedrecords}

interface

uses
  Classes, SysUtils, Types, LCLType, LCLIntf, Controls, Forms, Graphics, Clipbrd, SyncObjs, ExtCtrls,
  IntfGraphics, LResources, fgl,
  PdfiumLib, PdfiumCore, PdfiumText, PdfiumLinks, PdfiumBookmarks, PdfiumRender;

const
  MAX_PIXEL_DIMENSION = 8000;
  DEFAULT_DPI = 96;
  DOUBLE_CLICK_MS = 400;
  SELECT_REDRAW_MS = 40;   // throttles selection-highlight repaints while dragging (software per-pixel blend is CPU-heavy)
  SELECT_HITTEST_MS = 16;  // throttles hit-testing while dragging (each test can block on the document's Lock during a render)
  DEFAULT_SELECTION_COLOR = clHighlight;
  DEFAULT_SELECTION_ALPHA = 110; // 0..255 (0 = invisible, 255 = opaque)
  SELECTION_SIDE_MARGIN_PX = 2;  // left/right/bottom only - top already sits at the ascender
  DEFAULT_PAGE_GAP = 8;

type
  TPdfLinkClickEvent = procedure(Sender: TObject; const ALink: TPdfLink) of object;
  TPdfRenderErrorEvent = procedure(Sender: TObject; const AMessage: String) of object;
  TPdfCustomPaintEvent = procedure(Sender: TObject; ACanvas: TCanvas) of object;

  TPdfRenderReadyEvent = procedure(ABitmap: TBitmap; APageIndex: Integer; AZoom: Double; APixelW, APixelH: Integer; const AScheme: TPdfColorScheme) of object;

  TPdfRenderJob = record
    PageIndex: Integer;
    Width: Integer;
    Height: Integer;
    Zoom: Double;
    Scheme: TPdfColorScheme;
    class operator = (const A, B: TPdfRenderJob): Boolean;
  end;

  TPdfRenderJobList = specialize TFPGList<TPdfRenderJob>;

  { Jobs run in list order. Every RequestRender/RequestRenders call replaces
    all jobs not yet started; a job already rendering is never interrupted
    and is not queued again. }
  TPdfRenderWorker = class(TThread)
  private
    FDocHandle: FPDF_DOCUMENT;
    { Borrowed from the owning TPdfDocument.Lock - not owned/freed here. }
    FPdfLock: TCriticalSection;
    FLock: TCriticalSection;
    FEvent: TSimpleEvent;
    FJobs: TPdfRenderJobList;
    FCurrentJob: TPdfRenderJob;
    FHasCurrentJob: Boolean;
    FGeneration: Integer;
    FOnReady: TPdfRenderReadyEvent;
    FConvertSource: FPDF_BITMAP;
    FConvertResult: TBitmap;
    FCompositeBmp: TBitmap;
    FCompositeDestRect: TRect;
    FCompositeSrcBitmap: FPDF_BITMAP;
    FCompositeMatrix: FS_MATRIX;
    FCompositePageWidth, FCompositePageHeight: Double;
    FCompositeJobW, FCompositeJobH: Integer;
    FCompositeInvert: Boolean;
    procedure DoConvertBitmap;
    procedure DoCompositeCurrentImage;
    procedure RenderJob(const AJob: TPdfRenderJob; AGeneration: Integer);
  protected
    procedure Execute; override;
  public
    constructor Create(ADocHandle: FPDF_DOCUMENT; APdfLock: TCriticalSection; AOnReady: TPdfRenderReadyEvent);
    destructor Destroy; override;
    procedure RequestRender(APageIndex, AWidth, AHeight: Integer; AZoom: Double; const AScheme: TPdfColorScheme);
    procedure RequestRenders(const AJobs: array of TPdfRenderJob);
    // Results of jobs started before this call are dropped (main thread only).
    procedure DiscardRenders;
  end;

  { Tallest ascent/descent for a given font size anywhere on the page - gives
    every line of that size the same highlight height regardless of which
    letters it happens to contain (see TPdfTextPage.GetCharBaselineY). }
  TPdfLineMetric = record
    FontSizeKey: Integer; // Round(FontSize * 100), to key on exactly without float noise
    MaxAscent: Double;
    MaxDescent: Double;
  end;

  // CharIndex = MaxInt stands for the end of the page.
  TPdfTextPos = record
    PageIndex: Integer;
    CharIndex: Integer;
  end;

  TPdfTextPageItem = class
  private
    FPageIndex: Integer;
    FPage: TPdfPage;
    FTextPage: TPdfTextPage;
    FCharCount: Integer;
    FLineMetrics: array of TPdfLineMetric;
    procedure BuildLineMetrics;
    function LineMetricFor(AFontSize: Double; out AAscent, ADescent: Double): Boolean;
  public
    destructor Destroy; override;
  end;

  TPdfTextPageItemList = specialize TFPGObjectList<TPdfTextPageItem>;
  TPdfPageTextMap = specialize TFPGMap<Integer, String>;

  TPdfZoomMode = (zmManual, zmFitWidth, zmFitHeight, zmFitPage);
  TPdfViewMode = (vmSinglePage, vmContinuous);

  TPdfIntegerList = specialize TFPGList<Integer>;
  TPdfDoubleList = specialize TFPGList<Double>;

  // Pixel geometry of the continuous view: pages stacked top to bottom, centered on the widest one.
  TPdfContinuousGeometry = class
  private
    FPageWidthsPt: TPdfDoubleList;
    FPageHeightsPt: TPdfDoubleList;
    FLefts: TPdfIntegerList;
    FTops: TPdfIntegerList;
    FWidths: TPdfIntegerList;
    FHeights: TPdfIntegerList;
    FContentWidth: Integer;
    FContentHeight: Integer;
    function IndexAtOrAbove(AY: Integer): Integer;
  public
    constructor Create;
    destructor Destroy; override;
    procedure ClearPageSizes;
    procedure AddPageSize(AWidth, AHeight: Double);
    procedure Build(AScale: Double; AGap: Integer);
    function PageCount: Integer;
    function PageWidthPt(APageIndex: Integer): Double;
    function PageHeightPt(APageIndex: Integer): Double;
    function MaxPageWidthPt: Double;
    function MaxPageHeightPt: Double;
    function TotalPageHeightPt: Double;
    function PageRect(APageIndex: Integer): TRect;
    // -1 when the point is in a gap or outside every page.
    function PageAt(AX, AY: Integer): Integer;
    // The page at AY, or the one just above when AY falls into a gap.
    function PageNearY(AY: Integer): Integer;
    function VisibleRange(ATop, AHeight: Integer; out AFirst, ALast: Integer): Boolean;
    function MostVisiblePage(ATop, AHeight: Integer): Integer;
    // Native scrollbar range for AExtent pixels; AScale maps scrollbar positions back to pixels.
    // AMaxRange 0: the default limit.
    class function ScrollRange(AExtent, AViewportExtent: Integer; out AScale: Double; AMaxRange: Integer = 0): Integer;
    property ContentWidth: Integer read FContentWidth;
    property ContentHeight: Integer read FContentHeight;
  end;

  TPdfViewer = class;

  // Page placement, page bitmaps and scrolling for one view mode of TPdfViewer.
  TPdfViewLayout = class
  protected
    FViewer: TPdfViewer;
  public
    constructor Create(AViewer: TPdfViewer);
    procedure Activate; virtual;
    procedure Deactivate; virtual;
    procedure Clear; virtual; abstract;
    procedure UpdateLayout; virtual; abstract;
    function Paint(ACanvas: TCanvas): Boolean; virtual; abstract;
    procedure PageIndexChanged; virtual; abstract;
    procedure PageReselected; virtual;
    procedure KeyDown(var AKey: Word; AShift: TShiftState); virtual;
    procedure ScrollToPageY(APageIndex, APixelY: Integer); virtual; abstract;
    // Called from TPdfViewer.ScrollBy after the widgetset has scrolled.
    procedure HandleScroll; virtual;
    // -1 when no page is under the point (paint box coordinates).
    function PageAtPoint(AX, AY: Integer): Integer; virtual; abstract;
    function PageOrigin(APageIndex: Integer): TPoint; virtual; abstract;
    // Screen pixels per PDF point of a page as laid out.
    function PageScale(APageIndex: Integer): Double; virtual;
    function FitZoom(AMode: TPdfZoomMode; out AZoom: Double): Boolean; virtual; abstract;
    function SelectionSourceBitmap(APageIndex: Integer): TBitmap; virtual; abstract;
    procedure RenderReady(ABitmap: TBitmap; APageIndex: Integer; AZoom: Double; APixelW, APixelH: Integer;
      const AScheme: TPdfColorScheme); virtual; abstract;
    procedure InvalidateRenders; virtual; abstract;
    function VisiblePages(out AFirst, ALast: Integer): Boolean; virtual;
    // Page at or above AY (paint box coordinates); APosition: -1 above it, 0 within its height, 1 below it.
    function PageNearY(AY: Integer; out APosition: Integer): Integer; virtual;
    procedure ScrollContentBy(ADX, ADY: Integer); virtual;
    // True when the wheel was handled here instead of by the widgetset.
    function MouseWheel(AWheelDelta: Integer): Boolean; virtual;
  end;

  TPdfViewer = class(TScrollBox)
  private
    FDocument: TPdfDocument;
    FPageIndex: Integer;
    FZoom: Double;
    FZoomMin: Double;
    FZoomMax: Double;
    FZoomMode: TPdfZoomMode;
    FResizing: Boolean;
    FPageBorderColor: TColor;
    FPageShadowColor: TColor;
    FBackgroundColor: TColor;
    FSelectionColor: TColor;
    FSelectionAlpha: Byte;
    FAllowTextSelection: Boolean;
    FCenterHorizontally: Boolean;
    FCenterVertically: Boolean;
    FPageGap: Integer;
    FViewMode: TPdfViewMode;
    FOnPageChanged: TNotifyEvent;
    FOnZoomChanged: TNotifyEvent;
    FOnTextSelected: TNotifyEvent;
    FOnLinkClick: TPdfLinkClickEvent;
    FOnLinkEnter: TPdfLinkClickEvent;
    FOnLinkLeave: TPdfLinkClickEvent;
    FOnRenderError: TPdfRenderErrorEvent;
    FOnAfterPaint: TPdfCustomPaintEvent;

    FColorScheme: TPdfColorScheme;

    FPaintBox: TPaintBox;
    FWorker: TPdfRenderWorker;
    FLayout: TPdfViewLayout;

    FLinkPage: TPdfPage;
    FLinkList: TPdfLinkList;
    FLinkListPageIndex: Integer;
    FHoveredLinkIndex: Integer;
    FWSScrollX, FWSScrollY: Integer;

    FTextPages: TPdfTextPageItemList;
    FPageTexts: TPdfPageTextMap;
    FSelAnchor: TPdfTextPos;
    FSelFocus: TPdfTextPos;
    FSelecting: Boolean;
    FAutoScrollTimer: TTimer;
    FLastMouse: TPoint;
    FLastRedraw: QWord;
    FLastHitTest: QWord;
    FLastClickTime: QWord;
    FLastClickCount: Integer;

    procedure SetDocument(AValue: TPdfDocument);
    procedure SetPageIndex(AValue: Integer);
    procedure SetZoom(AValue: Double);
    procedure SetCenterHorizontally(AValue: Boolean);
    procedure SetCenterVertically(AValue: Boolean);
    procedure SetViewMode(AValue: TPdfViewMode);
    procedure SetPageGap(AValue: Integer);
    procedure ApplyViewMode;
    procedure SyncWSScroll;
    procedure ApplyZoomMode;
    procedure SetBackgroundColor(AValue: TColor);
    procedure SetPageBorderColor(AValue: TColor);
    procedure SetPageShadowColor(AValue: TColor);
    procedure SetSelectionColor(AValue: TColor);
    procedure SetSelectionAlpha(AValue: Byte);
    procedure SetUseColorScheme(AValue: Boolean);
    procedure SetSchemePathFillColor(AValue: TColor);
    procedure SetSchemePathStrokeColor(AValue: TColor);
    procedure SetSchemeTextFillColor(AValue: TColor);
    procedure SetSchemeTextStrokeColor(AValue: TColor);
    procedure SetSchemeBackgroundColor(AValue: TColor);
    procedure SetInvertImageColors(AValue: Boolean);
    function GetSelectedText: String;
    function CurrentPixelSize(out APixelW, APixelH: Integer): Boolean;
    procedure HandleRenderReady(ABitmap: TBitmap; APageIndex: Integer; AZoom: Double; APixelW, APixelH: Integer; const AScheme: TPdfColorScheme);
    function FindTextPage(APageIndex: Integer): TPdfTextPageItem;
    function EnsureTextPage(APageIndex: Integer): TPdfTextPageItem;
    procedure TrimTextPages;
    function PageText(APageIndex: Integer): String;
    function EnsureLinks(APageIndex: Integer): TPdfLinkList;
    function LinkIndexAtPoint(APageIndex: Integer; APdfX, APdfY: Double): Integer;
    function HasSelection: Boolean;
    procedure OrderedSelection(out AStart, AEnd: TPdfTextPos);
    function SelectionRangeOnPage(APageIndex, ACharCount: Integer; out AStart, ACount: Integer): Boolean;
    procedure SelectWordOrLine(AItem: TPdfTextPageItem; ACharIndex: Integer; ALine: Boolean);
    procedure ExtendSelectionTo(AX, AY: Integer; AForce: Boolean);
    procedure AutoScrollTimerTick(Sender: TObject);
    function DeviceToPagePoint(APageIndex, AX, AY: Integer; out APdfX, APdfY: Double): Boolean;
    function DPIScale: Double;
    procedure DrawPageSelection(AItem: TPdfTextPageItem; ASource: TBitmap; AStart, ACount: Integer);
    procedure DrawSelectionHighlight;
    procedure PaintBoxPaint(Sender: TObject);
    procedure PaintBoxMouseDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
    procedure PaintBoxMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Integer);
    procedure PaintBoxMouseUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
    procedure PaintBoxMouseLeave(Sender: TObject);
  protected
    procedure CreateWnd; override;
    procedure KeyDown(var Key: Word; Shift: TShiftState); override;
    function DoMouseWheel(Shift: TShiftState; WheelDelta: Integer; MousePos: TPoint): Boolean; override;
    procedure Resize; override;
    procedure Loaded; override;
    procedure SetCursor(Value: TCursor); override;
    { Hidden - setting the inherited Color directly would desync it from FBackgroundColor. }
    property Color;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    procedure ScrollBy(DeltaX, DeltaY: Integer); override;

    procedure ZoomToFitWidth;
    procedure ZoomToFitHeight;
    procedure ZoomToFitPage;
    procedure ZoomToActualSize;
    procedure ZoomIn(AStep: Double = 0.25);
    procedure ZoomOut(AStep: Double = 0.25);

    procedure GotoPage(AIndex: Integer);
    procedure GotoBookmark(ABookmark: TPdfBookmark);

    { Call after changing TPdfPage/TPdfDocument content from outside the
      viewer (SetRotation, MovePages, ...) - it has no way to notice such a
      change on its own. Does not touch TPdfThumbnailPanel. }
    procedure RefreshPage;

    procedure CopySelectionToClipboard;
    procedure SelectAll;
    procedure ClearSelection;

    { Indices are in TPdfTextPage's own character space, not a Pascal
      string's - never derive these via Pos on ExtractAllText. }
    procedure SelectTextRange(AStartIndex, ACount: Integer);

    function PageRectToClient(const APdfRect: TRectF): TRect; overload;
    function PageRectToClient(APageIndex: Integer; const APdfRect: TRectF): TRect; overload;
  public
    property ZoomMode: TPdfZoomMode read FZoomMode;
  published
    property Document: TPdfDocument read FDocument write SetDocument;
    property PageIndex: Integer read FPageIndex write SetPageIndex default 0;
    property Zoom: Double read FZoom write SetZoom;
    property ZoomMin: Double read FZoomMin write FZoomMin;
    property ZoomMax: Double read FZoomMax write FZoomMax;
    property PageBorderColor: TColor read FPageBorderColor write SetPageBorderColor default clGray;
    property PageShadowColor: TColor read FPageShadowColor write SetPageShadowColor default clDkGray;
    property BackgroundColor: TColor read FBackgroundColor write SetBackgroundColor default $00B2B2B2;
    property SelectionColor: TColor read FSelectionColor write SetSelectionColor default DEFAULT_SELECTION_COLOR;
    property SelectionAlpha: Byte read FSelectionAlpha write SetSelectionAlpha default DEFAULT_SELECTION_ALPHA;
    property AllowTextSelection: Boolean read FAllowTextSelection write FAllowTextSelection default True;
    { Text selection, link hit-testing and click/hover events are entirely
      unaffected - they work against the page's real PDF content, never the
      rendered bitmap's colors. }
    property UseColorScheme: Boolean read FColorScheme.Enabled write SetUseColorScheme default False;
    property SchemePathFillColor: TColor read FColorScheme.PathFillColor write SetSchemePathFillColor default clSilver;
    property SchemePathStrokeColor: TColor read FColorScheme.PathStrokeColor write SetSchemePathStrokeColor default clSilver;
    property SchemeTextFillColor: TColor read FColorScheme.TextFillColor write SetSchemeTextFillColor default clWhite;
    property SchemeTextStrokeColor: TColor read FColorScheme.TextStrokeColor write SetSchemeTextStrokeColor default clWhite;
    property SchemeBackgroundColor: TColor read FColorScheme.BackgroundColor write SetSchemeBackgroundColor default $00202020;
    { Independent of UseColorScheme. Extraction (PdfiumImages.pas) always
      returns unmodified pixels regardless of this property.

      EXPERIMENTAL: an object drawn ON TOP of an image in the original
      document (e.g. a decorative border) gets silently painted over, since
      this repaints the image's own placement area with no awareness of
      anything else drawn in the same spot. }
    property InvertImageColors: Boolean read FColorScheme.InvertImages write SetInvertImageColors default False;
    property CenterHorizontally: Boolean read FCenterHorizontally write SetCenterHorizontally default False;
    property CenterVertically: Boolean read FCenterVertically write SetCenterVertically default False;
    { Switching keeps the document, PageIndex, Zoom and ZoomMode (no refit, no
      OnZoomChanged) and scrolls to the top of the current page; the selection
      and rendered pages are dropped. }
    property ViewMode: TPdfViewMode read FViewMode write SetViewMode default vmSinglePage;
    // Space around and between pages in vmContinuous, in screen pixels.
    property PageGap: Integer read FPageGap write SetPageGap default DEFAULT_PAGE_GAP;
    property SelectedText: String read GetSelectedText;
    property OnPageChanged: TNotifyEvent read FOnPageChanged write FOnPageChanged;
    property OnZoomChanged: TNotifyEvent read FOnZoomChanged write FOnZoomChanged;
    property OnTextSelected: TNotifyEvent read FOnTextSelected write FOnTextSelected;
    property OnLinkClick: TPdfLinkClickEvent read FOnLinkClick write FOnLinkClick;
    property OnLinkEnter: TPdfLinkClickEvent read FOnLinkEnter write FOnLinkEnter;
    property OnLinkLeave: TPdfLinkClickEvent read FOnLinkLeave write FOnLinkLeave;
    property OnRenderError: TPdfRenderErrorEvent read FOnRenderError write FOnRenderError;
    property OnAfterPaint: TPdfCustomPaintEvent read FOnAfterPaint write FOnAfterPaint;
    property Align;
    property Anchors;
    property BorderSpacing;
    property TabOrder;
    property TabStop;
    property Visible;
    property Enabled;
  end;

procedure Register;

implementation

uses
  Math, InterfaceBase, LCLPlatformDef;

type
  TRenderReadyNotifier = class
  private
    FWorker: TPdfRenderWorker;
    FGeneration: Integer;
    FBitmap: TBitmap;
    FPageIndex: Integer;
    FZoom: Double;
    FPixelW, FPixelH: Integer;
    FScheme: TPdfColorScheme;
  public
    constructor Create(AWorker: TPdfRenderWorker; AGeneration: Integer; ABitmap: TBitmap; APageIndex: Integer; AZoom: Double;
      APixelW, APixelH: Integer; const AScheme: TPdfColorScheme);
    procedure Notify;
  end;

  TPdfSinglePageLayout = class(TPdfViewLayout)
  private
    FCachedBitmap: TBitmap;
    FCachedPageIndex: Integer;
    FCachedZoom: Double;
    FCachedPixelW, FCachedPixelH: Integer;
    FCachedScheme: TPdfColorScheme;
    procedure RequestRenderIfNeeded;
  public
    constructor Create(AViewer: TPdfViewer);
    destructor Destroy; override;
    procedure Clear; override;
    procedure UpdateLayout; override;
    function Paint(ACanvas: TCanvas): Boolean; override;
    procedure PageIndexChanged; override;
    procedure ScrollToPageY(APageIndex, APixelY: Integer); override;
    function PageAtPoint(AX, AY: Integer): Integer; override;
    function PageOrigin(APageIndex: Integer): TPoint; override;
    function PageScale(APageIndex: Integer): Double; override;
    function FitZoom(AMode: TPdfZoomMode; out AZoom: Double): Boolean; override;
    function SelectionSourceBitmap(APageIndex: Integer): TBitmap; override;
    procedure RenderReady(ABitmap: TBitmap; APageIndex: Integer; AZoom: Double; APixelW, APixelH: Integer;
      const AScheme: TPdfColorScheme); override;
    procedure InvalidateRenders; override;
  end;

  TPdfPageBitmapItem = class
  private
    FPageIndex: Integer;
    FBitmap: TBitmap;
    FZoom: Double;
    FPixelW, FPixelH: Integer;
    FScheme: TPdfColorScheme;
    FValid: Boolean;
    FLastUsed: QWord;
  public
    destructor Destroy; override;
  end;

  TPdfPageBitmapList = specialize TFPGObjectList<TPdfPageBitmapItem>;

  TPdfContinuousLayout = class(TPdfViewLayout)
  private
    FGeometry: TPdfContinuousGeometry;
    FSizesLoaded: Boolean;
    FBitmaps: TPdfPageBitmapList;
    FLastRequest: TPdfRenderJobList;
    FVScale, FHScale: Double;
    FOffsetX, FOffsetY: Integer;
    // Exact content offsets; a clamped native scrollbar position is much coarser.
    FScrollX, FScrollY: Integer;
    FLayoutViewW, FLayoutViewH: Integer;
    FPageScale: Double;
    FScrollingFromCode: Boolean;
    FSavedHTracking, FSavedVTracking: Boolean;
    FPendingWheelY: Integer;
    FWheelQueued: Boolean;
    function ScrollX: Integer;
    function ScrollY: Integer;
    procedure ClampScroll(var AX, AY: Integer);
    procedure ScrollContentTo(AX, AY: Integer);
    procedure PinPaintBox;
    procedure EnsureSizes;
    function ViewRect(APageIndex: Integer): TRect;
    procedure RenderSize(APageIndex: Integer; out AWidth, AHeight: Integer);
    function FindBitmap(APageIndex: Integer): TPdfPageBitmapItem;
    function IsCurrent(AItem: TPdfPageBitmapItem): Boolean;
    procedure RequestRenders(AFirst, ALast: Integer);
    procedure TrimCache;
    procedure UpdatePageFromScroll;
    procedure ApplyPendingWheel(AData: PtrInt);
  public
    constructor Create(AViewer: TPdfViewer);
    destructor Destroy; override;
    procedure Activate; override;
    procedure Deactivate; override;
    procedure Clear; override;
    procedure UpdateLayout; override;
    function Paint(ACanvas: TCanvas): Boolean; override;
    procedure PageIndexChanged; override;
    procedure PageReselected; override;
    procedure KeyDown(var AKey: Word; AShift: TShiftState); override;
    procedure ScrollToPageY(APageIndex, APixelY: Integer); override;
    procedure HandleScroll; override;
    function PageAtPoint(AX, AY: Integer): Integer; override;
    function PageOrigin(APageIndex: Integer): TPoint; override;
    function PageScale(APageIndex: Integer): Double; override;
    function FitZoom(AMode: TPdfZoomMode; out AZoom: Double): Boolean; override;
    function SelectionSourceBitmap(APageIndex: Integer): TBitmap; override;
    procedure RenderReady(ABitmap: TBitmap; APageIndex: Integer; AZoom: Double; APixelW, APixelH: Integer;
      const AScheme: TPdfColorScheme); override;
    procedure InvalidateRenders; override;
    function VisiblePages(out AFirst, ALast: Integer): Boolean; override;
    function PageNearY(AY: Integer; out APosition: Integer): Integer; override;
    procedure ScrollContentBy(ADX, ADY: Integer); override;
    function MouseWheel(AWheelDelta: Integer): Boolean; override;
  end;

  TPaintBoxAccess = class(TPaintBox);

const
  // Windows' native scrollbar misbehaves far above this Range (see TPdfThumbnailPanel).
  MAX_NATIVE_SCROLL_RANGE = 32000;
  CONTINUOUS_CACHE_LIMIT_BYTES = 128 * 1024 * 1024;
  KEY_SCROLL_STEP = 40;
  AUTO_SCROLL_MS = 30;
  // gtk2 scrolls a GtkLayout as tall as the Range; at 32000 every step is slow on a real display.
  GTK2_MAX_SCROLL_RANGE = 4000;

function IsGtk2: Boolean;
begin
  Result := WidgetSet.LCLPlatform = lpGtk2;
end;

// qt and gtk2 add up the ScrollBy deltas themselves; LCL can change Position there without calling ScrollBy.
function WidgetsetSumsScrollBy: Boolean;
var
  name: String;
begin
  name := LCLPlatformDisplayNames[WidgetSet.LCLPlatform];
  Result := (name = 'gtk2') or (name = 'qt') or (name = 'qt5') or (name = 'qt6');
end;

function NativeScrollRange: Integer;
begin
  if IsGtk2 then
    Result := GTK2_MAX_SCROLL_RANGE
  else
    Result := MAX_NATIVE_SCROLL_RANGE;
end;

function TextPos(APageIndex, ACharIndex: Integer): TPdfTextPos;
begin
  Result.PageIndex := APageIndex;
  Result.CharIndex := ACharIndex;
end;

// Full text of a page without keeping the page loaded (TPdfDocument.Pages keeps every page it loads).
function LoadPageText(ADocument: TPdfDocument; APageIndex: Integer): String;
var
  page: FPDF_PAGE;
  textPage: FPDF_TEXTPAGE;
  count: Integer;
  buffer: array of WideChar;
begin
  Result := '';
  ADocument.Lock.Enter;
  try
    page := FPDF_LoadPage(ADocument.Handle, APageIndex);
    if page = nil then
      raise EPdfiumError.Create(Format('Could not load page %d of "%s"', [APageIndex, ADocument.FileName]));
    try
      textPage := FPDFText_LoadPage(page);
      if textPage = nil then
        raise EPdfiumError.Create(Format('Could not load the text of page %d of "%s"', [APageIndex, ADocument.FileName]));
      try
        count := FPDFText_CountChars(textPage);
        if count <= 0 then
          exit;
        SetLength(buffer, count + 1);
        FPDFText_GetText(textPage, 0, count, @buffer[0]);
        Result := PWideChar(@buffer[0]);
      finally
        FPDFText_ClosePage(textPage);
      end;
    finally
      FPDF_ClosePage(page);
    end;
  finally
    ADocument.Lock.Leave;
  end;
end;

// Lowers AScale so that neither side exceeds MAX_PIXEL_DIMENSION, keeping the aspect ratio.
function FitRenderScale(AWidth, AHeight, AScale: Double): Double;
begin
  Result := AScale;
  if AWidth * Result > MAX_PIXEL_DIMENSION then
    Result := MAX_PIXEL_DIMENSION / AWidth;
  if AHeight * Result > MAX_PIXEL_DIMENSION then
    Result := MAX_PIXEL_DIMENSION / AHeight;
end;

constructor TRenderReadyNotifier.Create(AWorker: TPdfRenderWorker; AGeneration: Integer; ABitmap: TBitmap; APageIndex: Integer; AZoom: Double;
  APixelW, APixelH: Integer; const AScheme: TPdfColorScheme);
begin
  inherited Create;
  FWorker := AWorker;
  FGeneration := AGeneration;
  FBitmap := ABitmap;
  FPageIndex := APageIndex;
  FZoom := AZoom;
  FPixelW := APixelW;
  FPixelH := APixelH;
  FScheme := AScheme;
end;

procedure TRenderReadyNotifier.Notify;
begin
  if Assigned(FWorker.FOnReady) and (FGeneration = FWorker.FGeneration) then
    FWorker.FOnReady(FBitmap, FPageIndex, FZoom, FPixelW, FPixelH, FScheme)
  else
    FBitmap.Free;
  Free;
end;

function ColorSchemeEquals(const A, B: TPdfColorScheme): Boolean;
begin
  if A.InvertImages <> B.InvertImages then
  begin
    Result := False;
    exit;
  end;
  Result := A.Enabled = B.Enabled;
  if not Result or not A.Enabled then
    exit;
  Result := (A.PathFillColor = B.PathFillColor) and (A.PathStrokeColor = B.PathStrokeColor) and
    (A.TextFillColor = B.TextFillColor) and (A.TextStrokeColor = B.TextStrokeColor) and
    (A.BackgroundColor = B.BackgroundColor);
end;

class operator TPdfRenderJob.= (const A, B: TPdfRenderJob): Boolean;
begin
  Result := (A.PageIndex = B.PageIndex) and (A.Width = B.Width) and (A.Height = B.Height) and
    (Abs(A.Zoom - B.Zoom) < 1e-6) and ColorSchemeEquals(A.Scheme, B.Scheme);
end;

function ColorToArgb(AColor: TColor): FPDF_DWORD;
var
  r, g, b: Byte;
begin
  AColor := ColorToRGB(AColor);
  r := AColor and $FF;
  g := (AColor shr 8) and $FF;
  b := (AColor shr 16) and $FF;
  Result := FPDF_DWORD($FF000000) or (FPDF_DWORD(r) shl 16) or (FPDF_DWORD(g) shl 8) or FPDF_DWORD(b);
end;

{ This PDFium build returns FPDF_RENDER_FAILED if pause is nil - always answer "don't pause" instead. }
function ViewerNeverPause(pThis: Pointer): FPDF_BOOL; cdecl;
begin
  Result := 0;
end;

{ TPdfRenderWorker }

constructor TPdfRenderWorker.Create(ADocHandle: FPDF_DOCUMENT; APdfLock: TCriticalSection; AOnReady: TPdfRenderReadyEvent);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FDocHandle := ADocHandle;
  FPdfLock := APdfLock;
  FOnReady := AOnReady;
  FLock := TCriticalSection.Create;
  FEvent := TSimpleEvent.Create;
  FJobs := TPdfRenderJobList.Create;
  Start;
end;

destructor TPdfRenderWorker.Destroy;
begin
  Terminate;
  FEvent.SetEvent;
  WaitFor;
  FJobs.Free;
  FEvent.Free;
  FLock.Free;
  inherited Destroy;
end;

procedure TPdfRenderWorker.RequestRender(APageIndex, AWidth, AHeight: Integer; AZoom: Double; const AScheme: TPdfColorScheme);
var
  job: TPdfRenderJob;
begin
  job.PageIndex := APageIndex;
  job.Width := AWidth;
  job.Height := AHeight;
  job.Zoom := AZoom;
  job.Scheme := AScheme;
  RequestRenders([job]);
end;

procedure TPdfRenderWorker.RequestRenders(const AJobs: array of TPdfRenderJob);
var
  i: Integer;
begin
  FLock.Enter;
  try
    FJobs.Clear;
    for i := 0 to High(AJobs) do
      if not FHasCurrentJob or not (AJobs[i] = FCurrentJob) then
        FJobs.Add(AJobs[i]);
  finally
    FLock.Leave;
  end;
  FEvent.SetEvent;
end;

procedure TPdfRenderWorker.DiscardRenders;
begin
  FLock.Enter;
  try
    Inc(FGeneration);
    FHasCurrentJob := False;
  finally
    FLock.Leave;
  end;
end;

procedure TPdfRenderWorker.DoConvertBitmap;
begin
  FPdfLock.Enter;
  try
    FConvertResult := PdfiumBitmapToTBitmap(FConvertSource);
  finally
    FPdfLock.Leave;
  end;
end;

procedure TPdfRenderWorker.DoCompositeCurrentImage;
begin
  FPdfLock.Enter;
  try
    CompositeImagePixels(FCompositeBmp, FCompositeDestRect, FCompositeSrcBitmap, FCompositeMatrix,
      FCompositePageWidth, FCompositePageHeight, FCompositeJobW, FCompositeJobH, FCompositeInvert);
  finally
    FPdfLock.Leave;
  end;
end;

procedure TPdfRenderWorker.RenderJob(const AJob: TPdfRenderJob; AGeneration: Integer);
type
  TCompositeJob = record
    DestRect: TRect;
    Matrix: FS_MATRIX;
    SrcBitmap: FPDF_BITMAP;
  end;
var
  page: FPDF_PAGE;
  fpdfBitmap: FPDF_BITMAP;
  bmp: TBitmap;
  scheme: FPDF_COLORSCHEME;
  pause: IFSDK_PAUSE;
  status: Integer;
  notifier: TRenderReadyNotifier;
  destRect: TRect;
  srcImageBitmap: FPDF_BITMAP;
  i, objCount, jobCount: Integer;
  pageObj: FPDF_PAGEOBJECT;
  pageWidth, pageHeight: Single;
  l, b, r, t: Single;
  mtx: FS_MATRIX;
  jobs: array of TCompositeJob;
  jobIndex: Integer;
  jobPage, jobW, jobH: Integer;
  jobZoom: Double;
  jobScheme: TPdfColorScheme;
begin
  jobPage := AJob.PageIndex;
  jobW := AJob.Width;
  jobH := AJob.Height;
  jobZoom := AJob.Zoom;
  jobScheme := AJob.Scheme;
  bmp := nil;
  fpdfBitmap := nil;
  SetLength(jobs, 0);
  InterlockedIncrement(PdfiumHighPriorityRequests);
  try
    FPdfLock.Enter;
    try
      page := FPDF_LoadPage(FDocHandle, jobPage);
      if page = nil then
        exit;
      try
        fpdfBitmap := FPDFBitmap_CreateEx(jobW, jobH, FPDFBitmap_BGRA, nil, 0);
        if fpdfBitmap = nil then
          exit;
        if jobScheme.Enabled then
        begin
          scheme.path_fill_color := ColorToArgb(jobScheme.PathFillColor);
          scheme.path_stroke_color := ColorToArgb(jobScheme.PathStrokeColor);
          scheme.text_fill_color := ColorToArgb(jobScheme.TextFillColor);
          scheme.text_stroke_color := ColorToArgb(jobScheme.TextStrokeColor);
          pause.version := 1;
          pause.NeedToPauseNow := @ViewerNeverPause;
          pause.user := nil;
          FPDFBitmap_FillRect(fpdfBitmap, 0, 0, jobW, jobH, ColorToArgb(jobScheme.BackgroundColor));
          status := FPDF_RenderPageBitmapWithColorScheme_Start(fpdfBitmap, page, 0, 0, jobW, jobH, 0, FPDF_ANNOT, @scheme, @pause);
          while status = FPDF_RENDER_TOBECONTINUED do
            status := FPDF_RenderPage_Continue(page, @pause);
          FPDF_RenderPage_Close(page);
        end
        else
        begin
          FPDFBitmap_FillRect(fpdfBitmap, 0, 0, jobW, jobH, $FFFFFFFF);
          FPDF_RenderPageBitmap(fpdfBitmap, page, 0, 0, jobW, jobH, 0, FPDF_ANNOT);
        end;
        if jobScheme.Enabled or jobScheme.InvertImages then
        begin
          pageWidth := FPDF_GetPageWidthF(page);
          pageHeight := FPDF_GetPageHeightF(page);
          if (pageWidth > 0) and (pageHeight > 0) then
          begin
            jobCount := 0;
            objCount := FPDFPage_CountObjects(page);
            for i := 0 to objCount - 1 do
            begin
              pageObj := FPDFPage_GetObject(page, i);
              if (FPDFPageObj_GetType(pageObj) = FPDF_PAGEOBJ_IMAGE) and (FPDFPageObj_GetBounds(pageObj, l, b, r, t) <> 0) and
                 (FPDFPageObj_GetMatrix(pageObj, mtx) <> 0) then
              begin
                destRect := Rect(
                  Round(l / pageWidth * jobW), Round((pageHeight - t) / pageHeight * jobH),
                  Round(r / pageWidth * jobW), Round((pageHeight - b) / pageHeight * jobH));
                srcImageBitmap := FPDFImageObj_GetRenderedBitmap(FDocHandle, page, pageObj);
                if srcImageBitmap <> nil then
                begin
                  SetLength(jobs, jobCount + 1);
                  jobs[jobCount].DestRect := destRect;
                  jobs[jobCount].Matrix := mtx;
                  jobs[jobCount].SrcBitmap := srcImageBitmap;
                  Inc(jobCount);
                end;
              end;
            end;
          end;
        end;
      finally
        FPDF_ClosePage(page);
      end;
    finally
      FPdfLock.Leave;
    end;
  finally
    InterlockedDecrement(PdfiumHighPriorityRequests);
  end;

  if (fpdfBitmap <> nil) and not Terminated then
  begin
    try
      FConvertSource := fpdfBitmap;
      Synchronize(@DoConvertBitmap);
      bmp := FConvertResult;
      FConvertResult := nil;
      if bmp <> nil then
      begin
        for jobIndex := 0 to High(jobs) do
        begin
          FCompositeBmp := bmp;
          FCompositeDestRect := jobs[jobIndex].DestRect;
          FCompositeSrcBitmap := jobs[jobIndex].SrcBitmap;
          FCompositeMatrix := jobs[jobIndex].Matrix;
          FCompositePageWidth := pageWidth;
          FCompositePageHeight := pageHeight;
          FCompositeJobW := jobW;
          FCompositeJobH := jobH;
          FCompositeInvert := jobScheme.InvertImages;
          Synchronize(@DoCompositeCurrentImage);
        end;
      end;
    finally
      FPdfLock.Enter;
      try
        for jobIndex := 0 to High(jobs) do
          FPDFBitmap_Destroy(jobs[jobIndex].SrcBitmap);
        FPDFBitmap_Destroy(fpdfBitmap);
      finally
        FPdfLock.Leave;
      end;
    end;
  end
  else if fpdfBitmap <> nil then
  begin
    FPdfLock.Enter;
    try
      FPDFBitmap_Destroy(fpdfBitmap);
    finally
      FPdfLock.Leave;
    end;
  end;
  if (bmp <> nil) and not Terminated then
  begin
    notifier := TRenderReadyNotifier.Create(Self, AGeneration, bmp, jobPage, jobZoom, jobW, jobH, jobScheme);
    Queue(@notifier.Notify);
  end
  else if bmp <> nil then
    bmp.Free;
end;

procedure TPdfRenderWorker.Execute;
var
  job: TPdfRenderJob;
  generation: Integer;
begin
  while not Terminated do
  begin
    FEvent.WaitFor(INFINITE);
    if Terminated then
      exit;
    FLock.Enter;
    try
      if FJobs.Count = 0 then
      begin
        FEvent.ResetEvent;
        continue;
      end;
      job := FJobs[0];
      FJobs.Delete(0);
      if FJobs.Count = 0 then
        FEvent.ResetEvent;
      FCurrentJob := job;
      FHasCurrentJob := True;
      generation := FGeneration;
    finally
      FLock.Leave;
    end;
    RenderJob(job, generation);
    FLock.Enter;
    try
      FHasCurrentJob := False;
    finally
      FLock.Leave;
    end;
  end;
end;

{ TPdfContinuousGeometry }

constructor TPdfContinuousGeometry.Create;
begin
  inherited Create;
  FPageWidthsPt := TPdfDoubleList.Create;
  FPageHeightsPt := TPdfDoubleList.Create;
  FLefts := TPdfIntegerList.Create;
  FTops := TPdfIntegerList.Create;
  FWidths := TPdfIntegerList.Create;
  FHeights := TPdfIntegerList.Create;
end;

destructor TPdfContinuousGeometry.Destroy;
begin
  FHeights.Free;
  FWidths.Free;
  FTops.Free;
  FLefts.Free;
  FPageHeightsPt.Free;
  FPageWidthsPt.Free;
  inherited Destroy;
end;

procedure TPdfContinuousGeometry.ClearPageSizes;
begin
  FPageWidthsPt.Clear;
  FPageHeightsPt.Clear;
  FLefts.Clear;
  FTops.Clear;
  FWidths.Clear;
  FHeights.Clear;
  FContentWidth := 0;
  FContentHeight := 0;
end;

procedure TPdfContinuousGeometry.AddPageSize(AWidth, AHeight: Double);
begin
  FPageWidthsPt.Add(AWidth);
  FPageHeightsPt.Add(AHeight);
end;

procedure TPdfContinuousGeometry.Build(AScale: Double; AGap: Integer);
var
  i, w, h, maxW, y: Integer;
begin
  FLefts.Clear;
  FTops.Clear;
  FWidths.Clear;
  FHeights.Clear;
  FContentWidth := 0;
  FContentHeight := 0;
  if FPageWidthsPt.Count = 0 then
    exit;
  maxW := 0;
  for i := 0 to FPageWidthsPt.Count - 1 do
  begin
    w := Round(FPageWidthsPt[i] * AScale);
    h := Round(FPageHeightsPt[i] * AScale);
    if w < 1 then
      w := 1;
    if h < 1 then
      h := 1;
    FWidths.Add(w);
    FHeights.Add(h);
    if w > maxW then
      maxW := w;
  end;
  FContentWidth := maxW + 2 * AGap;
  y := AGap;
  for i := 0 to FWidths.Count - 1 do
  begin
    FLefts.Add((FContentWidth - FWidths[i]) div 2);
    FTops.Add(y);
    y := y + FHeights[i] + AGap;
  end;
  FContentHeight := y;
end;

function TPdfContinuousGeometry.PageCount: Integer;
begin
  Result := FTops.Count;
end;

function TPdfContinuousGeometry.PageWidthPt(APageIndex: Integer): Double;
begin
  Result := FPageWidthsPt[APageIndex];
end;

function TPdfContinuousGeometry.PageHeightPt(APageIndex: Integer): Double;
begin
  Result := FPageHeightsPt[APageIndex];
end;

function TPdfContinuousGeometry.MaxPageWidthPt: Double;
var
  i: Integer;
begin
  Result := 0;
  for i := 0 to FPageWidthsPt.Count - 1 do
    if FPageWidthsPt[i] > Result then
      Result := FPageWidthsPt[i];
end;

function TPdfContinuousGeometry.MaxPageHeightPt: Double;
var
  i: Integer;
begin
  Result := 0;
  for i := 0 to FPageHeightsPt.Count - 1 do
    if FPageHeightsPt[i] > Result then
      Result := FPageHeightsPt[i];
end;

function TPdfContinuousGeometry.TotalPageHeightPt: Double;
var
  i: Integer;
begin
  Result := 0;
  for i := 0 to FPageHeightsPt.Count - 1 do
    Result := Result + FPageHeightsPt[i];
end;

function TPdfContinuousGeometry.PageRect(APageIndex: Integer): TRect;
begin
  Result := Rect(FLefts[APageIndex], FTops[APageIndex], FLefts[APageIndex] + FWidths[APageIndex],
    FTops[APageIndex] + FHeights[APageIndex]);
end;

function TPdfContinuousGeometry.IndexAtOrAbove(AY: Integer): Integer;
var
  lo, hi, mid: Integer;
begin
  lo := 0;
  hi := FTops.Count - 1;
  while lo < hi do
  begin
    mid := (lo + hi + 1) div 2;
    if FTops[mid] <= AY then
      lo := mid
    else
      hi := mid - 1;
  end;
  Result := lo;
end;

function TPdfContinuousGeometry.PageAt(AX, AY: Integer): Integer;
var
  i: Integer;
begin
  Result := -1;
  if FTops.Count = 0 then
    exit;
  i := IndexAtOrAbove(AY);
  if (AY >= FTops[i]) and (AY < FTops[i] + FHeights[i]) and (AX >= FLefts[i]) and (AX < FLefts[i] + FWidths[i]) then
    Result := i;
end;

function TPdfContinuousGeometry.PageNearY(AY: Integer): Integer;
begin
  Result := -1;
  if FTops.Count = 0 then
    exit;
  Result := IndexAtOrAbove(AY);
end;

function TPdfContinuousGeometry.VisibleRange(ATop, AHeight: Integer; out AFirst, ALast: Integer): Boolean;
begin
  AFirst := 0;
  ALast := -1;
  Result := False;
  if (FTops.Count = 0) or (AHeight <= 0) then
    exit;
  AFirst := IndexAtOrAbove(ATop);
  if FTops[AFirst] + FHeights[AFirst] <= ATop then
    Inc(AFirst);
  ALast := IndexAtOrAbove(ATop + AHeight - 1);
  if FTops[ALast] > ATop + AHeight - 1 then
    Dec(ALast);
  Result := AFirst <= ALast;
end;

function TPdfContinuousGeometry.MostVisiblePage(ATop, AHeight: Integer): Integer;
var
  first, last, i, a, b, best: Integer;
begin
  Result := -1;
  if not VisibleRange(ATop, AHeight, first, last) then
  begin
    Result := PageNearY(ATop);
    exit;
  end;
  best := -1;
  for i := first to last do
  begin
    a := FTops[i];
    if a < ATop then
      a := ATop;
    b := FTops[i] + FHeights[i];
    if b > ATop + AHeight then
      b := ATop + AHeight;
    if b - a > best then
    begin
      best := b - a;
      Result := i;
    end;
  end;
end;

class function TPdfContinuousGeometry.ScrollRange(AExtent, AViewportExtent: Integer; out AScale: Double; AMaxRange: Integer): Integer;
begin
  if AMaxRange <= 0 then
    AMaxRange := MAX_NATIVE_SCROLL_RANGE;
  if AExtent <= AMaxRange then
  begin
    Result := AExtent;
    AScale := 1.0;
  end
  else
  begin
    Result := AMaxRange;
    // Win32 clamps Position to (Range - raw client size), not (Range - Page).
    if AViewportExtent < Result then
      AScale := (AExtent - AViewportExtent) / (Result - AViewportExtent)
    else
      AScale := AExtent / Result;
  end;
end;

{ TPdfViewLayout }

constructor TPdfViewLayout.Create(AViewer: TPdfViewer);
begin
  inherited Create;
  FViewer := AViewer;
end;

procedure TPdfViewLayout.Activate;
begin
end;

procedure TPdfViewLayout.Deactivate;
begin
end;

procedure TPdfViewLayout.PageReselected;
begin
end;

procedure TPdfViewLayout.KeyDown(var AKey: Word; AShift: TShiftState);
begin
end;

procedure TPdfViewLayout.HandleScroll;
begin
end;

function TPdfViewLayout.PageScale(APageIndex: Integer): Double;
begin
  Result := FViewer.FZoom * FViewer.DPIScale;
end;

function TPdfViewLayout.VisiblePages(out AFirst, ALast: Integer): Boolean;
begin
  AFirst := FViewer.FPageIndex;
  ALast := AFirst;
  Result := (FViewer.FDocument <> nil) and (AFirst >= 0) and (AFirst < FViewer.FDocument.PageCount);
end;

function TPdfViewLayout.PageNearY(AY: Integer; out APosition: Integer): Integer;
begin
  APosition := 0;
  Result := FViewer.FPageIndex;
end;

procedure TPdfViewLayout.ScrollContentBy(ADX, ADY: Integer);
begin
end;

function TPdfViewLayout.MouseWheel(AWheelDelta: Integer): Boolean;
begin
  Result := False;
end;

{ TPdfSinglePageLayout }

constructor TPdfSinglePageLayout.Create(AViewer: TPdfViewer);
begin
  inherited Create(AViewer);
  FCachedPageIndex := -1;
end;

destructor TPdfSinglePageLayout.Destroy;
begin
  FreeAndNil(FCachedBitmap);
  inherited Destroy;
end;

procedure TPdfSinglePageLayout.Clear;
begin
  FreeAndNil(FCachedBitmap);
  FCachedPageIndex := -1;
end;

procedure TPdfSinglePageLayout.UpdateLayout;
var
  w, h: Integer;
begin
  if not FViewer.CurrentPixelSize(w, h) then
  begin
    FViewer.FPaintBox.Width := 1;
    FViewer.FPaintBox.Height := 1;
    FViewer.FPaintBox.Left := 0;
    FViewer.FPaintBox.Top := 0;
    exit;
  end;
  FViewer.FPaintBox.Width := w;
  FViewer.FPaintBox.Height := h;
  if FViewer.FCenterHorizontally and (w < FViewer.ClientWidth) then
    FViewer.FPaintBox.Left := (FViewer.ClientWidth - w) div 2
  else
    FViewer.FPaintBox.Left := 0;
  if FViewer.FCenterVertically and (h < FViewer.ClientHeight) then
    FViewer.FPaintBox.Top := (FViewer.ClientHeight - h) div 2
  else
    FViewer.FPaintBox.Top := 0;
end;

procedure TPdfSinglePageLayout.RequestRenderIfNeeded;
var
  w, h: Integer;
begin
  if (FViewer.FDocument = nil) or (FViewer.FWorker = nil) then
    exit;
  if not FViewer.CurrentPixelSize(w, h) then
    exit;
  if (FCachedBitmap <> nil) and (FCachedPageIndex = FViewer.FPageIndex) and
     (Abs(FCachedZoom - FViewer.FZoom) < 1e-6) and (FCachedPixelW = w) and (FCachedPixelH = h) and
     ColorSchemeEquals(FCachedScheme, FViewer.FColorScheme) then
    exit;
  FViewer.FWorker.RequestRender(FViewer.FPageIndex, w, h, FViewer.FZoom, FViewer.FColorScheme);
end;

procedure TPdfSinglePageLayout.RenderReady(ABitmap: TBitmap; APageIndex: Integer; AZoom: Double; APixelW, APixelH: Integer;
  const AScheme: TPdfColorScheme);
begin
  if (APageIndex <> FViewer.FPageIndex) or (Abs(AZoom - FViewer.FZoom) > 1e-6) or not ColorSchemeEquals(AScheme, FViewer.FColorScheme) then
  begin
    { Superseded by a newer request while this one was in flight. }
    ABitmap.Free;
    exit;
  end;
  FreeAndNil(FCachedBitmap);
  FCachedBitmap := ABitmap;
  FCachedPageIndex := APageIndex;
  FCachedZoom := AZoom;
  FCachedPixelW := APixelW;
  FCachedPixelH := APixelH;
  FCachedScheme := AScheme;
  FViewer.FPaintBox.Invalidate;
end;

function TPdfSinglePageLayout.Paint(ACanvas: TCanvas): Boolean;
var
  destRect: TRect;
  w, h: Integer;
begin
  Result := FViewer.CurrentPixelSize(w, h);
  if not Result then
    exit;

  destRect := Rect(0, 0, w, h);
  if (FCachedBitmap <> nil) and (FCachedPageIndex = FViewer.FPageIndex) and
     (Abs(FCachedZoom - FViewer.FZoom) < 1e-6) and (FCachedPixelW = w) and (FCachedPixelH = h) and
     ColorSchemeEquals(FCachedScheme, FViewer.FColorScheme) then
    ACanvas.Draw(0, 0, FCachedBitmap)
  else
  begin
    { Deliberately keep showing the stale bitmap, not a blank fill, while the new one renders. }
    if FCachedBitmap <> nil then
    begin
      if (FCachedBitmap.Width = w) and (FCachedBitmap.Height = h) then
        ACanvas.Draw(0, 0, FCachedBitmap)
      else
        ACanvas.StretchDraw(destRect, FCachedBitmap);
    end
    else
    begin
      if FViewer.FColorScheme.Enabled then
        ACanvas.Brush.Color := FViewer.FColorScheme.BackgroundColor
      else
        ACanvas.Brush.Color := clWhite;
      ACanvas.FillRect(destRect);
    end;
    RequestRenderIfNeeded;
  end;
  ACanvas.Pen.Color := FViewer.FPageBorderColor;
  ACanvas.Brush.Style := bsClear;
  ACanvas.Rectangle(destRect);
  ACanvas.Brush.Style := bsSolid;
end;

procedure TPdfSinglePageLayout.PageIndexChanged;
begin
  UpdateLayout;
  { GotoBookmark relies on this reset: it leaves the scroll position alone
    when the bookmark has no vertical coordinate, which is only "top"
    because this already ran first. }
  FViewer.VertScrollBar.Position := 0;
  FViewer.HorzScrollBar.Position := 0;
end;

procedure TPdfSinglePageLayout.ScrollToPageY(APageIndex, APixelY: Integer);
begin
  FViewer.VertScrollBar.Position := APixelY;
end;

function TPdfSinglePageLayout.PageAtPoint(AX, AY: Integer): Integer;
begin
  Result := FViewer.FPageIndex;
end;

function TPdfSinglePageLayout.PageOrigin(APageIndex: Integer): TPoint;
begin
  Result := Point(0, 0);
end;

function TPdfSinglePageLayout.PageScale(APageIndex: Integer): Double;
var
  page: TPdfPage;
begin
  page := FViewer.FDocument.Pages[APageIndex];
  Result := FitRenderScale(page.Width, page.Height, FViewer.FZoom * FViewer.DPIScale);
end;

function TPdfSinglePageLayout.FitZoom(AMode: TPdfZoomMode; out AZoom: Double): Boolean;
var
  page: TPdfPage;
  fullW, fullH, availW, availH: Integer;
  pixH, pixW, zw, zh: Double;
begin
  Result := False;
  AZoom := 0;
  page := FViewer.FDocument.Pages[FViewer.FPageIndex];
  case AMode of
    zmFitWidth:
      if page.Width > 0 then
      begin
        { ClientSizeWithoutBar, not ClientWidth/Height: those reflect scrollbars
          from the PREVIOUS zoom, not the fit being computed now, causing
          scrollbar thrashing (grow one, which eats into the width, which forces
          the other). }
        fullW := FViewer.VertScrollBar.ClientSizeWithoutBar;
        fullH := FViewer.HorzScrollBar.ClientSizeWithoutBar;
        AZoom := fullW / (page.Width * FViewer.DPIScale);
        pixH := page.Height * AZoom * FViewer.DPIScale;
        if (page.Height > 0) and (pixH > fullH) then
        begin
          availW := fullW - FViewer.VertScrollBar.Size;
          if availW > 0 then
            AZoom := availW / (page.Width * FViewer.DPIScale);
        end;
        Result := True;
      end;
    zmFitHeight:
      if page.Height > 0 then
      begin
        fullW := FViewer.VertScrollBar.ClientSizeWithoutBar;
        fullH := FViewer.HorzScrollBar.ClientSizeWithoutBar;
        AZoom := fullH / (page.Height * FViewer.DPIScale);
        pixW := page.Width * AZoom * FViewer.DPIScale;
        if (page.Width > 0) and (pixW > fullW) then
        begin
          availH := fullH - FViewer.HorzScrollBar.Size;
          if availH > 0 then
            AZoom := availH / (page.Height * FViewer.DPIScale);
        end;
        Result := True;
      end;
    zmFitPage:
      if (page.Width > 0) and (page.Height > 0) then
      begin
        { ClientSizeWithoutBar, not ClientWidth/Height, which may still be
          narrowed by a scrollbar left over from a previous zoom mode. }
        fullW := FViewer.VertScrollBar.ClientSizeWithoutBar;
        fullH := FViewer.HorzScrollBar.ClientSizeWithoutBar;
        zw := fullW / (page.Width * FViewer.DPIScale);
        zh := fullH / (page.Height * FViewer.DPIScale);
        if zw < zh then
          AZoom := zw
        else
          AZoom := zh;
        Result := True;
      end;
  end;
end;

function TPdfSinglePageLayout.SelectionSourceBitmap(APageIndex: Integer): TBitmap;
var
  curW, curH: Integer;
begin
  Result := nil;
  { FCachedBitmap must be the CURRENT page at the CURRENT zoom/pixel size -
    otherwise a highlight computed at the current zoom could blend onto a
    bitmap still mid-re-render, landing on the wrong pixels. }
  if (FCachedBitmap = nil) or (FCachedPageIndex <> FViewer.FPageIndex) or (Abs(FCachedZoom - FViewer.FZoom) > 1e-6) then
    exit;
  if not FViewer.CurrentPixelSize(curW, curH) or (FCachedPixelW <> curW) or (FCachedPixelH <> curH) then
    exit;
  Result := FCachedBitmap;
end;

procedure TPdfSinglePageLayout.InvalidateRenders;
begin
  FCachedPageIndex := -1;
end;

{ TPdfPageBitmapItem }

destructor TPdfPageBitmapItem.Destroy;
begin
  FBitmap.Free;
  inherited Destroy;
end;

{ TPdfContinuousLayout }

constructor TPdfContinuousLayout.Create(AViewer: TPdfViewer);
begin
  inherited Create(AViewer);
  FGeometry := TPdfContinuousGeometry.Create;
  FBitmaps := TPdfPageBitmapList.Create(True);
  FLastRequest := TPdfRenderJobList.Create;
  FVScale := 1.0;
  FHScale := 1.0;
  FPageScale := 1.0;
end;

destructor TPdfContinuousLayout.Destroy;
begin
  Application.RemoveAsyncCalls(Self);
  FLastRequest.Free;
  FBitmaps.Free;
  FGeometry.Free;
  inherited Destroy;
end;

procedure TPdfContinuousLayout.Activate;
begin
  FViewer.AutoScroll := False;
  // Without Tracking LCL ignores SB_THUMBTRACK, so dragging the thumb would scroll only on release.
  FSavedHTracking := FViewer.HorzScrollBar.Tracking;
  FSavedVTracking := FViewer.VertScrollBar.Tracking;
  FViewer.HorzScrollBar.Tracking := True;
  FViewer.VertScrollBar.Tracking := True;
end;

procedure TPdfContinuousLayout.Deactivate;
begin
  FScrollingFromCode := True;
  try
    FViewer.VertScrollBar.Position := 0;
    FViewer.HorzScrollBar.Position := 0;
    FViewer.VertScrollBar.Range := 0;
    FViewer.HorzScrollBar.Range := 0;
  finally
    FScrollingFromCode := False;
  end;
  FBitmaps.Clear;
  FLastRequest.Clear;
  FViewer.HorzScrollBar.Tracking := FSavedHTracking;
  FViewer.VertScrollBar.Tracking := FSavedVTracking;
  FViewer.AutoScroll := True;
end;

procedure TPdfContinuousLayout.Clear;
begin
  FBitmaps.Clear;
  FLastRequest.Clear;
  FGeometry.ClearPageSizes;
  FSizesLoaded := False;
end;

function TPdfContinuousLayout.ScrollX: Integer;
begin
  Result := FScrollX;
end;

function TPdfContinuousLayout.ScrollY: Integer;
begin
  Result := FScrollY;
end;

procedure TPdfContinuousLayout.ClampScroll(var AX, AY: Integer);
var
  maxX, maxY: Integer;
begin
  maxX := FGeometry.ContentWidth - FViewer.ClientWidth;
  maxY := FGeometry.ContentHeight - FViewer.ClientHeight;
  if AX > maxX then
    AX := maxX;
  if AY > maxY then
    AY := maxY;
  if AX < 0 then
    AX := 0;
  if AY < 0 then
    AY := 0;
end;

procedure TPdfContinuousLayout.ScrollContentTo(AX, AY: Integer);
begin
  ClampScroll(AX, AY);
  FScrollX := AX;
  FScrollY := AY;
  FScrollingFromCode := True;
  try
    FViewer.HorzScrollBar.Position := Round(AX / FHScale);
    FViewer.VertScrollBar.Position := Round(AY / FVScale);
  finally
    FScrollingFromCode := False;
  end;
  PinPaintBox;
end;

// Same as TPdfThumbnailPanel.PinPaintBoxBounds: at the scroll offset, via DoSetBounds to avoid re-entrancy.
procedure TPdfContinuousLayout.PinPaintBox;
begin
  TPaintBoxAccess(FViewer.FPaintBox).DoSetBounds(FViewer.HorzScrollBar.Position, FViewer.VertScrollBar.Position,
    FViewer.ClientWidth, FViewer.ClientHeight);
  FViewer.FPaintBox.Invalidate;
end;

procedure TPdfContinuousLayout.EnsureSizes;
var
  i: Integer;
  size: TPdfPageSize;
begin
  if FSizesLoaded then
    exit;
  FGeometry.ClearPageSizes;
  if FViewer.FDocument = nil then
    exit;
  for i := 0 to FViewer.FDocument.PageCount - 1 do
  begin
    size := FViewer.FDocument.PageSizes[i];
    FGeometry.AddPageSize(size.Width, size.Height);
  end;
  FSizesLoaded := True;
end;

procedure TPdfContinuousLayout.UpdateLayout;
var
  viewW, viewH, anchorY, anchorViewY, anchorDeltaY, anchorPage: Integer;
  anchorFracX, anchorFracY: Double;
  hasAnchor: Boolean;
  r: TRect;
begin
  viewW := FViewer.ClientWidth;
  viewH := FViewer.ClientHeight;
  hasAnchor := FGeometry.PageCount > 0;
  anchorPage := 0;
  anchorFracX := 0;
  anchorFracY := 0;
  anchorDeltaY := 0;
  anchorViewY := 0;
  if hasAnchor then
  begin
    // After a resize keep the part of the top page that was visible, otherwise the view center.
    if (viewW = FLayoutViewW) and (viewH = FLayoutViewH) then
      anchorViewY := viewH div 2;
    anchorY := ScrollY + anchorViewY - FOffsetY;
    anchorPage := FGeometry.PageNearY(anchorY);
    r := FGeometry.PageRect(anchorPage);
    if (anchorY >= r.Bottom) and (anchorPage < FGeometry.PageCount - 1) then
    begin
      Inc(anchorPage);
      r := FGeometry.PageRect(anchorPage);
    end;
    if (anchorY >= r.Top) and (r.Height > 0) then
      anchorFracY := (anchorY - r.Top) / r.Height
    else
      anchorDeltaY := anchorY - r.Top;
    if FGeometry.ContentWidth > 0 then
      anchorFracX := (ScrollX + FLayoutViewW div 2 - FOffsetX) / FGeometry.ContentWidth;
  end;
  EnsureSizes;
  // One scale for all pages, so that the largest one still renders unstretched.
  FPageScale := FitRenderScale(FGeometry.MaxPageWidthPt, FGeometry.MaxPageHeightPt, FViewer.FZoom * FViewer.DPIScale);
  FGeometry.Build(FPageScale, FViewer.FPageGap);
  FScrollingFromCode := True;
  try
    FViewer.VertScrollBar.Range := TPdfContinuousGeometry.ScrollRange(FGeometry.ContentHeight, viewH, FVScale, NativeScrollRange);
    FViewer.HorzScrollBar.Range := TPdfContinuousGeometry.ScrollRange(FGeometry.ContentWidth, viewW, FHScale, NativeScrollRange);
    // The native maximum is Range - client size; a smaller Page lets LCL accept positions the widgetset clamps.
    FViewer.VertScrollBar.Page := viewH;
    FViewer.HorzScrollBar.Page := viewW;
  finally
    FScrollingFromCode := False;
  end;
  FOffsetX := 0;
  if FViewer.FCenterHorizontally and (FGeometry.ContentWidth < viewW) then
    FOffsetX := (viewW - FGeometry.ContentWidth) div 2;
  FOffsetY := 0;
  if FViewer.FCenterVertically and (FGeometry.ContentHeight < viewH) then
    FOffsetY := (viewH - FGeometry.ContentHeight) div 2;
  if hasAnchor and (anchorPage < FGeometry.PageCount) then
  begin
    r := FGeometry.PageRect(anchorPage);
    ScrollContentTo(Round(anchorFracX * FGeometry.ContentWidth) - viewW div 2,
      r.Top + Round(anchorFracY * r.Height) + anchorDeltaY - anchorViewY);
  end
  else
    ScrollContentTo(0, 0);
  FLayoutViewW := FViewer.ClientWidth;
  FLayoutViewH := FViewer.ClientHeight;
end;

function TPdfContinuousLayout.ViewRect(APageIndex: Integer): TRect;
begin
  Result := FGeometry.PageRect(APageIndex);
  OffsetRect(Result, FOffsetX - ScrollX, FOffsetY - ScrollY);
end;

procedure TPdfContinuousLayout.RenderSize(APageIndex: Integer; out AWidth, AHeight: Integer);
var
  r: TRect;
begin
  r := FGeometry.PageRect(APageIndex);
  AWidth := r.Right - r.Left;
  AHeight := r.Bottom - r.Top;
  if AWidth > MAX_PIXEL_DIMENSION then
    AWidth := MAX_PIXEL_DIMENSION;
  if AHeight > MAX_PIXEL_DIMENSION then
    AHeight := MAX_PIXEL_DIMENSION;
end;

function TPdfContinuousLayout.FindBitmap(APageIndex: Integer): TPdfPageBitmapItem;
var
  i: Integer;
begin
  Result := nil;
  for i := 0 to FBitmaps.Count - 1 do
    if FBitmaps[i].FPageIndex = APageIndex then
    begin
      Result := FBitmaps[i];
      exit;
    end;
end;

function TPdfContinuousLayout.IsCurrent(AItem: TPdfPageBitmapItem): Boolean;
var
  w, h: Integer;
begin
  Result := False;
  if (AItem = nil) or not AItem.FValid or (Abs(AItem.FZoom - FViewer.FZoom) > 1e-6) or
     not ColorSchemeEquals(AItem.FScheme, FViewer.FColorScheme) then
    exit;
  RenderSize(AItem.FPageIndex, w, h);
  Result := (AItem.FPixelW = w) and (AItem.FPixelH = h);
end;

procedure TPdfContinuousLayout.RequestRenders(AFirst, ALast: Integer);
var
  jobs: array of TPdfRenderJob;
  i: Integer;
  same: Boolean;

  procedure AddPage(APageIndex: Integer);
  var
    job: TPdfRenderJob;
  begin
    if (APageIndex < 0) or (APageIndex >= FGeometry.PageCount) or IsCurrent(FindBitmap(APageIndex)) then
      exit;
    job.PageIndex := APageIndex;
    RenderSize(APageIndex, job.Width, job.Height);
    job.Zoom := FViewer.FZoom;
    job.Scheme := FViewer.FColorScheme;
    SetLength(jobs, Length(jobs) + 1);
    jobs[High(jobs)] := job;
  end;

begin
  if FViewer.FWorker = nil then
    exit;
  SetLength(jobs, 0);
  for i := AFirst to ALast do
    AddPage(i);
  AddPage(AFirst - 1);
  AddPage(ALast + 1);
  same := Length(jobs) = FLastRequest.Count;
  if same then
  begin
    for i := 0 to High(jobs) do
      if not (jobs[i] = FLastRequest[i]) then
      begin
        same := False;
        break;
      end;
  end;
  if same then
    exit;
  FLastRequest.Clear;
  for i := 0 to High(jobs) do
    FLastRequest.Add(jobs[i]);
  FViewer.FWorker.RequestRenders(jobs);
end;

// Evicts least recently painted bitmaps, never those of visible pages or their neighbours.
procedure TPdfContinuousLayout.TrimCache;
var
  total, size: Int64;
  first, last, i, victim: Integer;
  oldest: QWord;
begin
  total := 0;
  for i := 0 to FBitmaps.Count - 1 do
    total := total + Int64(FBitmaps[i].FBitmap.Width) * FBitmaps[i].FBitmap.Height * 4;
  if total <= CONTINUOUS_CACHE_LIMIT_BYTES then
    exit;
  if not FGeometry.VisibleRange(ScrollY - FOffsetY, FViewer.ClientHeight, first, last) then
  begin
    first := 0;
    last := -1;
  end;
  Dec(first);
  Inc(last);
  while total > CONTINUOUS_CACHE_LIMIT_BYTES do
  begin
    victim := -1;
    oldest := High(QWord);
    for i := 0 to FBitmaps.Count - 1 do
      if ((FBitmaps[i].FPageIndex < first) or (FBitmaps[i].FPageIndex > last)) and (FBitmaps[i].FLastUsed < oldest) then
      begin
        oldest := FBitmaps[i].FLastUsed;
        victim := i;
      end;
    if victim < 0 then
      break;
    size := Int64(FBitmaps[victim].FBitmap.Width) * FBitmaps[victim].FBitmap.Height * 4;
    total := total - size;
    FBitmaps.Delete(victim);
  end;
end;

function TPdfContinuousLayout.Paint(ACanvas: TCanvas): Boolean;
var
  first, last, i: Integer;
  r: TRect;
  item: TPdfPageBitmapItem;
  now: QWord;
begin
  ACanvas.Brush.Color := FViewer.FBackgroundColor;
  ACanvas.FillRect(Rect(0, 0, FViewer.ClientWidth, FViewer.ClientHeight));
  Result := (FViewer.FDocument <> nil) and (FGeometry.PageCount > 0);
  if not Result then
    exit;
  if not FGeometry.VisibleRange(ScrollY - FOffsetY, FViewer.ClientHeight, first, last) then
    exit;
  now := GetTickCount64;
  for i := first to last do
  begin
    r := ViewRect(i);
    item := FindBitmap(i);
    if item <> nil then
    begin
      // Possibly stale (other zoom or color scheme) - shown stretched until the new render arrives.
      item.FLastUsed := now;
      if (item.FBitmap.Width = r.Right - r.Left) and (item.FBitmap.Height = r.Bottom - r.Top) then
        ACanvas.Draw(r.Left, r.Top, item.FBitmap)
      else
        ACanvas.StretchDraw(r, item.FBitmap);
    end
    else
    begin
      if FViewer.FColorScheme.Enabled then
        ACanvas.Brush.Color := FViewer.FColorScheme.BackgroundColor
      else
        ACanvas.Brush.Color := clWhite;
      ACanvas.FillRect(r);
    end;
    ACanvas.Pen.Color := FViewer.FPageBorderColor;
    ACanvas.Brush.Style := bsClear;
    ACanvas.Rectangle(r);
    ACanvas.Brush.Style := bsSolid;
  end;
  RequestRenders(first, last);
end;

procedure TPdfContinuousLayout.UpdatePageFromScroll;
var
  p: Integer;
begin
  p := FGeometry.MostVisiblePage(ScrollY - FOffsetY, FViewer.ClientHeight);
  if (p < 0) or (p = FViewer.FPageIndex) then
    exit;
  FViewer.FPageIndex := p;
  if Assigned(FViewer.FOnPageChanged) then
    FViewer.FOnPageChanged(FViewer);
end;

procedure TPdfContinuousLayout.HandleScroll;
begin
  if not FScrollingFromCode then
  begin
    FScrollX := Round(FViewer.HorzScrollBar.Position * FHScale);
    FScrollY := Round(FViewer.VertScrollBar.Position * FVScale);
    ClampScroll(FScrollX, FScrollY);
  end;
  PinPaintBox;
  if not FScrollingFromCode then
  begin
    UpdatePageFromScroll;
    // gtk2 shifts the old pixels by the scrollbar step, not the content step, and repaints only after scrolling stops.
    if IsGtk2 then
      FViewer.FPaintBox.Update;
  end;
end;

procedure TPdfContinuousLayout.PageIndexChanged;
var
  r: TRect;
  x: Integer;
begin
  if (FViewer.FPageIndex < 0) or (FViewer.FPageIndex >= FGeometry.PageCount) then
    exit;
  r := FGeometry.PageRect(FViewer.FPageIndex);
  x := ScrollX;
  if r.Right - r.Left <= FViewer.ClientWidth then
    x := (r.Left + r.Right - FViewer.ClientWidth) div 2
  else if (x + FViewer.ClientWidth <= r.Left) or (x >= r.Right) then
    x := r.Left - FViewer.FPageGap;
  ScrollContentTo(x, r.Top - FViewer.FPageGap);
end;

procedure TPdfContinuousLayout.PageReselected;
begin
  PageIndexChanged;
end;

procedure TPdfContinuousLayout.KeyDown(var AKey: Word; AShift: TShiftState);
var
  x, y, page: Integer;
begin
  if (ssCtrl in AShift) or (FGeometry.PageCount = 0) then
    exit;
  x := ScrollX;
  y := ScrollY;
  page := (FViewer.ClientHeight * 9) div 10;
  case AKey of
    VK_UP: y := y - KEY_SCROLL_STEP;
    VK_DOWN: y := y + KEY_SCROLL_STEP;
    VK_LEFT: x := x - KEY_SCROLL_STEP;
    VK_RIGHT: x := x + KEY_SCROLL_STEP;
    VK_PRIOR: y := y - page;
    VK_NEXT: y := y + page;
    VK_HOME: y := 0;
    VK_END: y := FGeometry.ContentHeight;
  else
    exit;
  end;
  AKey := 0;
  ScrollContentTo(x, y);
  UpdatePageFromScroll;
end;

procedure TPdfContinuousLayout.ScrollToPageY(APageIndex, APixelY: Integer);
begin
  if (APageIndex < 0) or (APageIndex >= FGeometry.PageCount) then
    exit;
  ScrollContentTo(ScrollX, FGeometry.PageRect(APageIndex).Top + APixelY);
end;

function TPdfContinuousLayout.PageAtPoint(AX, AY: Integer): Integer;
begin
  Result := FGeometry.PageAt(AX + ScrollX - FOffsetX, AY + ScrollY - FOffsetY);
end;

function TPdfContinuousLayout.PageOrigin(APageIndex: Integer): TPoint;
begin
  Result := Point(0, 0);
  if (APageIndex < 0) or (APageIndex >= FGeometry.PageCount) then
    exit;
  Result := ViewRect(APageIndex).TopLeft;
end;

function TPdfContinuousLayout.PageScale(APageIndex: Integer): Double;
begin
  Result := FPageScale;
end;

function TPdfContinuousLayout.FitZoom(AMode: TPdfZoomMode; out AZoom: Double): Boolean;
var
  fullW, fullH, gaps, n: Integer;
  dpi, wPt, hPt, contentH, zw, zh: Double;
begin
  Result := False;
  AZoom := 0;
  EnsureSizes;
  n := FViewer.FDocument.PageCount;
  if n = 0 then
    exit;
  dpi := FViewer.DPIScale;
  gaps := 2 * FViewer.FPageGap;
  fullW := FViewer.VertScrollBar.ClientSizeWithoutBar;
  fullH := FViewer.HorzScrollBar.ClientSizeWithoutBar;
  case AMode of
    zmFitWidth:
      begin
        wPt := FGeometry.MaxPageWidthPt;
        if wPt <= 0 then
          exit;
        AZoom := (fullW - gaps) / (wPt * dpi);
        contentH := FGeometry.TotalPageHeightPt * AZoom * dpi + (n + 1) * FViewer.FPageGap;
        if (contentH > fullH) and (fullW - FViewer.VertScrollBar.Size - gaps > 0) then
          AZoom := (fullW - FViewer.VertScrollBar.Size - gaps) / (wPt * dpi);
        Result := True;
      end;
    zmFitHeight:
      begin
        hPt := FGeometry.PageHeightPt(FViewer.FPageIndex);
        if hPt <= 0 then
          exit;
        AZoom := (fullH - gaps) / (hPt * dpi);
        if (FGeometry.MaxPageWidthPt * AZoom * dpi + gaps > fullW) and (fullH - FViewer.HorzScrollBar.Size - gaps > 0) then
          AZoom := (fullH - FViewer.HorzScrollBar.Size - gaps) / (hPt * dpi);
        Result := True;
      end;
    zmFitPage:
      begin
        wPt := FGeometry.PageWidthPt(FViewer.FPageIndex);
        hPt := FGeometry.PageHeightPt(FViewer.FPageIndex);
        if (wPt <= 0) or (hPt <= 0) then
          exit;
        // The other pages keep the vertical scrollbar visible.
        if n > 1 then
          fullW := fullW - FViewer.VertScrollBar.Size;
        zw := (fullW - gaps) / (wPt * dpi);
        zh := (fullH - gaps) / (hPt * dpi);
        if zw < zh then
          AZoom := zw
        else
          AZoom := zh;
        Result := True;
      end;
  end;
end;

function TPdfContinuousLayout.SelectionSourceBitmap(APageIndex: Integer): TBitmap;
var
  item: TPdfPageBitmapItem;
  r: TRect;
begin
  Result := nil;
  item := FindBitmap(APageIndex);
  if not IsCurrent(item) then
    exit;
  r := FGeometry.PageRect(APageIndex);
  if (item.FBitmap.Width = r.Right - r.Left) and (item.FBitmap.Height = r.Bottom - r.Top) then
    Result := item.FBitmap;
end;

procedure TPdfContinuousLayout.RenderReady(ABitmap: TBitmap; APageIndex: Integer; AZoom: Double; APixelW, APixelH: Integer;
  const AScheme: TPdfColorScheme);
var
  item: TPdfPageBitmapItem;
  w, h: Integer;
begin
  if (FViewer.FDocument = nil) or (APageIndex < 0) or (APageIndex >= FGeometry.PageCount) or
     (Abs(AZoom - FViewer.FZoom) > 1e-6) or not ColorSchemeEquals(AScheme, FViewer.FColorScheme) then
  begin
    ABitmap.Free;
    exit;
  end;
  RenderSize(APageIndex, w, h);
  if (w <> APixelW) or (h <> APixelH) then
  begin
    ABitmap.Free;
    exit;
  end;
  item := FindBitmap(APageIndex);
  if item = nil then
  begin
    item := TPdfPageBitmapItem.Create;
    item.FPageIndex := APageIndex;
    FBitmaps.Add(item);
  end
  else
    item.FBitmap.Free;
  item.FBitmap := ABitmap;
  item.FZoom := AZoom;
  item.FPixelW := APixelW;
  item.FPixelH := APixelH;
  item.FScheme := AScheme;
  item.FValid := True;
  item.FLastUsed := GetTickCount64;
  TrimCache;
  FViewer.FPaintBox.Invalidate;
end;

function TPdfContinuousLayout.VisiblePages(out AFirst, ALast: Integer): Boolean;
begin
  Result := FGeometry.VisibleRange(ScrollY - FOffsetY, FViewer.ClientHeight, AFirst, ALast);
end;

function TPdfContinuousLayout.PageNearY(AY: Integer; out APosition: Integer): Integer;
var
  y: Integer;
  r: TRect;
begin
  APosition := 0;
  y := AY + ScrollY - FOffsetY;
  Result := FGeometry.PageNearY(y);
  if Result < 0 then
    exit;
  r := FGeometry.PageRect(Result);
  if y < r.Top then
    APosition := -1
  else if y >= r.Bottom then
    APosition := 1;
end;

procedure TPdfContinuousLayout.ScrollContentBy(ADX, ADY: Integer);
begin
  ScrollContentTo(ScrollX + ADX, ScrollY + ADY);
  UpdatePageFromScroll;
end;

{ gtk2 only, because of GTK2_MAX_SCROLL_RANGE: the same content step gtk2 takes with the default range.
  Wheel events are summed and applied once the pending input is handled: a step takes longer on gtk2
  than the interval between wheel events, which kept the view scrolling after the wheel stopped. }
function TPdfContinuousLayout.MouseWheel(AWheelDelta: Integer): Boolean;
var
  scale: Double;
begin
  Result := IsGtk2 and (FGeometry.PageCount > 0);
  if not Result then
    exit;
  TPdfContinuousGeometry.ScrollRange(FGeometry.ContentHeight, FViewer.ClientHeight, scale);
  Inc(FPendingWheelY, Round(Power(FViewer.ClientHeight, 2 / 3) * scale * AWheelDelta / 120));
  if FWheelQueued then
    exit;
  FWheelQueued := True;
  Application.QueueAsyncCall(@ApplyPendingWheel, 0);
end;

procedure TPdfContinuousLayout.ApplyPendingWheel(AData: PtrInt);
var
  dy: Integer;
begin
  FWheelQueued := False;
  dy := FPendingWheelY;
  FPendingWheelY := 0;
  if dy = 0 then
    exit;
  ScrollContentBy(0, -dy);
  FViewer.FPaintBox.Update;
end;

procedure TPdfContinuousLayout.InvalidateRenders;
var
  i: Integer;
begin
  for i := 0 to FBitmaps.Count - 1 do
    FBitmaps[i].FValid := False;
  FLastRequest.Clear;
  FSizesLoaded := False;
end;

{ TPdfTextPageItem }

destructor TPdfTextPageItem.Destroy;
begin
  FTextPage.Free;
  FPage.Free;
  inherited Destroy;
end;

{ TPdfViewer }

constructor TPdfViewer.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  DoubleBuffered := True; // otherwise resizing FPaintBox flashes its background color before OnPaint runs
  AutoScroll := True;
  FZoom := 1.0;
  FZoomMin := 0.1;
  FZoomMax := 10.0;
  FPageBorderColor := clGray;
  FPageShadowColor := clDkGray;
  FBackgroundColor := $00B2B2B2;
  FSelectionColor := DEFAULT_SELECTION_COLOR;
  FSelectionAlpha := DEFAULT_SELECTION_ALPHA;
  FAllowTextSelection := True;
  FZoomMode := zmManual;
  FCenterHorizontally := False;
  FCenterVertically := False;
  FPageGap := DEFAULT_PAGE_GAP;
  FColorScheme.Enabled := False;
  FColorScheme.PathFillColor := clSilver;
  FColorScheme.PathStrokeColor := clSilver;
  FColorScheme.TextFillColor := clWhite;
  FColorScheme.TextStrokeColor := clWhite;
  FColorScheme.BackgroundColor := $00202020;
  FColorScheme.InvertImages := False;
  FLinkListPageIndex := -1;
  FHoveredLinkIndex := -1;
  FTextPages := TPdfTextPageItemList.Create;
  FPageTexts := TPdfPageTextMap.Create;
  FPageTexts.Sorted := True;
  FSelAnchor := TextPos(-1, 0);
  FSelFocus := FSelAnchor;
  FLastRedraw := 0;
  Color := FBackgroundColor;
  FLayout := TPdfSinglePageLayout.Create(Self);
  FPaintBox := TPaintBox.Create(Self);
  FPaintBox.Parent := Self;
  FPaintBox.Left := 0;
  FPaintBox.Top := 0;
  FPaintBox.Width := 1;
  FPaintBox.Height := 1;
  FPaintBox.OnPaint := @PaintBoxPaint;
  FPaintBox.OnMouseDown := @PaintBoxMouseDown;
  FPaintBox.OnMouseMove := @PaintBoxMouseMove;
  FPaintBox.OnMouseUp := @PaintBoxMouseUp;
  FPaintBox.OnMouseLeave := @PaintBoxMouseLeave;
  FAutoScrollTimer := TTimer.Create(Self);
  FAutoScrollTimer.Enabled := False;
  FAutoScrollTimer.Interval := AUTO_SCROLL_MS;
  FAutoScrollTimer.OnTimer := @AutoScrollTimerTick;
end;

destructor TPdfViewer.Destroy;
begin
  FreeAndNil(FWorker);
  FLayout.Clear;
  FreeAndNil(FTextPages);
  FreeAndNil(FPageTexts);
  FreeAndNil(FLinkList);
  FreeAndNil(FLinkPage);
  inherited Destroy;
  FLayout.Free;
end;

function TPdfViewer.DPIScale: Double;
begin
  Result := DEFAULT_DPI / 72;
end;

procedure TPdfViewer.SetDocument(AValue: TPdfDocument);
begin
  if FDocument = AValue then
    exit;
  FreeAndNil(FWorker);
  FLayout.Clear;
  FSelecting := False;
  ClearSelection;
  FTextPages.Clear;
  FreeAndNil(FLinkList);
  FreeAndNil(FLinkPage);
  FLinkListPageIndex := -1;
  FHoveredLinkIndex := -1;
  FDocument := AValue;
  FPageIndex := 0;
  if FDocument <> nil then
    FWorker := TPdfRenderWorker.Create(FDocument.Handle, FDocument.Lock, @HandleRenderReady);
  FLayout.UpdateLayout;
  FPaintBox.Invalidate;
  if Assigned(FOnPageChanged) then
    FOnPageChanged(Self);
end;

procedure TPdfViewer.SetPageIndex(AValue: Integer);
begin
  if FDocument = nil then
    exit;
  if AValue < 0 then
    AValue := 0;
  if AValue >= FDocument.PageCount then
    AValue := FDocument.PageCount - 1;
  if AValue = FPageIndex then
  begin
    FLayout.PageReselected;
    exit;
  end;
  FPageIndex := AValue;
  ClearSelection;
  FHoveredLinkIndex := -1; // would otherwise point at an unrelated link on the new page
  FLayout.PageIndexChanged;
  FPaintBox.Invalidate;
  if Assigned(FOnPageChanged) then
    FOnPageChanged(Self);
end;

procedure TPdfViewer.SetZoom(AValue: Double);
begin
  { Any direct zoom change counts as manual; ZoomToFitWidth/FitHeight/FitPage
    each set FZoomMode back to their own value right after calling this
    setter, so a Fit* call still ends up correctly tagged. }
  FZoomMode := zmManual;
  if AValue < FZoomMin then
    AValue := FZoomMin;
  if AValue > FZoomMax then
    AValue := FZoomMax;
  if Abs(AValue - FZoom) < 1e-6 then
    exit;
  FZoom := AValue;
  FLayout.UpdateLayout;
  FPaintBox.Invalidate;
  if Assigned(FOnZoomChanged) then
    FOnZoomChanged(Self);
end;

function TPdfViewer.GetSelectedText: String;
var
  selStart, selEnd: TPdfTextPos;
  parts: array of String;
  sep: String;
  item: TPdfTextPageItem;
  i, p, startIdx, count, total, pos: Integer;
begin
  Result := '';
  if not HasSelection or (FDocument = nil) then
    exit;
  OrderedSelection(selStart, selEnd);
  SetLength(parts, selEnd.PageIndex - selStart.PageIndex + 1);
  sep := LineEnding;
  total := High(parts) * Length(sep);
  for i := 0 to High(parts) do
  begin
    p := selStart.PageIndex + i;
    parts[i] := '';
    if (p > selStart.PageIndex) and (p < selEnd.PageIndex) then
      parts[i] := PageText(p)
    else
    begin
      item := EnsureTextPage(p);
      if (item <> nil) and SelectionRangeOnPage(p, item.FCharCount, startIdx, count) then
        parts[i] := item.FTextPage.ExtractText(startIdx, count);
    end;
    Inc(total, Length(parts[i]));
  end;
  SetLength(Result, total);
  pos := 1;
  for i := 0 to High(parts) do
  begin
    if i > 0 then
    begin
      Move(sep[1], Result[pos], Length(sep));
      Inc(pos, Length(sep));
    end;
    if parts[i] <> '' then
    begin
      Move(parts[i][1], Result[pos], Length(parts[i]));
      Inc(pos, Length(parts[i]));
    end;
  end;
end;

function TPdfViewer.FindTextPage(APageIndex: Integer): TPdfTextPageItem;
var
  i: Integer;
begin
  Result := nil;
  for i := 0 to FTextPages.Count - 1 do
    if FTextPages[i].FPageIndex = APageIndex then
    begin
      Result := FTextPages[i];
      exit;
    end;
end;

function TPdfViewer.EnsureTextPage(APageIndex: Integer): TPdfTextPageItem;
begin
  Result := nil;
  if (FDocument = nil) or (APageIndex < 0) or (APageIndex >= FDocument.PageCount) then
    exit;
  Result := FindTextPage(APageIndex);
  if Result <> nil then
    exit;
  Result := TPdfTextPageItem.Create;
  // One lock for the whole build, so it waits for a running render at most once.
  FDocument.Lock.Enter;
  try
    try
      Result.FPageIndex := APageIndex;
      Result.FPage := FDocument.LoadPage(APageIndex);
      Result.FTextPage := TPdfTextPage.Create(Result.FPage);
      Result.FCharCount := Result.FTextPage.CharCount;
      Result.BuildLineMetrics;
    except
      Result.Free;
      raise;
    end;
  finally
    FDocument.Lock.Leave;
  end;
  FTextPages.Add(Result);
end;

// Keeps the text pages of visible pages and of both selection ends.
procedure TPdfViewer.TrimTextPages;
var
  first, last, i, p: Integer;
begin
  if not FLayout.VisiblePages(first, last) then
  begin
    first := 0;
    last := -1;
  end;
  for i := FTextPages.Count - 1 downto 0 do
  begin
    p := FTextPages[i].FPageIndex;
    if ((p < first) or (p > last)) and (p <> FSelAnchor.PageIndex) and (p <> FSelFocus.PageIndex) then
      FTextPages.Delete(i);
  end;
end;

function TPdfViewer.PageText(APageIndex: Integer): String;
var
  item: TPdfTextPageItem;
  i: Integer;
begin
  item := FindTextPage(APageIndex);
  if item <> nil then
  begin
    Result := item.FTextPage.ExtractText(0, item.FCharCount);
    exit;
  end;
  if FPageTexts.Find(APageIndex, i) then
  begin
    Result := FPageTexts.Data[i];
    exit;
  end;
  Result := LoadPageText(FDocument, APageIndex);
  FPageTexts.Add(APageIndex, Result);
end;

function TPdfViewer.EnsureLinks(APageIndex: Integer): TPdfLinkList;
begin
  if FDocument = nil then
  begin
    Result := nil;
    exit;
  end;
  if FLinkListPageIndex <> APageIndex then
  begin
    FreeAndNil(FLinkList);
    FreeAndNil(FLinkPage);
    FLinkListPageIndex := -1;
    FLinkPage := FDocument.LoadPage(APageIndex);
    FLinkList := TPdfLinkList.Create(FLinkPage);
    FLinkListPageIndex := APageIndex;
  end;
  Result := FLinkList;
end;

function TPdfViewer.LinkIndexAtPoint(APageIndex: Integer; APdfX, APdfY: Double): Integer;
var
  links: TPdfLinkList;
  i: Integer;
  link: TPdfLink;
begin
  Result := -1;
  links := EnsureLinks(APageIndex);
  if links = nil then
    exit;
  for i := 0 to links.Count - 1 do
  begin
    link := links[i];
    if (APdfX >= link.Bounds.Left) and (APdfX <= link.Bounds.Right) and
       (APdfY >= link.Bounds.Bottom) and (APdfY <= link.Bounds.Top) then
    begin
      Result := i;
      exit;
    end;
  end;
end;

procedure TPdfTextPageItem.BuildLineMetrics;
var
  i, key, m: Integer;
  ci: TPdfCharInfo;
  baseY, ascent, descent: Double;
  found: Boolean;
begin
  SetLength(FLineMetrics, 0);
  if FTextPage = nil then
    exit;
  for i := 0 to FTextPage.CharCount - 1 do
  begin
    ci := FTextPage.Characters[i];
    if (ci.Bounds.Right <= ci.Bounds.Left) and (ci.Bounds.Top <= ci.Bounds.Bottom) then // space/control: degenerate zero-area box
      continue;
    baseY := FTextPage.GetCharBaselineY(i);
    ascent := ci.Bounds.Top - baseY;
    descent := baseY - ci.Bounds.Bottom;
    key := Round(ci.FontSize * 100);
    found := False;
    for m := 0 to High(FLineMetrics) do
    begin
      if FLineMetrics[m].FontSizeKey = key then
      begin
        if ascent > FLineMetrics[m].MaxAscent then
          FLineMetrics[m].MaxAscent := ascent;
        if descent > FLineMetrics[m].MaxDescent then
          FLineMetrics[m].MaxDescent := descent;
        found := True;
        break;
      end;
    end;
    if not found then
    begin
      SetLength(FLineMetrics, Length(FLineMetrics) + 1);
      FLineMetrics[High(FLineMetrics)].FontSizeKey := key;
      FLineMetrics[High(FLineMetrics)].MaxAscent := ascent;
      FLineMetrics[High(FLineMetrics)].MaxDescent := descent;
    end;
  end;
end;

function TPdfTextPageItem.LineMetricFor(AFontSize: Double; out AAscent, ADescent: Double): Boolean;
var
  key, m: Integer;
begin
  key := Round(AFontSize * 100);
  for m := 0 to High(FLineMetrics) do
    if FLineMetrics[m].FontSizeKey = key then
    begin
      AAscent := FLineMetrics[m].MaxAscent;
      ADescent := FLineMetrics[m].MaxDescent;
      Result := True;
      exit;
    end;
  Result := False;
end;

function TPdfViewer.CurrentPixelSize(out APixelW, APixelH: Integer): Boolean;
var
  page: TPdfPage;
  scale: Double;
begin
  Result := False;
  if FDocument = nil then
    exit;
  page := FDocument.Pages[FPageIndex];
  scale := FitRenderScale(page.Width, page.Height, FZoom * DPIScale);
  APixelW := Round(page.Width * scale);
  APixelH := Round(page.Height * scale);
  if APixelW < 1 then
    APixelW := 1;
  if APixelH < 1 then
    APixelH := 1;
  if APixelW > MAX_PIXEL_DIMENSION then
    APixelW := MAX_PIXEL_DIMENSION;
  if APixelH > MAX_PIXEL_DIMENSION then
    APixelH := MAX_PIXEL_DIMENSION;
  Result := True;
end;

procedure TPdfViewer.SetCenterHorizontally(AValue: Boolean);
begin
  if FCenterHorizontally = AValue then
    exit;
  FCenterHorizontally := AValue;
  FLayout.UpdateLayout;
end;

procedure TPdfViewer.SetCenterVertically(AValue: Boolean);
begin
  if FCenterVertically = AValue then
    exit;
  FCenterVertically := AValue;
  FLayout.UpdateLayout;
end;

procedure TPdfViewer.SetBackgroundColor(AValue: TColor);
begin
  if FBackgroundColor = AValue then
    exit;
  FBackgroundColor := AValue;
  Color := FBackgroundColor;
end;

procedure TPdfViewer.SetPageBorderColor(AValue: TColor);
begin
  if FPageBorderColor = AValue then
    exit;
  FPageBorderColor := AValue;
  FPaintBox.Invalidate;
end;

procedure TPdfViewer.SetPageShadowColor(AValue: TColor);
begin
  if FPageShadowColor = AValue then
    exit;
  FPageShadowColor := AValue;
  FPaintBox.Invalidate;
end;

procedure TPdfViewer.SetSelectionColor(AValue: TColor);
begin
  if FSelectionColor = AValue then
    exit;
  FSelectionColor := AValue;
  FPaintBox.Invalidate;
end;

procedure TPdfViewer.SetSelectionAlpha(AValue: Byte);
begin
  if FSelectionAlpha = AValue then
    exit;
  FSelectionAlpha := AValue;
  FPaintBox.Invalidate;
end;

procedure TPdfViewer.SetUseColorScheme(AValue: Boolean);
begin
  if FColorScheme.Enabled = AValue then
    exit;
  FColorScheme.Enabled := AValue;
  FPaintBox.Invalidate;
end;

procedure TPdfViewer.SetSchemePathFillColor(AValue: TColor);
begin
  if FColorScheme.PathFillColor = AValue then
    exit;
  FColorScheme.PathFillColor := AValue;
  FPaintBox.Invalidate;
end;

procedure TPdfViewer.SetSchemePathStrokeColor(AValue: TColor);
begin
  if FColorScheme.PathStrokeColor = AValue then
    exit;
  FColorScheme.PathStrokeColor := AValue;
  FPaintBox.Invalidate;
end;

procedure TPdfViewer.SetSchemeTextFillColor(AValue: TColor);
begin
  if FColorScheme.TextFillColor = AValue then
    exit;
  FColorScheme.TextFillColor := AValue;
  FPaintBox.Invalidate;
end;

procedure TPdfViewer.SetSchemeTextStrokeColor(AValue: TColor);
begin
  if FColorScheme.TextStrokeColor = AValue then
    exit;
  FColorScheme.TextStrokeColor := AValue;
  FPaintBox.Invalidate;
end;

procedure TPdfViewer.SetSchemeBackgroundColor(AValue: TColor);
begin
  if FColorScheme.BackgroundColor = AValue then
    exit;
  FColorScheme.BackgroundColor := AValue;
  FPaintBox.Invalidate;
end;

procedure TPdfViewer.SetInvertImageColors(AValue: Boolean);
begin
  if FColorScheme.InvertImages = AValue then
    exit;
  FColorScheme.InvertImages := AValue;
  FPaintBox.Invalidate;
end;

procedure TPdfViewer.Resize;
begin
  inherited Resize;
  { TScrollBox's own constructor can trigger a Resize before ours has
    created FPaintBox yet (virtual dispatch runs this override even
    mid-ancestor-constructor). }
  if FPaintBox = nil then
    exit;
  FResizing := True;
  try
    ApplyZoomMode;
  finally
    FResizing := False;
  end;
  FLayout.UpdateLayout;
end;

procedure TPdfViewer.ApplyZoomMode;
begin
  if FDocument = nil then
    exit;
  case FZoomMode of
    zmFitWidth: ZoomToFitWidth;
    zmFitHeight: ZoomToFitHeight;
    zmFitPage: ZoomToFitPage;
  end;
end;

procedure TPdfViewer.Loaded;
begin
  inherited Loaded;
  if FViewMode <> vmSinglePage then
    ApplyViewMode;
end;

procedure TPdfViewer.SetViewMode(AValue: TPdfViewMode);
begin
  if FViewMode = AValue then
    exit;
  FViewMode := AValue;
  if csLoading in ComponentState then
    exit;
  ApplyViewMode;
end;

procedure TPdfViewer.ApplyViewMode;
var
  oldLayout: TPdfViewLayout;
begin
  FSelecting := False;
  ClearSelection;
  if FHoveredLinkIndex >= 0 then
  begin
    if Assigned(FOnLinkLeave) then
      FOnLinkLeave(Self, FLinkList[FHoveredLinkIndex]);
    FHoveredLinkIndex := -1;
  end;
  if FWorker <> nil then
  begin
    FWorker.RequestRenders([]);
    FWorker.DiscardRenders;
  end;
  oldLayout := FLayout;
  oldLayout.Deactivate;
  if FViewMode = vmContinuous then
    FLayout := TPdfContinuousLayout.Create(Self)
  else
    FLayout := TPdfSinglePageLayout.Create(Self);
  oldLayout.Clear;
  oldLayout.Free;
  FLayout.Activate;
  FLayout.UpdateLayout;
  FLayout.PageIndexChanged;
  SyncWSScroll;
  FPaintBox.Invalidate;
end;

procedure TPdfViewer.SetPageGap(AValue: Integer);
begin
  if AValue < 0 then
    AValue := 0;
  if FPageGap = AValue then
    exit;
  FPageGap := AValue;
  if (csLoading in ComponentState) or (FViewMode <> vmContinuous) then
    exit;
  ApplyZoomMode;
  FLayout.UpdateLayout;
end;

{ FPaintBox sits under the mouse for the whole visible page area, so the OS
  asks it, not the TScrollBox, which cursor to show - forward it. }
procedure TPdfViewer.SetCursor(Value: TCursor);
begin
  inherited SetCursor(Value);
  if FPaintBox <> nil then
    FPaintBox.Cursor := Value;
end;

// qt and gtk2 apply the scroll offset to painting only through the widgetset's own ScrollBy.
procedure TPdfViewer.ScrollBy(DeltaX, DeltaY: Integer);
begin
  if HandleAllocated then
  begin
    inherited ScrollBy(DeltaX, DeltaY);
    Inc(FWSScrollX, DeltaX);
    Inc(FWSScrollY, DeltaY);
    SyncWSScroll;
  end;
  if FLayout <> nil then
    FLayout.HandleScroll;
end;

// Brings the widgetset's own sum of ScrollBy deltas back in line with the scrollbar positions.
procedure TPdfViewer.SyncWSScroll;
var
  dx, dy: Integer;
begin
  if not HandleAllocated or not WidgetsetSumsScrollBy then
    exit;
  dx := -HorzScrollBar.Position - FWSScrollX;
  dy := -VertScrollBar.Position - FWSScrollY;
  if (dx = 0) and (dy = 0) then
    exit;
  inherited ScrollBy(dx, dy);
  FWSScrollX := -HorzScrollBar.Position;
  FWSScrollY := -VertScrollBar.Position;
end;

procedure TPdfViewer.CreateWnd;
begin
  inherited CreateWnd;
  FWSScrollX := -HorzScrollBar.Position;
  FWSScrollY := -VertScrollBar.Position;
end;

function TPdfViewer.DoMouseWheel(Shift: TShiftState; WheelDelta: Integer; MousePos: TPoint): Boolean;
begin
  Result := inherited DoMouseWheel(Shift, WheelDelta, MousePos);
  if not Result and (FLayout <> nil) and not (ssShift in Shift) then
    Result := FLayout.MouseWheel(WheelDelta);
end;

procedure TPdfViewer.HandleRenderReady(ABitmap: TBitmap; APageIndex: Integer; AZoom: Double; APixelW, APixelH: Integer; const AScheme: TPdfColorScheme);
begin
  FLayout.RenderReady(PdfDisplayBitmap(ABitmap), APageIndex, AZoom, APixelW, APixelH, AScheme);
end;

procedure TPdfViewer.PaintBoxPaint(Sender: TObject);
begin
  if not FLayout.Paint(FPaintBox.Canvas) then
    exit;
  DrawSelectionHighlight;
  TrimTextPages;
  if Assigned(FOnAfterPaint) then
    FOnAfterPaint(Self, FPaintBox.Canvas);
end;

{ ASource must be a stable, in-memory bitmap (the rendered page), not the
  live/scrolled widget canvas, or the highlight can tint the wrong pixels. }
procedure AlphaBlendRect(const ASource, ADest: TCanvas; const ARect: TRect; const ADestOffset: TPoint; AColor: TColor; AAlpha: Byte);
var
  w, h, x, y: Integer;
  temp: TBitmap;
  img: TLazIntfImage;
  row: PByte;
  hb, hg, hr: Byte;
begin
  w := ARect.Right - ARect.Left;
  h := ARect.Bottom - ARect.Top;
  if (w <= 0) or (h <= 0) then
    exit;
  AColor := ColorToRGB(AColor);
  hb := (AColor shr 16) and $FF;
  hg := (AColor shr 8) and $FF;
  hr := AColor and $FF;
  temp := TBitmap.Create;
  try
    temp.PixelFormat := pf32bit;
    temp.SetSize(w, h);
    temp.Canvas.CopyRect(Rect(0, 0, w, h), ASource, ARect);
    img := temp.CreateIntfImage;
    try
      for y := 0 to h - 1 do
      begin
        row := PByte(img.GetDataLineStart(y));
        for x := 0 to w - 1 do
        begin
          row[x * 4]     := (row[x * 4] * (255 - AAlpha) + hb * AAlpha) div 255;
          row[x * 4 + 1] := (row[x * 4 + 1] * (255 - AAlpha) + hg * AAlpha) div 255;
          row[x * 4 + 2] := (row[x * 4 + 2] * (255 - AAlpha) + hr * AAlpha) div 255;
        end;
      end;
      temp.LoadFromIntfImage(img);
    finally
      img.Free;
    end;

    ADest.Draw(ARect.Left + ADestOffset.X, ARect.Top + ADestOffset.Y, temp);
  finally
    temp.Free;
  end;
end;

procedure TPdfViewer.DrawPageSelection(AItem: TPdfTextPageItem; ASource: TBitmap; AStart, ACount: Integer);
var
  page: TPdfPage;
  scale: Double;
  selStart, selCount, idx, n, i, j: Integer;
  ci: TPdfCharInfo;
  baseY, ascent, descent, extTop, extBottom: Double;
  px: array of TRect;
  band: TRect;
  tmp: TRect;
begin
  page := AItem.FTextPage.Page;
  scale := FLayout.PageScale(AItem.FPageIndex);
  selStart := AStart;
  selCount := ACount;
  SetLength(px, selCount);
  n := 0;
  for idx := selStart to selStart + selCount - 1 do
  begin
    ci := AItem.FTextPage.Characters[idx];
    if (ci.Bounds.Right <= ci.Bounds.Left) and (ci.Bounds.Top <= ci.Bounds.Bottom) then
      continue;
    baseY := AItem.FTextPage.GetCharBaselineY(idx);
    if AItem.LineMetricFor(ci.FontSize, ascent, descent) then
    begin
      extTop := baseY + ascent;
      extBottom := baseY - descent;
    end
    else
    begin
      extTop := ci.Bounds.Top; // should not happen - fall back to this character's own ink box
      extBottom := ci.Bounds.Bottom;
    end;
    px[n].Left := Round(ci.Bounds.Left * scale);
    px[n].Right := Round(ci.Bounds.Right * scale);
    px[n].Top := Round((page.Height - extTop) * scale);
    px[n].Bottom := Round((page.Height - extBottom) * scale);
    Inc(n);
  end;
  if n = 0 then
    exit;
  for i := 1 to n - 1 do
  begin
    tmp := px[i];
    j := i;
    while (j > 0) and (px[j - 1].Top > tmp.Top) do
    begin
      px[j] := px[j - 1];
      Dec(j);
    end;
    px[j] := tmp;
  end;
  i := 0;
  while i < n do
  begin
    band := px[i];
    j := i + 1;
    while (j < n) and (px[j].Top <= band.Bottom) do
    begin
      if px[j].Top < band.Top then
        band.Top := px[j].Top;
      if px[j].Bottom > band.Bottom then
        band.Bottom := px[j].Bottom;
      if px[j].Left < band.Left then
        band.Left := px[j].Left;
      if px[j].Right > band.Right then
        band.Right := px[j].Right;
      Inc(j);
    end;
    band.Left := band.Left - SELECTION_SIDE_MARGIN_PX;
    band.Right := band.Right + SELECTION_SIDE_MARGIN_PX;
    band.Bottom := band.Bottom + SELECTION_SIDE_MARGIN_PX;
    AlphaBlendRect(ASource.Canvas, FPaintBox.Canvas, band, FLayout.PageOrigin(AItem.FPageIndex), FSelectionColor, FSelectionAlpha);
    i := j;
  end;
end;

procedure TPdfViewer.DrawSelectionHighlight;
var
  first, last, p, startIdx, count: Integer;
  selStart, selEnd: TPdfTextPos;
  source: TBitmap;
  item: TPdfTextPageItem;
begin
  if not HasSelection or not FLayout.VisiblePages(first, last) then
    exit;
  OrderedSelection(selStart, selEnd);
  if first < selStart.PageIndex then
    first := selStart.PageIndex;
  if last > selEnd.PageIndex then
    last := selEnd.PageIndex;
  for p := first to last do
  begin
    // Pages without a current bitmap are skipped before their text is loaded.
    source := FLayout.SelectionSourceBitmap(p);
    if source = nil then
      continue;
    item := EnsureTextPage(p);
    if (item <> nil) and SelectionRangeOnPage(p, item.FCharCount, startIdx, count) then
      DrawPageSelection(item, source, startIdx, count);
  end;
end;

function TPdfViewer.HasSelection: Boolean;
begin
  Result := FSelAnchor.PageIndex >= 0;
end;

procedure TPdfViewer.OrderedSelection(out AStart, AEnd: TPdfTextPos);
begin
  if (FSelFocus.PageIndex < FSelAnchor.PageIndex) or
     ((FSelFocus.PageIndex = FSelAnchor.PageIndex) and (FSelFocus.CharIndex < FSelAnchor.CharIndex)) then
  begin
    AStart := FSelFocus;
    AEnd := FSelAnchor;
  end
  else
  begin
    AStart := FSelAnchor;
    AEnd := FSelFocus;
  end;
end;

function TPdfViewer.SelectionRangeOnPage(APageIndex, ACharCount: Integer; out AStart, ACount: Integer): Boolean;
var
  selStart, selEnd: TPdfTextPos;
  last: Integer;
begin
  AStart := 0;
  ACount := 0;
  Result := False;
  if not HasSelection or (ACharCount <= 0) then
    exit;
  OrderedSelection(selStart, selEnd);
  if (APageIndex < selStart.PageIndex) or (APageIndex > selEnd.PageIndex) then
    exit;
  if APageIndex = selStart.PageIndex then
    AStart := selStart.CharIndex;
  last := ACharCount - 1;
  if (APageIndex = selEnd.PageIndex) and (selEnd.CharIndex < last) then
    last := selEnd.CharIndex;
  if (AStart >= ACharCount) or (last < AStart) then
    exit;
  ACount := last - AStart + 1;
  Result := True;
end;

procedure TPdfViewer.SelectWordOrLine(AItem: TPdfTextPageItem; ACharIndex: Integer; ALine: Boolean);
var
  sel: TPdfSelection;
begin
  sel := TPdfSelection.Create(AItem.FTextPage);
  try
    if ALine then
      sel.SelectLine(ACharIndex)
    else
      sel.SelectWord(ACharIndex);
    if sel.IsEmpty then
      ClearSelection
    else
    begin
      FSelAnchor := TextPos(AItem.FPageIndex, sel.StartIndex);
      FSelFocus := TextPos(AItem.FPageIndex, sel.StartIndex + sel.Count - 1);
    end;
  finally
    sel.Free;
  end;
end;

function TPdfViewer.DeviceToPagePoint(APageIndex, AX, AY: Integer; out APdfX, APdfY: Double): Boolean;
var
  scale: Double;
  origin: TPoint;
begin
  Result := False;
  if (FDocument = nil) or (APageIndex < 0) or (APageIndex >= FDocument.PageCount) then
    exit;
  scale := FLayout.PageScale(APageIndex);
  if scale <= 0 then
    exit;
  origin := FLayout.PageOrigin(APageIndex);
  APdfX := (AX - origin.X) / scale;
  APdfY := FDocument.PageSizes[APageIndex].Height - ((AY - origin.Y) / scale);
  Result := True;
end;

function TPdfViewer.PageRectToClient(const APdfRect: TRectF): TRect;
begin
  Result := PageRectToClient(FPageIndex, APdfRect);
end;

function TPdfViewer.PageRectToClient(APageIndex: Integer; const APdfRect: TRectF): TRect;
var
  pageHeight: Double;
  scale: Double;
  origin: TPoint;
begin
  Result := Rect(0, 0, 0, 0);
  if (FDocument = nil) or (APageIndex < 0) or (APageIndex >= FDocument.PageCount) then
    exit;
  pageHeight := FDocument.PageSizes[APageIndex].Height;
  scale := FLayout.PageScale(APageIndex);
  origin := FLayout.PageOrigin(APageIndex);
  Result.Left := origin.X + Round(APdfRect.Left * scale);
  Result.Right := origin.X + Round(APdfRect.Right * scale);
  Result.Top := origin.Y + Round((pageHeight - APdfRect.Top) * scale);
  Result.Bottom := origin.Y + Round((pageHeight - APdfRect.Bottom) * scale);
end;

procedure TPdfViewer.PaintBoxMouseDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
var
  pdfX, pdfY: Double;
  item: TPdfTextPageItem;
  charIdx: Integer;
  linkIdx: Integer;
  now: QWord;
  clickCount: Integer;
  pageIdx: Integer;
begin
  SetFocus;
  if FDocument = nil then
    exit;
  pageIdx := FLayout.PageAtPoint(X, Y);
  if Button = mbLeft then
  begin
    now := GetTickCount64;
    if (now - FLastClickTime) < DOUBLE_CLICK_MS then
      clickCount := FLastClickCount + 1
    else
      clickCount := 1;
    FLastClickTime := now;
    FLastClickCount := clickCount;
    { Link hit-testing takes priority over text selection. }
    if DeviceToPagePoint(pageIdx, X, Y, pdfX, pdfY) then
    begin
      linkIdx := LinkIndexAtPoint(pageIdx, pdfX, pdfY);
      if linkIdx >= 0 then
      begin
        if Assigned(FOnLinkClick) then
          FOnLinkClick(Self, FLinkList[linkIdx]);
        exit;
      end;
    end;
    if not FAllowTextSelection then
      exit;
    if pageIdx < 0 then
    begin
      ClearSelection;
      exit;
    end;
    item := EnsureTextPage(pageIdx);
    if item = nil then
      exit;
    if not DeviceToPagePoint(pageIdx, X, Y, pdfX, pdfY) then
      exit;
    charIdx := item.FTextPage.CharIndexAtPos(pdfX, pdfY);
    if charIdx < 0 then
    begin
      ClearSelection;
      exit;
    end;
    FPageTexts.Clear;
    case clickCount of
      2: SelectWordOrLine(item, charIdx, False);
      3: begin
           SelectWordOrLine(item, charIdx, True);
           FLastClickCount := 0;
         end;
    else
    begin
      FSelAnchor := TextPos(pageIdx, charIdx);
      FSelFocus := FSelAnchor;
      FSelecting := True;
      FLastMouse := Point(X, Y);
    end;
    end;
    FPaintBox.Invalidate;
    if Assigned(FOnTextSelected) then
      FOnTextSelected(Self);
  end;
end;

{ AForce bypasses the throttles below - used only by PaintBoxMouseUp, so the
  selection always ends exactly where the mouse was released. }
procedure TPdfViewer.ExtendSelectionTo(AX, AY: Integer; AForce: Boolean);
var
  pdfX, pdfY: Double;
  item: TPdfTextPageItem;
  pageIdx, position, charIdx: Integer;
  focus: TPdfTextPos;
  now: QWord;
begin
  if not HasSelection or (FDocument = nil) then
    exit;
  now := GetTickCount64;
  if not AForce and ((now - FLastHitTest) < SELECT_HITTEST_MS) then
    exit;
  FLastHitTest := now;
  if FViewMode = vmContinuous then
  begin
    if AY < 0 then
      AY := 0;
    if AY >= FPaintBox.Height then
      AY := FPaintBox.Height - 1;
    pageIdx := FLayout.PageNearY(AY, position);
  end
  else
  begin
    pageIdx := FSelAnchor.PageIndex;
    position := 0;
  end;
  if pageIdx < 0 then
    exit;
  if position < 0 then
    focus := TextPos(pageIdx, 0)
  else if position > 0 then
  begin
    // In the gap below pageIdx: the end of that page going down, the start of the next one going up.
    if pageIdx >= FSelAnchor.PageIndex then
      focus := TextPos(pageIdx, MaxInt)
    else
      focus := TextPos(pageIdx + 1, 0);
  end
  else
  begin
    if AForce then
      FDocument.Lock.Enter
    else if not FDocument.Lock.TryEnter then
      exit;
    try
      item := EnsureTextPage(pageIdx);
      if (item = nil) or not DeviceToPagePoint(pageIdx, AX, AY, pdfX, pdfY) then
        exit;
      charIdx := item.FTextPage.CharIndexAtPos(pdfX, pdfY);
    finally
      FDocument.Lock.Leave;
    end;
    if charIdx < 0 then
      exit;
    focus := TextPos(pageIdx, charIdx);
  end;
  if (focus.PageIndex = FSelFocus.PageIndex) and (focus.CharIndex = FSelFocus.CharIndex) then
    exit;
  FSelFocus := focus;
  if AForce or ((now - FLastRedraw) >= SELECT_REDRAW_MS) then
  begin
    FLastRedraw := now;
    FPaintBox.Invalidate;
  end;
  if Assigned(FOnTextSelected) then
    FOnTextSelected(Self);
end;

procedure TPdfViewer.AutoScrollTimerTick(Sender: TObject);
var
  dy: Integer;
begin
  dy := 0;
  if FLastMouse.Y < 0 then
    dy := FLastMouse.Y
  else if FLastMouse.Y >= FPaintBox.Height then
    dy := FLastMouse.Y - FPaintBox.Height + 1;
  if not FSelecting or (FViewMode <> vmContinuous) or (dy = 0) then
  begin
    FAutoScrollTimer.Enabled := False;
    exit;
  end;
  FLayout.ScrollContentBy(0, dy);
  ExtendSelectionTo(FLastMouse.X, FLastMouse.Y, False);
end;

procedure TPdfViewer.PaintBoxMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Integer);
var
  pdfX, pdfY: Double;
  linkIdx, pageIdx: Integer;
begin
  if FSelecting then
  begin
    FLastMouse := Point(X, Y);
    ExtendSelectionTo(X, Y, False);
    if FViewMode = vmContinuous then
      FAutoScrollTimer.Enabled := (Y < 0) or (Y >= FPaintBox.Height);
  end;
  if FDocument = nil then
    exit;
  pageIdx := FLayout.PageAtPoint(X, Y);
  if (pageIdx <> FLinkListPageIndex) and (FHoveredLinkIndex >= 0) then
  begin
    // FLinkList is about to be rebuilt for another page.
    if Assigned(FOnLinkLeave) then
      FOnLinkLeave(Self, FLinkList[FHoveredLinkIndex]);
    FHoveredLinkIndex := -1;
    FPaintBox.Invalidate;
  end;
  if DeviceToPagePoint(pageIdx, X, Y, pdfX, pdfY) then
    linkIdx := LinkIndexAtPoint(pageIdx, pdfX, pdfY)
  else
    linkIdx := -1;
  if linkIdx = FHoveredLinkIndex then
    exit;
  if FHoveredLinkIndex >= 0 then
    if Assigned(FOnLinkLeave) then
      FOnLinkLeave(Self, FLinkList[FHoveredLinkIndex]);
  FHoveredLinkIndex := linkIdx;
  if FHoveredLinkIndex >= 0 then
    if Assigned(FOnLinkEnter) then
      FOnLinkEnter(Self, FLinkList[FHoveredLinkIndex]);
  FPaintBox.Invalidate;
end;

{ FPaintBox has no window handle of its own (TGraphicControl), so mouse moves
  stop reaching PaintBoxMouseMove the instant the pointer leaves it - without
  this, an OnLinkEnter could go unmatched by an OnLinkLeave. }
procedure TPdfViewer.PaintBoxMouseLeave(Sender: TObject);
begin
  if FHoveredLinkIndex < 0 then
    exit;
  if Assigned(FOnLinkLeave) then
    FOnLinkLeave(Self, FLinkList[FHoveredLinkIndex]);
  FHoveredLinkIndex := -1;
  FPaintBox.Invalidate;
end;

procedure TPdfViewer.PaintBoxMouseUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
begin
  if FSelecting then
  begin
    FAutoScrollTimer.Enabled := False;
    ExtendSelectionTo(X, Y, True);
    FSelecting := False;
  end;
  FPaintBox.Invalidate;
end;

procedure TPdfViewer.KeyDown(var Key: Word; Shift: TShiftState);
begin
  inherited KeyDown(Key, Shift);
  if ssCtrl in Shift then
  begin
    if Key = Ord('A') then
    begin
      SelectAll;
      Key := 0;
    end
    else if Key = Ord('C') then
    begin
      CopySelectionToClipboard;
      Key := 0;
    end;
  end;
  if Key <> 0 then
    FLayout.KeyDown(Key, Shift);
end;

procedure TPdfViewer.ZoomToFitWidth;
var
  newZoom: Double;
begin
  if FDocument = nil then
    exit;
  if FLayout.FitZoom(zmFitWidth, newZoom) then
    Zoom := newZoom;
  FZoomMode := zmFitWidth;
end;

procedure TPdfViewer.ZoomToFitHeight;
var
  newZoom: Double;
begin
  if FDocument = nil then
    exit;
  if FLayout.FitZoom(zmFitHeight, newZoom) then
    Zoom := newZoom;
  FZoomMode := zmFitHeight;
  if not FResizing then
    FLayout.PageReselected;
end;

procedure TPdfViewer.ZoomToFitPage;
var
  newZoom: Double;
begin
  if FDocument = nil then
    exit;
  if FLayout.FitZoom(zmFitPage, newZoom) then
    Zoom := newZoom;
  FZoomMode := zmFitPage;
  if not FResizing then
    FLayout.PageReselected;
end;

procedure TPdfViewer.ZoomToActualSize;
begin
  Zoom := 1.0;
end;

procedure TPdfViewer.ZoomIn(AStep: Double = 0.25);
begin
  Zoom := FZoom + AStep;
end;

procedure TPdfViewer.ZoomOut(AStep: Double = 0.25);
begin
  Zoom := FZoom - AStep;
end;

procedure TPdfViewer.GotoPage(AIndex: Integer);
begin
  PageIndex := AIndex;
end;

procedure TPdfViewer.GotoBookmark(ABookmark: TPdfBookmark);
var
  page: TPdfPage;
  pixelY: Integer;
begin
  if (ABookmark = nil) or (ABookmark.PageIndex < 0) then
    exit;
  PageIndex := ABookmark.PageIndex;
  if FDocument = nil then
    exit;
  if ABookmark.PageY <= 0 then // 0 (no vertical position set) means "top", not "scroll to raw 0"
    exit;
  page := FDocument.Pages[FPageIndex];
  pixelY := Round((page.Height - ABookmark.PageY) * FLayout.PageScale(FPageIndex));
  if pixelY < 0 then
    pixelY := 0;
  FLayout.ScrollToPageY(FPageIndex, pixelY);
end;

procedure TPdfViewer.RefreshPage;
begin
  if FDocument = nil then
    exit;
  ClearSelection;
  FHoveredLinkIndex := -1;
  FTextPages.Clear;
  // -1 never matches a real page index, forcing the link and render caches to rebuild on next use.
  FLinkListPageIndex := -1;
  if FWorker <> nil then
    FWorker.DiscardRenders;
  FLayout.InvalidateRenders;
  FLayout.UpdateLayout;
  FPaintBox.Invalidate;
end;

procedure TPdfViewer.CopySelectionToClipboard;
var
  s: String;
begin
  s := GetSelectedText;
  if s <> '' then
    Clipboard.AsText := s;
end;

procedure TPdfViewer.SelectAll;
begin
  if (FDocument = nil) or (FPageIndex < 0) or (FPageIndex >= FDocument.PageCount) then
    exit;
  if FViewMode = vmContinuous then
  begin
    FSelAnchor := TextPos(0, 0);
    FSelFocus := TextPos(FDocument.PageCount - 1, MaxInt);
  end
  else
  begin
    FSelAnchor := TextPos(FPageIndex, 0);
    FSelFocus := TextPos(FPageIndex, MaxInt);
  end;
  FPaintBox.Invalidate;
  if Assigned(FOnTextSelected) then
    FOnTextSelected(Self);
end;

procedure TPdfViewer.SelectTextRange(AStartIndex, ACount: Integer);
var
  bounds: TRectF;
  pixelY: Integer;
  item: TPdfTextPageItem;
begin
  item := EnsureTextPage(FPageIndex);
  if item = nil then
    raise EPdfiumError.Create('SelectTextRange: no document/page loaded.');
  if (AStartIndex < 0) or (ACount <= 0) or (AStartIndex + ACount > item.FCharCount) then
    raise EPdfiumError.Create(Format('SelectTextRange: range %d..%d is out of bounds for page %d (0..%d characters).',
      [AStartIndex, AStartIndex + ACount - 1, FPageIndex, item.FCharCount]));
  FSelAnchor := TextPos(FPageIndex, AStartIndex);
  FSelFocus := TextPos(FPageIndex, AStartIndex + ACount - 1);
  { Scroll so the top of the match is visible, the same PDF-space -> scrollbar
    pixel conversion GotoBookmark uses. }
  bounds := item.FTextPage.BoundsForRange(AStartIndex, ACount);
  pixelY := Round((item.FPage.Height - bounds.Top) * FLayout.PageScale(FPageIndex));
  if pixelY < 0 then
    pixelY := 0;
  FPaintBox.Invalidate;
  if Assigned(FOnTextSelected) then
    FOnTextSelected(Self);
  FLayout.ScrollToPageY(FPageIndex, pixelY);
end;

procedure TPdfViewer.ClearSelection;
begin
  FSelAnchor := TextPos(-1, 0);
  FSelFocus := FSelAnchor;
  if FAutoScrollTimer <> nil then
    FAutoScrollTimer.Enabled := False;
  if FPageTexts <> nil then
    FPageTexts.Clear;
  if FPaintBox <> nil then
    FPaintBox.Invalidate;
end;

procedure Register;
begin
  RegisterComponents('PDFium', [TPdfViewer]);
end;

initialization
  {$I pdfium4laz.lrs}

end.
