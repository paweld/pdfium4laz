unit PdfiumPdfA;

{$mode objfpc}{$H+}{$inline on}

{ Minimal COS (PDF object) layer used for PDF/A-3 support. It only reads
  files written by PDFium's own FPDF_SaveAsCopy (classic xref table, no
  object streams) - callers always normalize through PDFium first. }

interface

uses
  Classes, SysUtils, fgl, PdfiumLib;

type
  TPdfAFRelationship = (afrUnspecified, afrSource, afrData, afrAlternative, afrSupplement, afrEncryptedPayload,
    afrFormData, afrSchema);

  TPdfAFMetaItem = class
  public
    HasRelationship: Boolean;
    Relationship: TPdfAFRelationship;
    MimeType: String;
    Language: String;
    Deleted: Boolean;
  end;

  { Attachment values PDFium cannot write itself, keyed by attachment name;
    DocumentLanguage is the catalog /Lang for PDFium builds without
    FPDFCatalog_SetLanguage. }
  TPdfAFMetaList = class(specialize TFPGMapObject<String, TPdfAFMetaItem>)
  public
    DocumentLanguage: String;
    constructor Create;
    function Lookup(const AName: String): TPdfAFMetaItem;
    function Obtain(const AName: String): TPdfAFMetaItem;
    function HasOverrides: Boolean;
  end;

  TPdfLanguageInfo = record
    Code: String;
    Name: String;
  end;

  { PDF/A-3 conformance level, ordered by increasing requirements. }
  TPdfA3Conformance = (pdfaNone, pdfa3b, pdfa3u, pdfa3a);

  TCosKind = (ckNull, ckBool, ckNumber, ckString, ckName, ckArray, ckDict, ckStream, ckRef);

  TCosObject = class;
  TCosObjectList = specialize TFPGObjectList<TCosObject>;
  TCosIntList = specialize TFPGList<Integer>;
  TCosInt64List = specialize TFPGList<Int64>;
  TCosObjectRefList = specialize TFPGList<TCosObject>;

  TCosObject = class
  private
    FKind: TCosKind;
    FValue: String;
    FHex: Boolean;
    FRefNum: Integer;
    FItems: TCosObjectList;
    FKeys: TStringList;
    FData: String;
    function GetCount: Integer;
    function GetItem(AIndex: Integer): TCosObject;
    function GetKey(AIndex: Integer): String;
  public
    constructor Create(AKind: TCosKind);
    destructor Destroy; override;
    class function NewNull: TCosObject;
    class function NewBool(AValue: Boolean): TCosObject;
    class function NewInteger(AValue: Int64): TCosObject;
    class function NewName(const AValue: String): TCosObject;
    class function NewString(const AValue: String; AHex: Boolean = False): TCosObject;
    class function NewTextString(const AValue: UnicodeString): TCosObject;
    class function NewArray: TCosObject;
    class function NewDict: TCosObject;
    class function NewRef(ANum: Integer): TCosObject;
    function Clone: TCosObject;
    function IsDict: Boolean;
    function IsInteger: Boolean;
    function AsInteger: Int64;
    function AsText: UnicodeString;
    procedure Add(AObj: TCosObject);
    procedure Delete(AIndex: Integer);
    function Get(const AKey: String): TCosObject;
    procedure Put(const AKey: String; AObj: TCosObject);
    procedure Remove(const AKey: String);
    property Kind: TCosKind read FKind;
    property Value: String read FValue;
    property RefNum: Integer read FRefNum;
    property Data: String read FData write FData;
    property Count: Integer read GetCount;
    property Items[AIndex: Integer]: TCosObject read GetItem;
    property Keys[AIndex: Integer]: String read GetKey;
  end;

  TCosDocument = class
  private
    FData: String;
    FVersion: String;
    FOffsets: TCosInt64List;
    FObjects: TCosObjectRefList;
    FTrailer: TCosObject;
    procedure EnsureSize(ANum: Integer);
    procedure SkipWhite(var APos: SizeInt);
    function ReadRegular(var APos: SizeInt): String;
    function ParseLiteral(var APos: SizeInt): String;
    function ParseHex(var APos: SizeInt): String;
    function ParseName(var APos: SizeInt): String;
    function ParseValue(var APos: SizeInt): TCosObject;
    function ParseIndirect(ANum: Integer): TCosObject;
    procedure ParseXref;
  public
    constructor Create;
    destructor Destroy; override;
    procedure LoadFromStream(AStream: TStream);
    { Writes every object reachable from the trailer; references to objects in
      AExcluded (may be nil) are written as null. }
    procedure SaveToStream(ADest: TStream; AExcluded: TBits = nil);
    function ObjectCount: Integer;
    function GetObject(ANum: Integer): TCosObject;
    procedure SetObject(ANum: Integer; AObj: TCosObject);
    function AddObject(AObj: TCosObject): Integer;
    function Resolve(AObj: TCosObject): TCosObject;
    function Catalog: TCosObject;
    function CollectReachable(ARoot: TCosObject): TBits;
    property Trailer: TCosObject read FTrailer;
    property Version: String read FVersion write FVersion;
  end;

{ Conformance level declared in the XMP metadata (pdfaid part 3) and
  confirmed by the structural prerequisites: no encryption and a PDF/A output
  intent for every level, plus tagging and a structure tree for 3a. The
  Unicode mapping of 3u is not verified. Not a full veraPDF-style
  validation of the content. }
function CosCheckPdfA3(ADoc: TCosDocument; out AReason: String): TPdfA3Conformance;
{ True if every font used by the pages (including form XObjects, tiling
  patterns, soft masks, Type3 glyph resources and annotation appearances)
  has an embedded font program; Type3 fonts count as embedded. }
function CosCheckFontsEmbedded(ADoc: TCosDocument; out AReason: String): Boolean;
{ True if every font used (same places as CosCheckFontsEmbedded) maps its
  character codes to Unicode per ISO 32000-1 9.10.2: a /ToUnicode CMap, a
  standard encoding, /Differences or an embedded Type1 built-in encoding
  with Adobe Glyph List names (simple fonts), or a predefined non-Identity
  CMap of an Adobe CJK collection (Type0). The values inside a /ToUnicode
  CMap are not checked. }
function CosCheckUnicodeMapping(ADoc: TCosDocument; out AReason: String): Boolean;
{ Completes embedded files (AFRelationship, F/UF, Subtype, ModDate), the
  catalog /AF array, updates Info ModDate together with the XMP dates and
  declares ALevel in the XMP pdfaid:conformance. }
procedure CosApplyPdfA3(ADoc: TCosDocument; AMeta: TPdfAFMetaList; ANow: TDateTime; ALevel: TPdfA3Conformance);
{ Writes only the explicitly set AFRelationship / Subtype values. }
procedure CosApplyAttachmentMeta(ADoc: TCosDocument; AMeta: TPdfAFMetaList);
{ Removes the PDF/A identification (pdfaid:part/conformance/amd/rev) from the
  XMP metadata; True if anything was removed. }
function CosRemovePdfAIdentification(ADoc: TCosDocument): Boolean;
{ /AFRelationship of the embedded file named AName (EmbeddedFiles name tree);
  False if there is no such file or it has no relationship. }
function CosFindAFRelationship(ADoc: TCosDocument; const AName: String; out AValue: TPdfAFRelationship): Boolean;
{ Copies the PDF in ASource (written by PDFium) to ADest, without its PDF/A
  identification if it has one - otherwise byte for byte. }
procedure PdfCopyWithoutPdfAIdentification(ASource: TMemoryStream; ADest: TStream);
{ Keeps only APages (0-based, no duplicates) in that order, pruning the
  structure tree, outline, destinations and form fields. AExcluded receives
  the removed page objects. }
procedure CosSplit(ADoc: TCosDocument; const APages: array of Integer; AExcluded: TBits);
{ Appends all pages of AOthers to ATarget, merging the structure trees,
  outlines, embedded files, /AF, form fields and page labels. }
procedure CosMerge(ATarget: TCosDocument; const AOthers: array of TCosDocument);

const
  PDFA3_CONFORMANCE_NAMES: array[TPdfA3Conformance] of String = ('none', 'PDF/A-3b', 'PDF/A-3u', 'PDF/A-3a');
  { Common language tags in canonical form, sorted by Code - any other valid
    RFC 3066 tag is accepted as well. }
  PDF_LANGUAGES: array[0..62] of TPdfLanguageInfo = (
    (Code: 'ar'; Name: 'Arabic'),
    (Code: 'ar-SA'; Name: 'Arabic (Saudi Arabia)'),
    (Code: 'bg-BG'; Name: 'Bulgarian (Bulgaria)'),
    (Code: 'ca-ES'; Name: 'Catalan (Spain)'),
    (Code: 'cs-CZ'; Name: 'Czech (Czech Republic)'),
    (Code: 'da-DK'; Name: 'Danish (Denmark)'),
    (Code: 'de'; Name: 'German'),
    (Code: 'de-AT'; Name: 'German (Austria)'),
    (Code: 'de-CH'; Name: 'German (Switzerland)'),
    (Code: 'de-DE'; Name: 'German (Germany)'),
    (Code: 'el-GR'; Name: 'Greek (Greece)'),
    (Code: 'en'; Name: 'English'),
    (Code: 'en-AU'; Name: 'English (Australia)'),
    (Code: 'en-CA'; Name: 'English (Canada)'),
    (Code: 'en-GB'; Name: 'English (United Kingdom)'),
    (Code: 'en-IE'; Name: 'English (Ireland)'),
    (Code: 'en-US'; Name: 'English (United States)'),
    (Code: 'es'; Name: 'Spanish'),
    (Code: 'es-ES'; Name: 'Spanish (Spain)'),
    (Code: 'es-MX'; Name: 'Spanish (Mexico)'),
    (Code: 'et-EE'; Name: 'Estonian (Estonia)'),
    (Code: 'fi-FI'; Name: 'Finnish (Finland)'),
    (Code: 'fr'; Name: 'French'),
    (Code: 'fr-BE'; Name: 'French (Belgium)'),
    (Code: 'fr-CA'; Name: 'French (Canada)'),
    (Code: 'fr-CH'; Name: 'French (Switzerland)'),
    (Code: 'fr-FR'; Name: 'French (France)'),
    (Code: 'ga-IE'; Name: 'Irish (Ireland)'),
    (Code: 'he-IL'; Name: 'Hebrew (Israel)'),
    (Code: 'hi-IN'; Name: 'Hindi (India)'),
    (Code: 'hr-HR'; Name: 'Croatian (Croatia)'),
    (Code: 'hu-HU'; Name: 'Hungarian (Hungary)'),
    (Code: 'is-IS'; Name: 'Icelandic (Iceland)'),
    (Code: 'it'; Name: 'Italian'),
    (Code: 'it-CH'; Name: 'Italian (Switzerland)'),
    (Code: 'it-IT'; Name: 'Italian (Italy)'),
    (Code: 'ja-JP'; Name: 'Japanese (Japan)'),
    (Code: 'ko-KR'; Name: 'Korean (Korea)'),
    (Code: 'lt-LT'; Name: 'Lithuanian (Lithuania)'),
    (Code: 'lv-LV'; Name: 'Latvian (Latvia)'),
    (Code: 'mt-MT'; Name: 'Maltese (Malta)'),
    (Code: 'nb-NO'; Name: 'Norwegian Bokmal (Norway)'),
    (Code: 'nl'; Name: 'Dutch'),
    (Code: 'nl-BE'; Name: 'Dutch (Belgium)'),
    (Code: 'nl-NL'; Name: 'Dutch (Netherlands)'),
    (Code: 'pl'; Name: 'Polish'),
    (Code: 'pl-PL'; Name: 'Polish (Poland)'),
    (Code: 'pt'; Name: 'Portuguese'),
    (Code: 'pt-BR'; Name: 'Portuguese (Brazil)'),
    (Code: 'pt-PT'; Name: 'Portuguese (Portugal)'),
    (Code: 'ro-RO'; Name: 'Romanian (Romania)'),
    (Code: 'ru-RU'; Name: 'Russian (Russia)'),
    (Code: 'sk-SK'; Name: 'Slovak (Slovakia)'),
    (Code: 'sl-SI'; Name: 'Slovenian (Slovenia)'),
    (Code: 'sq-AL'; Name: 'Albanian (Albania)'),
    (Code: 'sr-RS'; Name: 'Serbian (Serbia)'),
    (Code: 'sv-SE'; Name: 'Swedish (Sweden)'),
    (Code: 'th-TH'; Name: 'Thai (Thailand)'),
    (Code: 'tr-TR'; Name: 'Turkish (Turkey)'),
    (Code: 'uk-UA'; Name: 'Ukrainian (Ukraine)'),
    (Code: 'vi-VN'; Name: 'Vietnamese (Vietnam)'),
    (Code: 'zh-CN'; Name: 'Chinese (China)'),
    (Code: 'zh-TW'; Name: 'Chinese (Taiwan)')
  );

function PdfAFRelationshipName(AValue: TPdfAFRelationship): String;
{ Canonical form of a language tag: language lower case, 2-letter region upper
  case, 4-letter script title case, "_" accepted as separator ("EN_gb" ->
  "en-GB"); '' if AValue is not a valid tag. }
function PdfNormalizeLanguage(const AValue: String): String;
{ Index into PDF_LANGUAGES (any case / separator), -1 if not listed. }
function PdfFindLanguage(const AValue: String): Integer;
function PdfMimeTypeFromFileName(const AFileName: String): String;
{ RFC 3066 language tag, e.g. "pl", "pl-PL", "en-GB". }
function PdfIsValidLanguageTag(const AValue: String): Boolean;
{ Removes ISO 32000 language escape sequences (U+001B..U+001B) from a text string. }
function PdfStripLanguageEscapes(const AValue: UnicodeString): UnicodeString;
{ Language of the first escape sequence in a text string ("pl", "pl-PL"), or ''. }
function PdfLanguageFromEscapes(const AValue: UnicodeString): String;

implementation

uses
  StrUtils, zstream, md5, PostScriptUnicode;

const
  NS_PDFAID = 'http://www.aiim.org/pdfa/ns/id/';
  NS_XMP = 'http://ns.adobe.com/xap/1.0/';
  NS_RDF = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#';
  AF_RELATIONSHIP_NAMES: array[TPdfAFRelationship] of String = ('Unspecified', 'Source', 'Data', 'Alternative',
    'Supplement', 'EncryptedPayload', 'FormData', 'Schema');
  INHERITABLE_PAGE_KEYS: array[0..3] of String = ('Resources', 'MediaBox', 'CropBox', 'Rotate');
  MAX_DEPTH = 256;

function PdfAFRelationshipName(AValue: TPdfAFRelationship): String;
begin
  Result := AF_RELATIONSHIP_NAMES[AValue];
end;

function PdfMimeTypeFromFileName(const AFileName: String): String;
var
  ext: String;
begin
  ext := LowerCase(ExtractFileExt(AFileName));
  if ext = '.xml' then
    Result := 'text/xml'
  else if ext = '.pdf' then
    Result := 'application/pdf'
  else if ext = '.txt' then
    Result := 'text/plain'
  else if ext = '.csv' then
    Result := 'text/csv'
  else if (ext = '.htm') or (ext = '.html') then
    Result := 'text/html'
  else if ext = '.json' then
    Result := 'application/json'
  else if ext = '.png' then
    Result := 'image/png'
  else if (ext = '.jpg') or (ext = '.jpeg') then
    Result := 'image/jpeg'
  else if ext = '.gif' then
    Result := 'image/gif'
  else if (ext = '.tif') or (ext = '.tiff') then
    Result := 'image/tiff'
  else if ext = '.zip' then
    Result := 'application/zip'
  else if ext = '.docx' then
    Result := 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
  else if ext = '.xlsx' then
    Result := 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
  else if ext = '.odt' then
    Result := 'application/vnd.oasis.opendocument.text'
  else if ext = '.ods' then
    Result := 'application/vnd.oasis.opendocument.spreadsheet'
  else
    Result := 'application/octet-stream';
end;

function PdfIsValidLanguageTag(const AValue: String): Boolean;
var
  i, partLen: Integer;
begin
  Result := False;
  if (AValue = '') or (AValue[1] = '-') or (AValue[Length(AValue)] = '-') then
    exit;
  partLen := 0;
  for i := 1 to Length(AValue) do
  begin
    if AValue[i] = '-' then
    begin
      if partLen = 0 then
        exit;
      partLen := 0;
    end
    else if AValue[i] in ['a'..'z', 'A'..'Z', '0'..'9'] then
    begin
      Inc(partLen);
      if partLen > 8 then
        exit;
    end
    else
      exit;
  end;
  Result := True;
end;

function PdfNormalizeLanguage(const AValue: String): String;
var
  parts: TStringList;
  i: Integer;
  part: String;
begin
  Result := '';
  if not PdfIsValidLanguageTag(StringReplace(AValue, '_', '-', [rfReplaceAll])) then
    exit;
  parts := TStringList.Create;
  try
    parts.Delimiter := '-';
    parts.StrictDelimiter := True;
    parts.DelimitedText := StringReplace(AValue, '_', '-', [rfReplaceAll]);
    for i := 0 to parts.Count - 1 do
    begin
      part := LowerCase(parts[i]);
      if (i > 0) and (Length(part) = 2) then
        part := UpperCase(part)
      else if (i > 0) and (Length(part) = 4) and (part[1] in ['a'..'z']) then
        part := UpperCase(part[1]) + Copy(part, 2, 3);
      if i > 0 then
        Result := Result + '-';
      Result := Result + part;
    end;
  finally
    parts.Free;
  end;
end;

function PdfFindLanguage(const AValue: String): Integer;
var
  code: String;
  i: Integer;
begin
  Result := -1;
  code := PdfNormalizeLanguage(AValue);
  if code = '' then
    exit;
  for i := 0 to High(PDF_LANGUAGES) do
  begin
    if PDF_LANGUAGES[i].Code = code then
    begin
      Result := i;
      exit;
    end;
  end;
end;

function PdfStripLanguageEscapes(const AValue: UnicodeString): UnicodeString;
var
  i: Integer;
  inEscape: Boolean;
begin
  Result := '';
  inEscape := False;
  for i := 1 to Length(AValue) do
  begin
    if AValue[i] = #$001B then
      inEscape := not inEscape
    else if not inEscape then
      Result := Result + AValue[i];
  end;
end;

function PdfLanguageFromEscapes(const AValue: UnicodeString): String;
var
  p, q, i: Integer;
  bytes: String;
begin
  Result := '';
  p := Pos(#$001B, AValue);
  if p = 0 then
    exit;
  q := Pos(#$001B, Copy(AValue, p + 1, MaxInt));
  if q = 0 then
    exit;
  bytes := '';
  for i := p + 1 to p + q - 1 do
    bytes := bytes + Chr(Ord(AValue[i]) shr 8) + Chr(Ord(AValue[i]) and $FF);
  if Length(bytes) >= 2 then
    Result := LowerCase(Copy(bytes, 1, 2));
  if Length(bytes) >= 4 then
    Result := Result + '-' + UpperCase(Copy(bytes, 3, 2));
end;

{ UTF-16BE text string starting with the language escape sequence. }
function TextStringWithLanguage(const AText: UnicodeString; const ALanguage: String): String;
var
  i: Integer;
  code: String;
begin
  code := LowerCase(Copy(ALanguage, 1, 2));
  if Length(ALanguage) = 5 then
    code := code + UpperCase(Copy(ALanguage, 4, 2));
  Result := Chr($FE) + Chr($FF) + #0#27 + code + #0#27;
  for i := 1 to Length(AText) do
    Result := Result + Chr(Ord(AText[i]) shr 8) + Chr(Ord(AText[i]) and $FF);
end;

function InSet(ASet: TBits; ANum: Integer): Boolean;
begin
  Result := (ASet <> nil) and (ANum >= 0) and (ANum < ASet.Size) and ASet[ANum];
end;

procedure AddToSet(ASet: TBits; ANum: Integer);
begin
  if ANum >= ASet.Size then
    ASet.Size := ANum + 1;
  ASet[ANum] := True;
end;

{ TPdfAFMetaList }

constructor TPdfAFMetaList.Create;
begin
  inherited Create(True);
  Sorted := True;
end;

function TPdfAFMetaList.Lookup(const AName: String): TPdfAFMetaItem;
var
  idx: Integer;
begin
  Result := nil;
  if Find(AName, idx) then
    Result := Data[idx];
end;

function TPdfAFMetaList.Obtain(const AName: String): TPdfAFMetaItem;
begin
  Result := Lookup(AName);
  if Result <> nil then
    exit;
  Result := TPdfAFMetaItem.Create;
  Add(AName, Result);
end;

function TPdfAFMetaList.HasOverrides: Boolean;
var
  i: Integer;
begin
  Result := DocumentLanguage <> '';
  if Result then
    exit;
  for i := 0 to Count - 1 do
  begin
    if Data[i].HasRelationship or (Data[i].MimeType <> '') or (Data[i].Language <> '') then
    begin
      Result := True;
      exit;
    end;
  end;
end;

{ TCosObject }

constructor TCosObject.Create(AKind: TCosKind);
begin
  inherited Create;
  FKind := AKind;
  if AKind in [ckArray, ckDict, ckStream] then
    FItems := TCosObjectList.Create(True);
  if AKind in [ckDict, ckStream] then
  begin
    FKeys := TStringList.Create;
    FKeys.CaseSensitive := True;
  end;
end;

destructor TCosObject.Destroy;
begin
  FItems.Free;
  FKeys.Free;
  inherited Destroy;
end;

class function TCosObject.NewNull: TCosObject;
begin
  Result := TCosObject.Create(ckNull);
end;

class function TCosObject.NewBool(AValue: Boolean): TCosObject;
begin
  Result := TCosObject.Create(ckBool);
  if AValue then
    Result.FValue := 'true'
  else
    Result.FValue := 'false';
end;

class function TCosObject.NewInteger(AValue: Int64): TCosObject;
begin
  Result := TCosObject.Create(ckNumber);
  Result.FValue := IntToStr(AValue);
end;

class function TCosObject.NewName(const AValue: String): TCosObject;
begin
  Result := TCosObject.Create(ckName);
  Result.FValue := AValue;
end;

class function TCosObject.NewString(const AValue: String; AHex: Boolean): TCosObject;
begin
  Result := TCosObject.Create(ckString);
  Result.FValue := AValue;
  Result.FHex := AHex;
end;

class function TCosObject.NewTextString(const AValue: UnicodeString): TCosObject;
var
  i: Integer;
  ascii: Boolean;
  bytes: String;
begin
  ascii := True;
  for i := 1 to Length(AValue) do
  begin
    if Ord(AValue[i]) > 126 then
    begin
      ascii := False;
      break;
    end;
  end;
  if ascii then
  begin
    SetLength(bytes, Length(AValue));
    for i := 1 to Length(AValue) do
      bytes[i] := Chr(Ord(AValue[i]));
  end
  else
  begin
    SetLength(bytes, 2 + 2 * Length(AValue));
    bytes[1] := Chr($FE);
    bytes[2] := Chr($FF);
    for i := 1 to Length(AValue) do
    begin
      bytes[1 + 2 * i] := Chr(Ord(AValue[i]) shr 8);
      bytes[2 + 2 * i] := Chr(Ord(AValue[i]) and $FF);
    end;
  end;
  Result := NewString(bytes);
end;

class function TCosObject.NewArray: TCosObject;
begin
  Result := TCosObject.Create(ckArray);
end;

class function TCosObject.NewDict: TCosObject;
begin
  Result := TCosObject.Create(ckDict);
end;

class function TCosObject.NewRef(ANum: Integer): TCosObject;
begin
  Result := TCosObject.Create(ckRef);
  Result.FRefNum := ANum;
end;

function TCosObject.Clone: TCosObject;
var
  i: Integer;
begin
  Result := TCosObject.Create(FKind);
  Result.FValue := FValue;
  Result.FHex := FHex;
  Result.FRefNum := FRefNum;
  Result.FData := FData;
  if FItems <> nil then
  begin
    for i := 0 to FItems.Count - 1 do
      Result.FItems.Add(FItems[i].Clone);
  end;
  if FKeys <> nil then
    Result.FKeys.Assign(FKeys);
end;

function TCosObject.GetCount: Integer;
begin
  Result := 0;
  if FItems <> nil then
    Result := FItems.Count;
end;

function TCosObject.GetItem(AIndex: Integer): TCosObject;
begin
  Result := FItems[AIndex];
end;

function TCosObject.GetKey(AIndex: Integer): String;
begin
  Result := FKeys[AIndex];
end;

function TCosObject.IsDict: Boolean;
begin
  Result := FKind in [ckDict, ckStream];
end;

function TCosObject.IsInteger: Boolean;
var
  v: Int64;
  code: Integer;
begin
  Result := False;
  if FKind <> ckNumber then
    exit;
  Val(FValue, v, code);
  Result := code = 0;
end;

function TCosObject.AsInteger: Int64;
var
  code: Integer;
  d: Double;
begin
  Result := 0;
  if FKind <> ckNumber then
    exit;
  Val(FValue, Result, code);
  if code <> 0 then
  begin
    Val(FValue, d, code);
    if code = 0 then
      Result := Trunc(d)
    else
      Result := 0;
  end;
end;

function TCosObject.AsText: UnicodeString;
var
  i, n: Integer;
begin
  Result := '';
  if FKind <> ckString then
  begin
    if FKind = ckName then
      Result := UnicodeString(FValue);
    exit;
  end;
  if (Length(FValue) >= 2) and (FValue[1] = Chr($FE)) and (FValue[2] = Chr($FF)) then
  begin
    n := (Length(FValue) - 2) div 2;
    SetLength(Result, n);
    for i := 1 to n do
      Result[i] := WideChar((Ord(FValue[1 + 2 * i]) shl 8) or Ord(FValue[2 + 2 * i]));
  end
  else if (Length(FValue) >= 3) and (FValue[1] = Chr($EF)) and (FValue[2] = Chr($BB)) and (FValue[3] = Chr($BF)) then
    Result := UTF8Decode(Copy(FValue, 4, MaxInt))
  else
  begin
    SetLength(Result, Length(FValue));
    for i := 1 to Length(FValue) do
      Result[i] := WideChar(Ord(FValue[i]));
  end;
end;

procedure TCosObject.Add(AObj: TCosObject);
begin
  FItems.Add(AObj);
end;

procedure TCosObject.Delete(AIndex: Integer);
begin
  FItems.Delete(AIndex);
  if FKeys <> nil then
    FKeys.Delete(AIndex);
end;

function TCosObject.Get(const AKey: String): TCosObject;
var
  idx: Integer;
begin
  Result := nil;
  if FKeys = nil then
    exit;
  idx := FKeys.IndexOf(AKey);
  if idx >= 0 then
    Result := FItems[idx];
end;

procedure TCosObject.Put(const AKey: String; AObj: TCosObject);
var
  idx: Integer;
begin
  idx := FKeys.IndexOf(AKey);
  if idx >= 0 then
    FItems[idx] := AObj
  else
  begin
    FKeys.Add(AKey);
    FItems.Add(AObj);
  end;
end;

procedure TCosObject.Remove(const AKey: String);
var
  idx: Integer;
begin
  if FKeys = nil then
    exit;
  idx := FKeys.IndexOf(AKey);
  if idx >= 0 then
    Delete(idx);
end;

{ Serialization }

type
  TCosWriter = class
  private
    FBuffer: String;
    FLength: SizeInt;
  public
    procedure Emit(const AText: String);
    procedure EmitObject(AObj: TCosObject; AMap: TCosIntList; AExcluded: TBits);
    function Text: String;
  end;

procedure TCosWriter.Emit(const AText: String);
var
  n: SizeInt;
begin
  n := Length(AText);
  if n = 0 then
    exit;
  if FLength + n > Length(FBuffer) then
    SetLength(FBuffer, 2 * (FLength + n) + 256);
  Move(AText[1], FBuffer[FLength + 1], n);
  Inc(FLength, n);
end;

function TCosWriter.Text: String;
begin
  Result := Copy(FBuffer, 1, FLength);
end;

function EncodeName(const AName: String): String;
var
  i: Integer;
  c: Char;
begin
  Result := '/';
  for i := 1 to Length(AName) do
  begin
    c := AName[i];
    if (Ord(c) < 33) or (Ord(c) > 126) or (c in ['(', ')', '<', '>', '[', ']', '{', '}', '/', '%', '#']) then
      Result := Result + '#' + IntToHex(Ord(c), 2)
    else
      Result := Result + c;
  end;
end;

function EncodeString(const AValue: String; AHex: Boolean): String;
var
  i: Integer;
  c: Char;
begin
  if AHex then
  begin
    Result := '<';
    for i := 1 to Length(AValue) do
      Result := Result + IntToHex(Ord(AValue[i]), 2);
    Result := Result + '>';
    exit;
  end;
  Result := '(';
  for i := 1 to Length(AValue) do
  begin
    c := AValue[i];
    case c of
      '(', ')', '\': Result := Result + '\' + c;
      #13: Result := Result + '\r';
      #10: Result := Result + '\n';
    else
      Result := Result + c;
    end;
  end;
  Result := Result + ')';
end;

procedure TCosWriter.EmitObject(AObj: TCosObject; AMap: TCosIntList; AExcluded: TBits);
var
  i, target: Integer;
begin
  case AObj.Kind of
    ckNull: Emit('null');
    ckBool, ckNumber: Emit(AObj.FValue);
    ckName: Emit(EncodeName(AObj.FValue));
    ckString: Emit(EncodeString(AObj.FValue, AObj.FHex));
    ckRef:
      begin
        target := -1;
        if (AObj.FRefNum >= 0) and (AObj.FRefNum < AMap.Count) and not InSet(AExcluded, AObj.FRefNum) then
          target := AMap[AObj.FRefNum];
        if target > 0 then
          Emit(IntToStr(target) + ' 0 R')
        else
          Emit('null');
      end;
    ckArray:
      begin
        Emit('[');
        for i := 0 to AObj.Count - 1 do
        begin
          if i > 0 then
            Emit(' ');
          EmitObject(AObj.Items[i], AMap, AExcluded);
        end;
        Emit(']');
      end;
    ckDict, ckStream:
      begin
        Emit('<<');
        for i := 0 to AObj.Count - 1 do
        begin
          if (AObj.Kind = ckStream) and (AObj.Keys[i] = 'Length') then
            continue;
          Emit(EncodeName(AObj.Keys[i]));
          Emit(' ');
          EmitObject(AObj.Items[i], AMap, AExcluded);
        end;
        if AObj.Kind = ckStream then
          Emit('/Length ' + IntToStr(Length(AObj.FData)));
        Emit('>>');
        if AObj.Kind = ckStream then
        begin
          Emit(#10'stream'#10);
          Emit(AObj.FData);
          Emit(#10'endstream');
        end;
      end;
  end;
end;

{ TCosDocument }

constructor TCosDocument.Create;
begin
  inherited Create;
  FOffsets := TCosInt64List.Create;
  FObjects := TCosObjectRefList.Create;
  FVersion := '1.7';
  FTrailer := TCosObject.NewDict;
end;

destructor TCosDocument.Destroy;
var
  i: Integer;
begin
  for i := 0 to FObjects.Count - 1 do
    FObjects[i].Free;
  FObjects.Free;
  FOffsets.Free;
  FTrailer.Free;
  inherited Destroy;
end;

procedure TCosDocument.EnsureSize(ANum: Integer);
begin
  while FObjects.Count <= ANum do
  begin
    FObjects.Add(nil);
    FOffsets.Add(-1);
  end;
end;

function IsWhiteChar(AChar: Char): Boolean; inline;
begin
  Result := AChar in [#0, #9, #10, #12, #13, #32];
end;

function IsDelimChar(AChar: Char): Boolean; inline;
begin
  Result := AChar in ['(', ')', '<', '>', '[', ']', '{', '}', '/', '%'];
end;

procedure TCosDocument.SkipWhite(var APos: SizeInt);
begin
  while APos <= Length(FData) do
  begin
    if IsWhiteChar(FData[APos]) then
      Inc(APos)
    else if FData[APos] = '%' then
    begin
      while (APos <= Length(FData)) and not (FData[APos] in [#10, #13]) do
        Inc(APos);
    end
    else
      break;
  end;
end;

function TCosDocument.ReadRegular(var APos: SizeInt): String;
var
  start: SizeInt;
begin
  start := APos;
  while (APos <= Length(FData)) and not IsWhiteChar(FData[APos]) and not IsDelimChar(FData[APos]) do
    Inc(APos);
  Result := Copy(FData, start, APos - start);
end;

function TCosDocument.ParseLiteral(var APos: SizeInt): String;
var
  depth, n, digits: Integer;
  c: Char;
  w: TCosWriter;
begin
  Inc(APos);
  depth := 1;
  w := TCosWriter.Create;
  try
    while APos <= Length(FData) do
    begin
      c := FData[APos];
      Inc(APos);
      if c = '\' then
      begin
        if APos > Length(FData) then
          break;
        c := FData[APos];
        Inc(APos);
        case c of
          'n': w.Emit(#10);
          'r': w.Emit(#13);
          't': w.Emit(#9);
          'b': w.Emit(#8);
          'f': w.Emit(#12);
          #13:
            begin
              if (APos <= Length(FData)) and (FData[APos] = #10) then
                Inc(APos);
            end;
          #10: ;
          '0'..'7':
            begin
              n := Ord(c) - Ord('0');
              digits := 1;
              while (digits < 3) and (APos <= Length(FData)) and (FData[APos] in ['0'..'7']) do
              begin
                n := n * 8 + Ord(FData[APos]) - Ord('0');
                Inc(APos);
                Inc(digits);
              end;
              w.Emit(Chr(n and $FF));
            end;
        else
          w.Emit(c);
        end;
      end
      else if c = '(' then
      begin
        Inc(depth);
        w.Emit(c);
      end
      else if c = ')' then
      begin
        Dec(depth);
        if depth = 0 then
          break;
        w.Emit(c);
      end
      else if c = #13 then
      begin
        if (APos <= Length(FData)) and (FData[APos] = #10) then
          Inc(APos);
        w.Emit(#10);
      end
      else
        w.Emit(c);
    end;
    Result := w.Text;
  finally
    w.Free;
  end;
end;

function HexValue(AChar: Char): Integer;
begin
  case AChar of
    '0'..'9': Result := Ord(AChar) - Ord('0');
    'a'..'f': Result := Ord(AChar) - Ord('a') + 10;
    'A'..'F': Result := Ord(AChar) - Ord('A') + 10;
  else
    Result := -1;
  end;
end;

function TCosDocument.ParseHex(var APos: SizeInt): String;
var
  hi, v: Integer;
  w: TCosWriter;
begin
  Inc(APos);
  hi := -1;
  w := TCosWriter.Create;
  try
    while (APos <= Length(FData)) and (FData[APos] <> '>') do
    begin
      v := HexValue(FData[APos]);
      Inc(APos);
      if v < 0 then
        continue;
      if hi < 0 then
        hi := v
      else
      begin
        w.Emit(Chr(hi * 16 + v));
        hi := -1;
      end;
    end;
    if hi >= 0 then
      w.Emit(Chr(hi * 16));
    Inc(APos);
    Result := w.Text;
  finally
    w.Free;
  end;
end;

function TCosDocument.ParseName(var APos: SizeInt): String;
var
  raw: String;
  i, h1, h2: Integer;
begin
  Inc(APos);
  raw := ReadRegular(APos);
  Result := '';
  i := 1;
  while i <= Length(raw) do
  begin
    if (raw[i] = '#') and (i + 2 <= Length(raw)) then
    begin
      h1 := HexValue(raw[i + 1]);
      h2 := HexValue(raw[i + 2]);
      if (h1 >= 0) and (h2 >= 0) then
      begin
        Result := Result + Chr(h1 * 16 + h2);
        Inc(i, 3);
        continue;
      end;
    end;
    Result := Result + raw[i];
    Inc(i);
  end;
end;

function IsIntegerText(const AText: String): Boolean;
var
  i: Integer;
begin
  Result := AText <> '';
  for i := 1 to Length(AText) do
  begin
    if not (AText[i] in ['0'..'9']) then
    begin
      Result := False;
      exit;
    end;
  end;
end;

function TCosDocument.ParseValue(var APos: SizeInt): TCosObject;
var
  c: Char;
  token, token2, key: String;
  save: SizeInt;
begin
  SkipWhite(APos);
  if APos > Length(FData) then
    raise EPdfiumError.Create('PDF/A: unexpected end of data while parsing an object.');
  c := FData[APos];
  case c of
    '/': Result := TCosObject.NewName(ParseName(APos));
    '(': Result := TCosObject.NewString(ParseLiteral(APos));
    '[':
      begin
        Inc(APos);
        Result := TCosObject.NewArray;
        try
          while True do
          begin
            SkipWhite(APos);
            if APos > Length(FData) then
              raise EPdfiumError.Create('PDF/A: unterminated array.');
            if FData[APos] = ']' then
            begin
              Inc(APos);
              break;
            end;
            Result.Add(ParseValue(APos));
          end;
        except
          Result.Free;
          raise;
        end;
      end;
    '<':
      begin
        if (APos < Length(FData)) and (FData[APos + 1] = '<') then
        begin
          Inc(APos, 2);
          Result := TCosObject.NewDict;
          try
            while True do
            begin
              SkipWhite(APos);
              if APos > Length(FData) then
                raise EPdfiumError.Create('PDF/A: unterminated dictionary.');
              if FData[APos] = '>' then
              begin
                Inc(APos, 2);
                break;
              end;
              if FData[APos] <> '/' then
                raise EPdfiumError.Create(Format('PDF/A: dictionary key expected at offset %d.', [APos - 1]));
              key := ParseName(APos);
              Result.Put(key, ParseValue(APos));
            end;
          except
            Result.Free;
            raise;
          end;
        end
        else
          Result := TCosObject.NewString(ParseHex(APos), True);
      end;
  else
    token := ReadRegular(APos);
    if token = '' then
      raise EPdfiumError.Create(Format('PDF/A: unexpected character at offset %d.', [APos - 1]));
    if token = 'null' then
      Result := TCosObject.NewNull
    else if token = 'true' then
      Result := TCosObject.NewBool(True)
    else if token = 'false' then
      Result := TCosObject.NewBool(False)
    else
    begin
      if IsIntegerText(token) then
      begin
        save := APos;
        SkipWhite(APos);
        token2 := ReadRegular(APos);
        if IsIntegerText(token2) then
        begin
          SkipWhite(APos);
          if (APos <= Length(FData)) and (FData[APos] = 'R') and
            ((APos = Length(FData)) or IsWhiteChar(FData[APos + 1]) or IsDelimChar(FData[APos + 1])) then
          begin
            Inc(APos);
            Result := TCosObject.NewRef(StrToInt(token));
            exit;
          end;
        end;
        APos := save;
      end;
      Result := TCosObject.Create(ckNumber);
      Result.FValue := token;
    end;
  end;
end;

function TCosDocument.ParseIndirect(ANum: Integer): TCosObject;
var
  p, dataStart, endPos: SizeInt;
  lenObj: TCosObject;
  len: Int64;
begin
  p := FOffsets[ANum] + 1;
  ReadRegular(p);
  SkipWhite(p);
  ReadRegular(p);
  SkipWhite(p);
  if ReadRegular(p) <> 'obj' then
    raise EPdfiumError.Create(Format('PDF/A: object %d not found at its xref offset.', [ANum]));
  Result := ParseValue(p);
  if Result.Kind <> ckDict then
    exit;
  SkipWhite(p);
  if Copy(FData, p, 6) <> 'stream' then
    exit;
  Inc(p, 6);
  if (p <= Length(FData)) and (FData[p] = #13) then
    Inc(p);
  if (p <= Length(FData)) and (FData[p] = #10) then
    Inc(p);
  dataStart := p;
  len := -1;
  lenObj := Result.Get('Length');
  if (lenObj <> nil) and (lenObj.Kind = ckRef) then
    lenObj := GetObject(lenObj.RefNum);
  if (lenObj <> nil) and lenObj.IsInteger then
    len := lenObj.AsInteger;
  endPos := dataStart + len;
  p := endPos;
  SkipWhite(p);
  if (len < 0) or (Copy(FData, p, 9) <> 'endstream') then
  begin
    endPos := Pos('endstream', Copy(FData, dataStart, MaxInt));
    if endPos = 0 then
      raise EPdfiumError.Create(Format('PDF/A: stream of object %d is not terminated.', [ANum]));
    endPos := dataStart + endPos - 1;
    if (endPos > dataStart) and (FData[endPos - 1] = #10) then
      Dec(endPos);
    if (endPos > dataStart) and (FData[endPos - 1] = #13) then
      Dec(endPos);
  end;
  Result.FKind := ckStream;
  Result.FData := Copy(FData, dataStart, endPos - dataStart);
end;

procedure TCosDocument.ParseXref;
var
  p, startxref: SizeInt;
  token: String;
  first, cnt, j, num: Integer;
  offset: Int64;
  entryType: String;
  section, prev: TCosObject;
  guard: Integer;
begin
  startxref := 0;
  p := Length(FData) - 8;
  while p > 0 do
  begin
    if (FData[p] = 's') and (Copy(FData, p, 9) = 'startxref') then
    begin
      startxref := p;
      break;
    end;
    Dec(p);
  end;
  if startxref = 0 then
    raise EPdfiumError.Create('PDF/A: startxref not found.');
  p := startxref + 9;
  SkipWhite(p);
  offset := StrToInt64Def(ReadRegular(p), -1);
  guard := 0;
  while (offset >= 0) and (guard < 64) do
  begin
    Inc(guard);
    p := offset + 1;
    SkipWhite(p);
    if ReadRegular(p) <> 'xref' then
      raise EPdfiumError.Create('PDF/A: only classic cross-reference tables are supported.');
    while True do
    begin
      SkipWhite(p);
      token := ReadRegular(p);
      if token = 'trailer' then
        break;
      first := StrToIntDef(token, -1);
      SkipWhite(p);
      cnt := StrToIntDef(ReadRegular(p), -1);
      if (first < 0) or (cnt < 0) then
        raise EPdfiumError.Create('PDF/A: malformed cross-reference table.');
      for j := 0 to cnt - 1 do
      begin
        SkipWhite(p);
        offset := StrToInt64Def(ReadRegular(p), -1);
        SkipWhite(p);
        ReadRegular(p);
        SkipWhite(p);
        entryType := ReadRegular(p);
        num := first + j;
        EnsureSize(num);
        if (entryType = 'n') and (FOffsets[num] < 0) and (offset > 0) then
          FOffsets[num] := offset;
      end;
    end;
    section := ParseValue(p);
    if (FTrailer.Count = 0) and section.IsDict then
    begin
      FTrailer.Free;
      FTrailer := section;
    end
    else
    begin
      prev := section.Get('Prev');
      if prev <> nil then
        FTrailer.Put('Prev', prev.Clone)
      else
        FTrailer.Remove('Prev');
      section.Free;
    end;
    prev := FTrailer.Get('Prev');
    if prev = nil then
      break;
    offset := prev.AsInteger;
    FTrailer.Remove('Prev');
  end;
end;

procedure TCosDocument.LoadFromStream(AStream: TStream);
var
  n: Int64;
begin
  n := AStream.Size - AStream.Position;
  SetLength(FData, n);
  if n > 0 then
    AStream.ReadBuffer(FData[1], n);
  if Copy(FData, 1, 5) <> '%PDF-' then
    raise EPdfiumError.Create('PDF/A: data is not a PDF file.');
  FVersion := Copy(FData, 6, 3);
  ParseXref;
end;

function TCosDocument.ObjectCount: Integer;
begin
  Result := FObjects.Count;
end;

function TCosDocument.GetObject(ANum: Integer): TCosObject;
begin
  Result := nil;
  if (ANum <= 0) or (ANum >= FObjects.Count) then
    exit;
  if (FObjects[ANum] = nil) and (FOffsets[ANum] >= 0) then
  begin
    FObjects[ANum] := ParseIndirect(ANum);
    FOffsets[ANum] := -1;
  end;
  Result := FObjects[ANum];
end;

procedure TCosDocument.SetObject(ANum: Integer; AObj: TCosObject);
begin
  EnsureSize(ANum);
  if FObjects[ANum] <> AObj then
    FObjects[ANum].Free;
  FObjects[ANum] := AObj;
  FOffsets[ANum] := -1;
end;

function TCosDocument.AddObject(AObj: TCosObject): Integer;
begin
  Result := FObjects.Count;
  if Result = 0 then
    Result := 1;
  EnsureSize(Result);
  FObjects[Result] := AObj;
end;

function TCosDocument.Resolve(AObj: TCosObject): TCosObject;
var
  guard: Integer;
begin
  Result := AObj;
  guard := 0;
  while (Result <> nil) and (Result.Kind = ckRef) and (guard < 32) do
  begin
    Result := GetObject(Result.RefNum);
    Inc(guard);
  end;
  if (Result <> nil) and (Result.Kind = ckRef) then
    Result := nil;
end;

function TCosDocument.Catalog: TCosObject;
begin
  Result := Resolve(FTrailer.Get('Root'));
  if (Result <> nil) and not Result.IsDict then
    Result := nil;
end;

function TCosDocument.CollectReachable(ARoot: TCosObject): TBits;
var
  stack: TCosObjectRefList;
  obj, target: TCosObject;
  i: Integer;
begin
  Result := TBits.Create(FObjects.Count + 1);
  stack := TCosObjectRefList.Create;
  try
    if ARoot <> nil then
      stack.Add(ARoot);
    while stack.Count > 0 do
    begin
      obj := stack[stack.Count - 1];
      stack.Delete(stack.Count - 1);
      if obj.Kind = ckRef then
      begin
        if InSet(Result, obj.RefNum) then
          continue;
        target := GetObject(obj.RefNum);
        if target = nil then
          continue;
        AddToSet(Result, obj.RefNum);
        stack.Add(target);
      end
      else
      begin
        for i := 0 to obj.Count - 1 do
          stack.Add(obj.Items[i]);
      end;
    end;
  finally
    stack.Free;
  end;
end;

function NewFileId: String;
var
  digest: TMD5Digest;
  i: Integer;
begin
  digest := MD5String(FormatDateTime('yyyymmddhhnnsszzz', Now) + IntToStr(Random(MaxInt)) + IntToStr(GetProcessID));
  SetLength(Result, 16);
  for i := 0 to 15 do
    Result[i + 1] := Chr(digest[i]);
end;

procedure TCosDocument.SaveToStream(ADest: TStream; AExcluded: TBits);
var
  roots: TCosObject;
  reach: TBits;
  map: TCosIntList;
  offsets: TCosInt64List;
  order: TCosIntList;
  i, n: Integer;
  base: Int64;
  w: TCosWriter;
  outTrailer, ids, idObj, info: TCosObject;
  firstId: String;
  xrefPos: Int64;

  procedure Flush;
  var
    s: String;
  begin
    s := w.Text;
    if s <> '' then
      ADest.WriteBuffer(s[1], Length(s));
    w.FLength := 0;
  end;

begin
  roots := TCosObject.NewArray;
  try
    if FTrailer.Get('Root') <> nil then
      roots.Add(FTrailer.Get('Root').Clone);
    info := FTrailer.Get('Info');
    if (info <> nil) and (info.Kind = ckRef) then
      roots.Add(info.Clone);
    reach := CollectReachable(roots);
  finally
    roots.Free;
  end;
  map := TCosIntList.Create;
  order := TCosIntList.Create;
  offsets := TCosInt64List.Create;
  w := TCosWriter.Create;
  try
    if AExcluded <> nil then
    begin
      for i := 0 to FObjects.Count - 1 do
      begin
        if InSet(AExcluded, i) and InSet(reach, i) then
          reach[i] := False;
      end;
    end;
    n := 0;
    for i := 0 to FObjects.Count - 1 do
    begin
      if InSet(reach, i) then
      begin
        Inc(n);
        map.Add(n);
        order.Add(i);
      end
      else
        map.Add(0);
    end;
    base := ADest.Position;
    w.Emit('%PDF-' + FVersion + #10'%' + Chr($E2) + Chr($E3) + Chr($CF) + Chr($D3) + #10);
    for i := 0 to order.Count - 1 do
    begin
      Flush;
      offsets.Add(ADest.Position - base);
      w.Emit(IntToStr(i + 1) + ' 0 obj'#10);
      w.EmitObject(FObjects[order[i]], map, AExcluded);
      w.Emit(#10'endobj'#10);
    end;
    Flush;
    xrefPos := ADest.Position - base;
    w.Emit('xref'#10'0 ' + IntToStr(n + 1) + #10'0000000000 65535 f'#13#10);
    for i := 0 to offsets.Count - 1 do
      w.Emit(Format('%.10d 00000 n'#13#10, [offsets[i]]));
    outTrailer := TCosObject.NewDict;
    try
      outTrailer.Put('Size', TCosObject.NewInteger(n + 1));
      if FTrailer.Get('Root') <> nil then
        outTrailer.Put('Root', FTrailer.Get('Root').Clone);
      if (info <> nil) and (info.Kind = ckRef) then
        outTrailer.Put('Info', info.Clone);
      firstId := '';
      idObj := FTrailer.Get('ID');
      if (idObj <> nil) and (idObj.Kind = ckArray) and (idObj.Count > 0) and (idObj.Items[0].Kind = ckString) then
        firstId := idObj.Items[0].Value;
      if firstId = '' then
        firstId := NewFileId;
      ids := TCosObject.NewArray;
      ids.Add(TCosObject.NewString(firstId, True));
      ids.Add(TCosObject.NewString(NewFileId, True));
      outTrailer.Put('ID', ids);
      w.Emit('trailer'#10);
      w.EmitObject(outTrailer, map, nil);
    finally
      outTrailer.Free;
    end;
    w.Emit(#10'startxref'#10 + IntToStr(xrefPos) + #10'%%EOF'#10);
    Flush;
  finally
    w.Free;
    offsets.Free;
    order.Free;
    map.Free;
    reach.Free;
  end;
end;

{ Generic helpers }

function DictValue(ADoc: TCosDocument; ADict: TCosObject; const AKey: String): TCosObject;
begin
  Result := nil;
  if (ADict = nil) or not ADict.IsDict then
    exit;
  Result := ADoc.Resolve(ADict.Get(AKey));
end;

function NameIs(AObj: TCosObject; const AName: String): Boolean;
begin
  Result := (AObj <> nil) and (AObj.Kind = ckName) and (AObj.Value = AName);
end;

{ Returns the dictionary stored under AKey, converting a direct value into an
  indirect object first (so other objects can reference it). ACreate makes an
  empty one when missing. }
function IndirectDict(ADoc: TCosDocument; AOwner: TCosObject; const AKey: String; ACreate: Boolean;
  out ANum: Integer): TCosObject;
var
  v: TCosObject;
begin
  Result := nil;
  ANum := 0;
  v := AOwner.Get(AKey);
  if (v <> nil) and (v.Kind = ckRef) then
  begin
    Result := ADoc.Resolve(v);
    if (Result <> nil) and Result.IsDict then
    begin
      ANum := v.RefNum;
      exit;
    end;
    Result := nil;
  end;
  if (v <> nil) and v.IsDict then
    Result := v.Clone
  else if ACreate then
    Result := TCosObject.NewDict
  else
    exit;
  ANum := ADoc.AddObject(Result);
  AOwner.Put(AKey, TCosObject.NewRef(ANum));
end;

function ArrayValue(ADoc: TCosDocument; ADict: TCosObject; const AKey: String): TCosObject;
var
  v: TCosObject;
begin
  Result := TCosObject.NewArray;
  v := DictValue(ADoc, ADict, AKey);
  if v = nil then
    exit;
  if v.Kind = ckArray then
  begin
    Result.Free;
    Result := v.Clone;
  end
  else
    Result.Add(ADict.Get(AKey).Clone);
end;

procedure CollectTree(ADoc: TCosDocument; ANode: TCosObject; const AKind: String; AKeys, AValues: TCosObjectList;
  ADepth: Integer);
var
  arr, kids: TCosObject;
  i: Integer;
begin
  if (ANode = nil) or not ANode.IsDict or (ADepth > MAX_DEPTH) then
    exit;
  arr := DictValue(ADoc, ANode, AKind);
  if (arr <> nil) and (arr.Kind = ckArray) then
  begin
    i := 0;
    while i + 1 < arr.Count do
    begin
      AKeys.Add(ADoc.Resolve(arr.Items[i]).Clone);
      AValues.Add(arr.Items[i + 1].Clone);
      Inc(i, 2);
    end;
  end;
  kids := DictValue(ADoc, ANode, 'Kids');
  if (kids <> nil) and (kids.Kind = ckArray) then
  begin
    for i := 0 to kids.Count - 1 do
      CollectTree(ADoc, ADoc.Resolve(kids.Items[i]), AKind, AKeys, AValues, ADepth + 1);
  end;
end;

function KeyLess(AKind: String; A, B: TCosObject): Boolean;
begin
  if AKind = 'Nums' then
    Result := A.AsInteger < B.AsInteger
  else
    Result := CompareStr(A.Value, B.Value) < 0;
end;

{ Builds a flat, sorted tree node (takes ownership of the list items). }
function BuildFlatTree(const AKind: String; AKeys, AValues: TCosObjectList): TCosObject;
var
  order: TCosIntList;
  i, j, tmp: Integer;
  arr: TCosObject;
begin
  order := TCosIntList.Create;
  try
    for i := 0 to AKeys.Count - 1 do
    begin
      order.Add(i);
      j := order.Count - 1;
      while (j > 0) and KeyLess(AKind, AKeys[order[j]], AKeys[order[j - 1]]) do
      begin
        tmp := order[j];
        order[j] := order[j - 1];
        order[j - 1] := tmp;
        Dec(j);
      end;
    end;
    AKeys.FreeObjects := False;
    AValues.FreeObjects := False;
    arr := TCosObject.NewArray;
    for i := 0 to order.Count - 1 do
    begin
      arr.Add(AKeys[order[i]]);
      arr.Add(AValues[order[i]]);
    end;
    AKeys.Clear;
    AValues.Clear;
    AKeys.FreeObjects := True;
    AValues.FreeObjects := True;
    Result := TCosObject.NewDict;
    Result.Put(AKind, arr);
  finally
    order.Free;
  end;
end;

function FindInNameTree(ADoc: TCosDocument; ANode: TCosObject; const AKey: String; ADepth: Integer): TCosObject;
var
  arr, kids: TCosObject;
  i: Integer;
begin
  Result := nil;
  if (ANode = nil) or not ANode.IsDict or (ADepth > MAX_DEPTH) then
    exit;
  arr := DictValue(ADoc, ANode, 'Names');
  if (arr <> nil) and (arr.Kind = ckArray) then
  begin
    i := 0;
    while i + 1 < arr.Count do
    begin
      if ADoc.Resolve(arr.Items[i]).Value = AKey then
      begin
        Result := ADoc.Resolve(arr.Items[i + 1]);
        exit;
      end;
      Inc(i, 2);
    end;
  end;
  kids := DictValue(ADoc, ANode, 'Kids');
  if (kids <> nil) and (kids.Kind = ckArray) then
  begin
    for i := 0 to kids.Count - 1 do
    begin
      Result := FindInNameTree(ADoc, ADoc.Resolve(kids.Items[i]), AKey, ADepth + 1);
      if Result <> nil then
        exit;
    end;
  end;
end;

{ Pages }

procedure WalkPageNode(ADoc: TCosDocument; ARef: TCosObject; AInherited: TCosObject; APages: TCosIntList;
  ADepth: Integer);
var
  node, kids, inh: TCosObject;
  i: Integer;
begin
  if (ARef = nil) or (ARef.Kind <> ckRef) or (ADepth > MAX_DEPTH) then
    exit;
  node := ADoc.Resolve(ARef);
  if (node = nil) or not node.IsDict then
    exit;
  kids := DictValue(ADoc, node, 'Kids');
  if NameIs(DictValue(ADoc, node, 'Type'), 'Pages') or ((kids <> nil) and not NameIs(DictValue(ADoc, node, 'Type'), 'Page')) then
  begin
    inh := AInherited.Clone;
    try
      for i := 0 to High(INHERITABLE_PAGE_KEYS) do
      begin
        if node.Get(INHERITABLE_PAGE_KEYS[i]) <> nil then
          inh.Put(INHERITABLE_PAGE_KEYS[i], node.Get(INHERITABLE_PAGE_KEYS[i]).Clone);
      end;
      if (kids <> nil) and (kids.Kind = ckArray) then
      begin
        for i := 0 to kids.Count - 1 do
          WalkPageNode(ADoc, kids.Items[i], inh, APages, ADepth + 1);
      end;
    finally
      inh.Free;
    end;
  end
  else
  begin
    for i := 0 to High(INHERITABLE_PAGE_KEYS) do
    begin
      if (node.Get(INHERITABLE_PAGE_KEYS[i]) = nil) and (AInherited.Get(INHERITABLE_PAGE_KEYS[i]) <> nil) then
        node.Put(INHERITABLE_PAGE_KEYS[i], AInherited.Get(INHERITABLE_PAGE_KEYS[i]).Clone);
    end;
    APages.Add(ARef.RefNum);
  end;
end;

function FlattenPages(ADoc: TCosDocument; ACatalog: TCosObject): TCosIntList;
var
  inh: TCosObject;
begin
  Result := TCosIntList.Create;
  inh := TCosObject.NewDict;
  try
    WalkPageNode(ADoc, ACatalog.Get('Pages'), inh, Result, 0);
  finally
    inh.Free;
  end;
end;

procedure SetPagesNode(ADoc: TCosDocument; ACatalog: TCosObject; APages: TCosIntList);
var
  node, kids: TCosObject;
  i, num: Integer;
begin
  node := TCosObject.NewDict;
  node.Put('Type', TCosObject.NewName('Pages'));
  kids := TCosObject.NewArray;
  for i := 0 to APages.Count - 1 do
    kids.Add(TCosObject.NewRef(APages[i]));
  node.Put('Kids', kids);
  node.Put('Count', TCosObject.NewInteger(APages.Count));
  num := ADoc.AddObject(node);
  for i := 0 to APages.Count - 1 do
    ADoc.GetObject(APages[i]).Put('Parent', TCosObject.NewRef(num));
  ACatalog.Put('Pages', TCosObject.NewRef(num));
end;

{ Destinations }

function LookupNamedDest(ADoc: TCosDocument; ACatalog, AName: TCosObject): TCosObject;
var
  dests, names: TCosObject;
begin
  Result := nil;
  if AName.Kind = ckName then
  begin
    dests := DictValue(ADoc, ACatalog, 'Dests');
    Result := DictValue(ADoc, dests, AName.Value);
  end
  else if AName.Kind = ckString then
  begin
    names := DictValue(ADoc, ACatalog, 'Names');
    Result := FindInNameTree(ADoc, DictValue(ADoc, names, 'Dests'), AName.Value, 0);
  end;
  if (Result <> nil) and Result.IsDict then
    Result := DictValue(ADoc, Result, 'D');
end;

function ExplicitDest(ADoc: TCosDocument; ACatalog, ADest: TCosObject): TCosObject;
begin
  Result := ADoc.Resolve(ADest);
  if (Result <> nil) and (Result.Kind in [ckName, ckString]) then
    Result := LookupNamedDest(ADoc, ACatalog, Result)
  else if (Result <> nil) and Result.IsDict then
    Result := DictValue(ADoc, Result, 'D');
  if (Result <> nil) and (Result.Kind <> ckArray) then
    Result := nil;
end;

function DestPage(ADoc: TCosDocument; ACatalog, ADest: TCosObject): Integer;
var
  d: TCosObject;
begin
  Result := 0;
  d := ExplicitDest(ADoc, ACatalog, ADest);
  if (d <> nil) and (d.Count > 0) and (d.Items[0].Kind = ckRef) then
    Result := d.Items[0].RefNum;
end;

{ Page targeted by an outline item / annotation (Dest or GoTo action), 0 if none. }
function ItemDestPage(ADoc: TCosDocument; ACatalog, AItem: TCosObject): Integer;
var
  action: TCosObject;
begin
  Result := 0;
  if AItem.Get('Dest') <> nil then
    Result := DestPage(ADoc, ACatalog, AItem.Get('Dest'))
  else
  begin
    action := DictValue(ADoc, AItem, 'A');
    if (action <> nil) and NameIs(DictValue(ADoc, action, 'S'), 'GoTo') then
      Result := DestPage(ADoc, ACatalog, action.Get('D'));
  end;
end;

procedure MakeDestExplicit(ADoc: TCosDocument; ACatalog, AItem: TCosObject);
var
  action, d: TCosObject;
begin
  if AItem.Get('Dest') <> nil then
  begin
    d := ExplicitDest(ADoc, ACatalog, AItem.Get('Dest'));
    if d <> nil then
      AItem.Put('Dest', d.Clone)
    else
      AItem.Remove('Dest');
    exit;
  end;
  action := DictValue(ADoc, AItem, 'A');
  if (action <> nil) and NameIs(DictValue(ADoc, action, 'S'), 'GoTo') then
  begin
    d := ExplicitDest(ADoc, ACatalog, action.Get('D'));
    if d <> nil then
      action.Put('D', d.Clone);
  end;
end;

procedure RemoveDest(ADoc: TCosDocument; AItem: TCosObject);
var
  action: TCosObject;
begin
  AItem.Remove('Dest');
  action := DictValue(ADoc, AItem, 'A');
  if (action <> nil) and NameIs(DictValue(ADoc, action, 'S'), 'GoTo') then
    AItem.Remove('A');
end;

{ Outlines }

type
  TCosOutlineNode = class;
  TCosOutlineNodeList = specialize TFPGObjectList<TCosOutlineNode>;

  TCosOutlineNode = class
  public
    Num: Integer;
    Open: Boolean;
    Children: TCosOutlineNodeList;
    constructor Create;
    destructor Destroy; override;
  end;

constructor TCosOutlineNode.Create;
begin
  inherited Create;
  Children := TCosOutlineNodeList.Create(True);
end;

destructor TCosOutlineNode.Destroy;
begin
  Children.Free;
  inherited Destroy;
end;

procedure LoadOutlineChildren(ADoc: TCosDocument; AParent: TCosObject; AList: TCosOutlineNodeList; AVisited: TBits;
  ADepth: Integer);
var
  ref: TCosObject;
  item, cnt: TCosObject;
  node: TCosOutlineNode;
begin
  if ADepth > MAX_DEPTH then
    exit;
  ref := AParent.Get('First');
  while (ref <> nil) and (ref.Kind = ckRef) and not InSet(AVisited, ref.RefNum) do
  begin
    item := ADoc.Resolve(ref);
    if (item = nil) or not item.IsDict then
      break;
    AddToSet(AVisited, ref.RefNum);
    node := TCosOutlineNode.Create;
    node.Num := ref.RefNum;
    cnt := DictValue(ADoc, item, 'Count');
    node.Open := (cnt <> nil) and (cnt.AsInteger > 0);
    AList.Add(node);
    LoadOutlineChildren(ADoc, item, node.Children, AVisited, ADepth + 1);
    ref := item.Get('Next');
  end;
end;

function LinkOutline(ADoc: TCosDocument; AParentNum: Integer; AParent: TCosObject; AChildren: TCosOutlineNodeList): Integer;
var
  i, visible: Integer;
  item: TCosObject;
begin
  Result := 0;
  if AChildren.Count = 0 then
  begin
    AParent.Remove('First');
    AParent.Remove('Last');
    exit;
  end;
  AParent.Put('First', TCosObject.NewRef(AChildren[0].Num));
  AParent.Put('Last', TCosObject.NewRef(AChildren[AChildren.Count - 1].Num));
  for i := 0 to AChildren.Count - 1 do
  begin
    item := ADoc.GetObject(AChildren[i].Num);
    item.Put('Parent', TCosObject.NewRef(AParentNum));
    if i > 0 then
      item.Put('Prev', TCosObject.NewRef(AChildren[i - 1].Num))
    else
      item.Remove('Prev');
    if i < AChildren.Count - 1 then
      item.Put('Next', TCosObject.NewRef(AChildren[i + 1].Num))
    else
      item.Remove('Next');
    visible := LinkOutline(ADoc, AChildren[i].Num, item, AChildren[i].Children);
    if AChildren[i].Children.Count = 0 then
      item.Remove('Count')
    else if AChildren[i].Open then
      item.Put('Count', TCosObject.NewInteger(visible))
    else
      item.Put('Count', TCosObject.NewInteger(-visible));
    Inc(Result);
    if AChildren[i].Open then
      Inc(Result, visible);
  end;
end;

procedure SetOutline(ADoc: TCosDocument; ACatalog: TCosObject; ANodes: TCosOutlineNodeList);
var
  root: TCosObject;
  num, visible: Integer;
begin
  if ANodes.Count = 0 then
  begin
    ACatalog.Remove('Outlines');
    exit;
  end;
  root := TCosObject.NewDict;
  root.Put('Type', TCosObject.NewName('Outlines'));
  num := ADoc.AddObject(root);
  visible := LinkOutline(ADoc, num, root, ANodes);
  root.Put('Count', TCosObject.NewInteger(visible));
  ACatalog.Put('Outlines', TCosObject.NewRef(num));
end;

procedure LoadOutline(ADoc: TCosDocument; ACatalog: TCosObject; AList: TCosOutlineNodeList);
var
  root: TCosObject;
  visited: TBits;
begin
  root := DictValue(ADoc, ACatalog, 'Outlines');
  if root = nil then
    exit;
  visited := TBits.Create(ADoc.ObjectCount + 1);
  try
    LoadOutlineChildren(ADoc, root, AList, visited, 0);
  finally
    visited.Free;
  end;
end;

procedure ForEachOutlineItem(ADoc: TCosDocument; ACatalog: TCosObject; AList: TCosOutlineNodeList);
var
  i: Integer;
begin
  for i := 0 to AList.Count - 1 do
  begin
    MakeDestExplicit(ADoc, ACatalog, ADoc.GetObject(AList[i].Num));
    ForEachOutlineItem(ADoc, ACatalog, AList[i].Children);
  end;
end;

procedure PruneOutline(ADoc: TCosDocument; ACatalog: TCosObject; AList: TCosOutlineNodeList; ARemoved: TBits);
var
  i, pg: Integer;
  item: TCosObject;
begin
  for i := AList.Count - 1 downto 0 do
  begin
    PruneOutline(ADoc, ACatalog, AList[i].Children, ARemoved);
    item := ADoc.GetObject(AList[i].Num);
    pg := ItemDestPage(ADoc, ACatalog, item);
    if (pg > 0) and InSet(ARemoved, pg) then
    begin
      if AList[i].Children.Count = 0 then
        AList.Delete(i)
      else
        RemoveDest(ADoc, item);
    end;
  end;
end;

{ XMP }

function FindPrefix(const AXmp, ANamespace: String): String;
const
  QUOTES: array[0..1] of String = ('"', '''');
var
  p, q: SizeInt;
  quote: String;
begin
  Result := '';
  for quote in QUOTES do
  begin
    p := Pos('=' + quote + ANamespace + quote, AXmp);
    if p = 0 then
      continue;
    q := p - 1;
    while (q > 0) and not (AXmp[q] in [':', ' ', #9, #10, #13]) do
      Dec(q);
    if (q > 5) and (AXmp[q] = ':') and (Copy(AXmp, q - 5, 5) = 'xmlns') then
    begin
      Result := Copy(AXmp, q + 1, p - q - 1);
      exit;
    end;
  end;
end;

{ Locates a simple property in element (<p:n>v</p:n>) or attribute (p:n="v")
  form; AStart/ALen delimit the value. }
function FindXmpProperty(const AXmp, APrefix, AName: String; out AStart, ALen: SizeInt): Boolean;
var
  tag, closeTag: String;
  p, q: SizeInt;
  quote: Char;
begin
  Result := False;
  AStart := 0;
  ALen := 0;
  if APrefix = '' then
    exit;
  tag := '<' + APrefix + ':' + AName + '>';
  closeTag := '</' + APrefix + ':' + AName + '>';
  p := Pos(tag, AXmp);
  if p > 0 then
  begin
    q := Pos(closeTag, Copy(AXmp, p, MaxInt));
    if q > 0 then
    begin
      AStart := p + Length(tag);
      ALen := p + q - 1 - AStart;
      Result := True;
      exit;
    end;
  end;
  tag := APrefix + ':' + AName + '=';
  p := Pos(tag, AXmp);
  while p > 0 do
  begin
    if (p > 1) and (AXmp[p - 1] in [' ', #9, #10, #13]) and (p + Length(tag) <= Length(AXmp)) then
    begin
      quote := AXmp[p + Length(tag)];
      if quote in ['"', ''''] then
      begin
        AStart := p + Length(tag) + 1;
        q := AStart;
        while (q <= Length(AXmp)) and (AXmp[q] <> quote) do
          Inc(q);
        ALen := q - AStart;
        Result := True;
        exit;
      end;
    end;
    q := Pos(tag, Copy(AXmp, p + 1, MaxInt));
    if q = 0 then
      break;
    p := p + q;
  end;
end;

function XmpValue(const AXmp, ANamespace, AName: String): String;
var
  start, len: SizeInt;
begin
  Result := '';
  if FindXmpProperty(AXmp, FindPrefix(AXmp, ANamespace), AName, start, len) then
    Result := Trim(Copy(AXmp, start, len));
end;

procedure XmpSetDates(var AXmp: String; const AValue: String);
const
  DATE_NAMES: array[0..1] of String = ('ModifyDate', 'MetadataDate');
var
  prefix, rdf, missing: String;
  start, len, p: SizeInt;
  name: String;
begin
  prefix := FindPrefix(AXmp, NS_XMP);
  missing := '';
  for name in DATE_NAMES do
  begin
    if FindXmpProperty(AXmp, prefix, name, start, len) then
    begin
      System.Delete(AXmp, start, len);
      System.Insert(AValue, AXmp, start);
    end
    else
      missing := missing + '<xmp:' + name + '>' + AValue + '</xmp:' + name + '>';
  end;
  if missing = '' then
    exit;
  rdf := FindPrefix(AXmp, NS_RDF);
  if rdf = '' then
    rdf := 'rdf';
  p := Pos('</' + rdf + ':RDF>', AXmp);
  if p = 0 then
    exit;
  System.Insert('<' + rdf + ':Description ' + rdf + ':about="" xmlns:xmp="' + NS_XMP + '">' + missing + '</' + rdf +
    ':Description>'#10, AXmp, p);
end;

function DecodeStreamData(ADoc: TCosDocument; AStream: TCosObject; out AText: String): Boolean;
var
  filter: TCosObject;
  src: TMemoryStream;
  dz: TDecompressionStream;
  buf: array[0..65535] of Byte;
  n: Integer;
  w: TCosWriter;
  chunk: String;
begin
  AText := '';
  Result := False;
  filter := DictValue(ADoc, AStream, 'Filter');
  if (filter <> nil) and (filter.Kind = ckArray) and (filter.Count = 1) then
    filter := ADoc.Resolve(filter.Items[0]);
  if filter = nil then
  begin
    AText := AStream.Data;
    Result := True;
    exit;
  end;
  if not NameIs(filter, 'FlateDecode') then
    exit;
  src := TMemoryStream.Create;
  w := TCosWriter.Create;
  try
    if AStream.Data <> '' then
      src.WriteBuffer(AStream.Data[1], Length(AStream.Data));
    src.Position := 0;
    try
      dz := TDecompressionStream.Create(src);
      try
        repeat
          n := dz.Read(buf, SizeOf(buf));
          if n > 0 then
          begin
            SetLength(chunk, n);
            Move(buf[0], chunk[1], n);
            w.Emit(chunk);
          end;
        until n <= 0;
      finally
        dz.Free;
      end;
      AText := w.Text;
      Result := True;
    except
      on Exception do
        Result := False;
    end;
  finally
    w.Free;
    src.Free;
  end;
end;

function MetadataStream(ADoc: TCosDocument): TCosObject;
begin
  Result := DictValue(ADoc, ADoc.Catalog, 'Metadata');
  if (Result <> nil) and (Result.Kind <> ckStream) then
    Result := nil;
end;

{ Check }

function CosCheckPdfA3(ADoc: TCosDocument; out AReason: String): TPdfA3Conformance;
var
  cat, meta, markInfo, intents, intent: TCosObject;
  xmp, part, conformance: String;
  level: TPdfA3Conformance;
  i: Integer;
  found: Boolean;
begin
  Result := pdfaNone;
  AReason := '';
  if (Length(ADoc.Version) <> 3) or (Copy(ADoc.Version, 1, 2) <> '1.') or not (ADoc.Version[3] in ['0'..'7']) then
  begin
    AReason := Format('PDF/A-3 requires a PDF 1.0-1.7 file header, the file is PDF %s', [ADoc.Version]);
    exit;
  end;
  if ADoc.Trailer.Get('Encrypt') <> nil then
  begin
    AReason := 'the document is encrypted';
    exit;
  end;
  cat := ADoc.Catalog;
  if cat = nil then
  begin
    AReason := 'the document catalog is missing';
    exit;
  end;
  meta := MetadataStream(ADoc);
  if meta = nil then
  begin
    AReason := 'the document has no XMP metadata stream';
    exit;
  end;
  if not DecodeStreamData(ADoc, meta, xmp) then
  begin
    AReason := 'the XMP metadata stream cannot be decoded';
    exit;
  end;
  part := XmpValue(xmp, NS_PDFAID, 'part');
  conformance := XmpValue(xmp, NS_PDFAID, 'conformance');
  if part <> '3' then
  begin
    if part = '' then
      AReason := 'the XMP metadata has no PDF/A identification'
    else
      AReason := Format('the document declares PDF/A-%s%s, not PDF/A-3', [part, LowerCase(conformance)]);
    exit;
  end;
  if conformance = 'A' then
    level := pdfa3a
  else if conformance = 'U' then
    level := pdfa3u
  else if conformance = 'B' then
    level := pdfa3b
  else
  begin
    AReason := Format('the XMP metadata declares an invalid PDF/A-3 conformance level "%s"', [conformance]);
    exit;
  end;
  found := False;
  intents := DictValue(ADoc, cat, 'OutputIntents');
  if (intents <> nil) and (intents.Kind = ckArray) then
  begin
    for i := 0 to intents.Count - 1 do
    begin
      intent := ADoc.Resolve(intents.Items[i]);
      if NameIs(DictValue(ADoc, intent, 'S'), 'GTS_PDFA1') and (DictValue(ADoc, intent, 'DestOutputProfile') <> nil) then
        found := True;
    end;
  end;
  if not found then
  begin
    AReason := 'the document has no PDF/A output intent';
    exit;
  end;
  if level = pdfa3a then
  begin
    markInfo := DictValue(ADoc, cat, 'MarkInfo');
    if not ((DictValue(ADoc, markInfo, 'Marked') <> nil) and (DictValue(ADoc, markInfo, 'Marked').Value = 'true')) then
    begin
      AReason := 'the document declares PDF/A-3a but is not marked as tagged (MarkInfo /Marked true)';
      exit;
    end;
    if DictValue(ADoc, cat, 'StructTreeRoot') = nil then
    begin
      AReason := 'the document declares PDF/A-3a but has no structure tree';
      exit;
    end;
  end;
  Result := level;
end;

{ Fonts }

type
  TCosFontCheckMode = (fcmEmbedded, fcmUnicode);

  TCosFontCheck = class
  private
    FDoc: TCosDocument;
    FMode: TCosFontCheckMode;
    FVisited: TBits;
    FGlyphNames: TStringList;
    FReason: String;
    FPageIndex: Integer;
    function IsGlyphNameMapped(const AName: String): Boolean;
    function SimpleFontMapped(AFont: TCosObject): Boolean;
    function BuiltInEncodingMapped(AFont: TCosObject): Boolean;
    function CompositeFontMapped(AFont: TCosObject): Boolean;
    function Seen(ARef: TCosObject): Boolean;
    function CheckFont(AFontRef: TCosObject; const AKey: String; ADepth: Integer): Boolean;
    function CheckForm(AFormRef: TCosObject; AInherited: TCosObject; ADepth: Integer): Boolean;
    function CheckAppearance(AAppearance: TCosObject; ADepth: Integer): Boolean;
  public
    constructor Create(ADoc: TCosDocument; AMode: TCosFontCheckMode);
    destructor Destroy; override;
    function CheckResources(AResources: TCosObject; ADepth: Integer): Boolean;
    function CheckPage(APage: TCosObject; APageIndex: Integer): Boolean;
    property Reason: String read FReason;
  end;

constructor TCosFontCheck.Create(ADoc: TCosDocument; AMode: TCosFontCheckMode);
var
  i: Integer;
begin
  inherited Create;
  FDoc := ADoc;
  FMode := AMode;
  FVisited := TBits.Create(ADoc.ObjectCount + 1);
  if AMode = fcmUnicode then
  begin
    FGlyphNames := TStringList.Create;
    FGlyphNames.CaseSensitive := True;
    for i := 0 to High(GlyphsArr) do
      FGlyphNames.Add(GlyphsArr[i].Name);
    FGlyphNames.Sorted := True;
  end;
end;

destructor TCosFontCheck.Destroy;
begin
  FGlyphNames.Free;
  FVisited.Free;
  inherited Destroy;
end;

function IsHexText(const AText: String): Boolean;
var
  i: Integer;
begin
  Result := AText <> '';
  for i := 1 to Length(AText) do
  begin
    if not (AText[i] in ['0'..'9', 'A'..'F']) then
    begin
      Result := False;
      exit;
    end;
  end;
end;

{ Adobe Glyph List rules: suffix after "." ignored, ligature parts joined by
  "_", each part a listed name, uniXXXX[XXXX...], uXXXX[XX] or a ZapfDingbats
  name a1..a191. }
function TCosFontCheck.IsGlyphNameMapped(const AName: String): Boolean;
var
  base, part: String;
  parts: TStringList;
  i, idx: Integer;
begin
  Result := False;
  base := AName;
  if Pos('.', base) > 0 then
    base := Copy(base, 1, Pos('.', base) - 1);
  if base = '' then
    exit;
  parts := TStringList.Create;
  try
    parts.Delimiter := '_';
    parts.StrictDelimiter := True;
    parts.DelimitedText := base;
    for i := 0 to parts.Count - 1 do
    begin
      part := parts[i];
      if FGlyphNames.Find(part, idx) then
        continue;
      if (Copy(part, 1, 3) = 'uni') and (Length(part) >= 7) and ((Length(part) - 3) mod 4 = 0) and
        IsHexText(Copy(part, 4, MaxInt)) then
        continue;
      if (part[1] = 'u') and (Length(part) in [5..7]) and IsHexText(Copy(part, 2, MaxInt)) then
        continue;
      if (part[1] = 'a') and (Length(part) in [2..4]) and (StrToIntDef(Copy(part, 2, 3), 0) in [1..191]) and
        (part[2] <> '0') then
        continue;
      exit;
    end;
    Result := True;
  finally
    parts.Free;
  end;
end;

function TCosFontCheck.SimpleFontMapped(AFont: TCosObject): Boolean;
const
  STANDARD_ENCODINGS: array[0..3] of String = ('WinAnsiEncoding', 'MacRomanEncoding', 'MacExpertEncoding', 'StandardEncoding');
var
  encoding, differences, base, flags: TCosObject;
  i: Integer;
begin
  encoding := DictValue(FDoc, AFont, 'Encoding');
  if encoding = nil then
  begin
    flags := DictValue(FDoc, DictValue(FDoc, AFont, 'FontDescriptor'), 'Flags');
    Result := ((flags <> nil) and ((flags.AsInteger and 4) = 0) and ((flags.AsInteger and 32) <> 0)) or
      BuiltInEncodingMapped(AFont);
    exit;
  end;
  if encoding.Kind = ckName then
  begin
    Result := False;
    for i := 0 to High(STANDARD_ENCODINGS) do
    begin
      if encoding.Value = STANDARD_ENCODINGS[i] then
        Result := True;
    end;
    exit;
  end;
  Result := False;
  if not encoding.IsDict then
    exit;
  base := DictValue(FDoc, encoding, 'BaseEncoding');
  if (base <> nil) and (base.Kind = ckName) then
  begin
    Result := False;
    for i := 0 to High(STANDARD_ENCODINGS) do
    begin
      if base.Value = STANDARD_ENCODINGS[i] then
        Result := True;
    end;
    if not Result then
      exit;
  end;
  differences := DictValue(FDoc, encoding, 'Differences');
  Result := True;
  if (differences = nil) or (differences.Kind <> ckArray) then
    exit;
  for i := 0 to differences.Count - 1 do
  begin
    if (differences.Items[i].Kind = ckName) and (differences.Items[i].Value <> '.notdef') and
      not IsGlyphNameMapped(differences.Items[i].Value) then
    begin
      Result := False;
      exit;
    end;
  end;
end;

{ Built-in encoding of an embedded Type1 font program (cleartext part):
  StandardEncoding, or "dup <code> /<name> put" entries with mapped names. }
function TCosFontCheck.BuiltInEncodingMapped(AFont: TCosObject): Boolean;
var
  fontFile, len1: TCosObject;
  program_, name: String;
  p, q, found: SizeInt;
begin
  Result := False;
  fontFile := DictValue(FDoc, DictValue(FDoc, AFont, 'FontDescriptor'), 'FontFile');
  if (fontFile = nil) or (fontFile.Kind <> ckStream) or not DecodeStreamData(FDoc, fontFile, program_) then
    exit;
  len1 := DictValue(FDoc, fontFile, 'Length1');
  if (len1 <> nil) and (len1.AsInteger > 0) and (len1.AsInteger < Length(program_)) then
    program_ := Copy(program_, 1, len1.AsInteger);
  if Pos('/Encoding StandardEncoding', program_) > 0 then
  begin
    Result := True;
    exit;
  end;
  found := 0;
  p := Pos('dup ', program_);
  while p > 0 do
  begin
    q := p + 4;
    while (q <= Length(program_)) and (program_[q] in ['0'..'9']) do
      Inc(q);
    if (q > p + 4) and (q + 1 <= Length(program_)) and (program_[q] = ' ') and (program_[q + 1] = '/') then
    begin
      Inc(q, 2);
      name := '';
      while (q <= Length(program_)) and not (program_[q] in [' ', #9, #10, #13, '/']) do
      begin
        name := name + program_[q];
        Inc(q);
      end;
      if (name <> '.notdef') and not IsGlyphNameMapped(name) then
        exit;
      Inc(found);
    end;
    p := PosEx('dup ', program_, p + 4);
  end;
  Result := found > 0;
end;

function TCosFontCheck.CompositeFontMapped(AFont: TCosObject): Boolean;
var
  encoding, descendants, child, info, registry, ordering: TCosObject;
begin
  Result := False;
  encoding := DictValue(FDoc, AFont, 'Encoding');
  if (encoding = nil) or (encoding.Kind <> ckName) or (encoding.Value = 'Identity-H') or (encoding.Value = 'Identity-V') then
    exit;
  descendants := DictValue(FDoc, AFont, 'DescendantFonts');
  if (descendants = nil) or (descendants.Kind <> ckArray) or (descendants.Count = 0) then
    exit;
  child := FDoc.Resolve(descendants.Items[0]);
  info := DictValue(FDoc, child, 'CIDSystemInfo');
  registry := DictValue(FDoc, info, 'Registry');
  ordering := DictValue(FDoc, info, 'Ordering');
  Result := (registry <> nil) and (registry.Value = 'Adobe') and (ordering <> nil) and
    ((ordering.Value = 'GB1') or (ordering.Value = 'CNS1') or (ordering.Value = 'Japan1') or (ordering.Value = 'Korea1'));
end;

function TCosFontCheck.Seen(ARef: TCosObject): Boolean;
begin
  Result := False;
  if (ARef = nil) or (ARef.Kind <> ckRef) then
    exit;
  Result := InSet(FVisited, ARef.RefNum);
  AddToSet(FVisited, ARef.RefNum);
end;

function HasFontFile(ADoc: TCosDocument; AFont: TCosObject): Boolean;
var
  descriptor: TCosObject;
begin
  descriptor := DictValue(ADoc, AFont, 'FontDescriptor');
  Result := (DictValue(ADoc, descriptor, 'FontFile') <> nil) or (DictValue(ADoc, descriptor, 'FontFile2') <> nil) or
    (DictValue(ADoc, descriptor, 'FontFile3') <> nil);
end;

function TCosFontCheck.CheckFont(AFontRef: TCosObject; const AKey: String; ADepth: Integer): Boolean;
var
  font, descendants, child, baseFont: TCosObject;
  name: String;
begin
  Result := True;
  if Seen(AFontRef) then
    exit;
  font := FDoc.Resolve(AFontRef);
  if (font = nil) or not font.IsDict then
    exit;
  if FMode = fcmUnicode then
  begin
    if DictValue(FDoc, font, 'ToUnicode') <> nil then
      Result := True
    else if NameIs(DictValue(FDoc, font, 'Subtype'), 'Type0') then
      Result := CompositeFontMapped(font)
    else
      Result := SimpleFontMapped(font);
    if Result and NameIs(DictValue(FDoc, font, 'Subtype'), 'Type3') then
      Result := CheckResources(DictValue(FDoc, font, 'Resources'), ADepth + 1);
    if Result or (FReason <> '') then
      exit;
  end
  else if NameIs(DictValue(FDoc, font, 'Subtype'), 'Type3') then
  begin
    Result := CheckResources(DictValue(FDoc, font, 'Resources'), ADepth + 1);
    exit;
  end
  else if NameIs(DictValue(FDoc, font, 'Subtype'), 'Type0') then
  begin
    descendants := DictValue(FDoc, font, 'DescendantFonts');
    child := nil;
    if (descendants <> nil) and (descendants.Kind = ckArray) and (descendants.Count > 0) then
      child := FDoc.Resolve(descendants.Items[0]);
    Result := (child <> nil) and child.IsDict and HasFontFile(FDoc, child);
  end
  else
    Result := HasFontFile(FDoc, font);
  if Result then
    exit;
  baseFont := DictValue(FDoc, font, 'BaseFont');
  if baseFont <> nil then
    name := baseFont.Value
  else
    name := AKey;
  if FMode = fcmUnicode then
    FReason := Format('font "%s" used on page index %d has no Unicode mapping', [name, FPageIndex])
  else
    FReason := Format('font "%s" used on page index %d is not embedded', [name, FPageIndex]);
end;

function TCosFontCheck.CheckForm(AFormRef: TCosObject; AInherited: TCosObject; ADepth: Integer): Boolean;
var
  form, res: TCosObject;
begin
  Result := True;
  if (ADepth > MAX_DEPTH) or Seen(AFormRef) then
    exit;
  form := FDoc.Resolve(AFormRef);
  if (form = nil) or (form.Kind <> ckStream) then
    exit;
  res := DictValue(FDoc, form, 'Resources');
  if res = nil then
    res := AInherited;
  Result := CheckResources(res, ADepth + 1);
end;

function TCosFontCheck.CheckResources(AResources: TCosObject; ADepth: Integer): Boolean;
var
  fonts, xobjects, xobj, patterns, pattern, states, state, mask: TCosObject;
  i: Integer;
begin
  Result := True;
  if (AResources = nil) or not AResources.IsDict or (ADepth > MAX_DEPTH) then
    exit;
  fonts := DictValue(FDoc, AResources, 'Font');
  if (fonts <> nil) and fonts.IsDict then
  begin
    for i := 0 to fonts.Count - 1 do
    begin
      if not CheckFont(fonts.Items[i], fonts.Keys[i], ADepth) then
      begin
        Result := False;
        exit;
      end;
    end;
  end;
  xobjects := DictValue(FDoc, AResources, 'XObject');
  if (xobjects <> nil) and xobjects.IsDict then
  begin
    for i := 0 to xobjects.Count - 1 do
    begin
      xobj := FDoc.Resolve(xobjects.Items[i]);
      if NameIs(DictValue(FDoc, xobj, 'Subtype'), 'Form') and not CheckForm(xobjects.Items[i], AResources, ADepth) then
      begin
        Result := False;
        exit;
      end;
    end;
  end;
  patterns := DictValue(FDoc, AResources, 'Pattern');
  if (patterns <> nil) and patterns.IsDict then
  begin
    for i := 0 to patterns.Count - 1 do
    begin
      pattern := FDoc.Resolve(patterns.Items[i]);
      if (pattern <> nil) and (pattern.Kind = ckStream) and not CheckForm(patterns.Items[i], AResources, ADepth) then
      begin
        Result := False;
        exit;
      end;
    end;
  end;
  states := DictValue(FDoc, AResources, 'ExtGState');
  if (states <> nil) and states.IsDict then
  begin
    for i := 0 to states.Count - 1 do
    begin
      state := FDoc.Resolve(states.Items[i]);
      mask := DictValue(FDoc, state, 'SMask');
      if (mask <> nil) and mask.IsDict and (mask.Get('G') <> nil) and not CheckForm(mask.Get('G'), AResources, ADepth) then
      begin
        Result := False;
        exit;
      end;
    end;
  end;
end;

function TCosFontCheck.CheckAppearance(AAppearance: TCosObject; ADepth: Integer): Boolean;
var
  ap, entry: TCosObject;
  i: Integer;
begin
  Result := True;
  ap := FDoc.Resolve(AAppearance);
  if ap = nil then
    exit;
  if ap.Kind = ckStream then
  begin
    Result := CheckForm(AAppearance, nil, ADepth);
    exit;
  end;
  if not ap.IsDict then
    exit;
  for i := 0 to ap.Count - 1 do
  begin
    entry := FDoc.Resolve(ap.Items[i]);
    if (entry <> nil) and (entry.Kind = ckStream) and not CheckForm(ap.Items[i], nil, ADepth) then
    begin
      Result := False;
      exit;
    end;
  end;
end;

function TCosFontCheck.CheckPage(APage: TCosObject; APageIndex: Integer): Boolean;
var
  annots, annot, ap: TCosObject;
  i, j: Integer;
begin
  FPageIndex := APageIndex;
  Result := CheckResources(DictValue(FDoc, APage, 'Resources'), 0);
  if not Result then
    exit;
  annots := DictValue(FDoc, APage, 'Annots');
  if (annots = nil) or (annots.Kind <> ckArray) then
    exit;
  for i := 0 to annots.Count - 1 do
  begin
    annot := FDoc.Resolve(annots.Items[i]);
    ap := DictValue(FDoc, annot, 'AP');
    if (ap = nil) or not ap.IsDict then
      continue;
    for j := 0 to ap.Count - 1 do
    begin
      if not CheckAppearance(ap.Items[j], 1) then
      begin
        Result := False;
        exit;
      end;
    end;
  end;
end;

function RunFontCheck(ADoc: TCosDocument; AMode: TCosFontCheckMode; out AReason: String): Boolean;
var
  cat: TCosObject;
  pages: TCosIntList;
  check: TCosFontCheck;
  i: Integer;
begin
  Result := False;
  AReason := '';
  cat := ADoc.Catalog;
  if cat = nil then
  begin
    AReason := 'the document catalog is missing';
    exit;
  end;
  pages := FlattenPages(ADoc, cat);
  check := TCosFontCheck.Create(ADoc, AMode);
  try
    for i := 0 to pages.Count - 1 do
    begin
      if not check.CheckPage(ADoc.GetObject(pages[i]), i) then
      begin
        AReason := check.Reason;
        exit;
      end;
    end;
    Result := True;
  finally
    check.Free;
    pages.Free;
  end;
end;

function CosCheckFontsEmbedded(ADoc: TCosDocument; out AReason: String): Boolean;
begin
  Result := RunFontCheck(ADoc, fcmEmbedded, AReason);
end;

function CosCheckUnicodeMapping(ADoc: TCosDocument; out AReason: String): Boolean;
begin
  Result := RunFontCheck(ADoc, fcmUnicode, AReason);
end;

{ Attachments }

function FileSpecName(ADoc: TCosDocument; AFileSpec: TCosObject): String;
var
  v: TCosObject;
begin
  Result := '';
  v := DictValue(ADoc, AFileSpec, 'UF');
  if (v = nil) or (v.Kind <> ckString) then
    v := DictValue(ADoc, AFileSpec, 'F');
  if (v <> nil) and (v.Kind = ckString) then
    Result := String(v.AsText);
end;

{ Every filespec of the EmbeddedFiles name tree, made indirect if needed. }
function EmbeddedFileSpecs(ADoc: TCosDocument; ACatalog: TCosObject; ANames: TStringList): TCosIntList;
var
  names, tree: TCosObject;
  keys, values: TCosObjectList;
  i, num, dummy: Integer;
begin
  Result := TCosIntList.Create;
  names := DictValue(ADoc, ACatalog, 'Names');
  if names = nil then
    exit;
  tree := DictValue(ADoc, names, 'EmbeddedFiles');
  if tree = nil then
    exit;
  keys := TCosObjectList.Create(True);
  values := TCosObjectList.Create(True);
  try
    CollectTree(ADoc, tree, 'Names', keys, values, 0);
    for i := 0 to values.Count - 1 do
    begin
      if values[i].Kind = ckRef then
        num := values[i].RefNum
      else if values[i].IsDict then
      begin
        num := ADoc.AddObject(values[i].Clone);
        values[i] := TCosObject.NewRef(num);
      end
      else
        continue;
      Result.Add(num);
      if ANames <> nil then
        ANames.Add(keys[i].Value);
    end;
    if values.Count > 0 then
    begin
      names := IndirectDict(ADoc, ACatalog, 'Names', True, dummy);
      names.Put('EmbeddedFiles', BuildFlatTree('Names', keys, values));
    end;
  finally
    keys.Free;
    values.Free;
  end;
end;

function CosFindAFRelationship(ADoc: TCosDocument; const AName: String; out AValue: TPdfAFRelationship): Boolean;
var
  keys, values: TCosObjectList;
  fs, rel: TCosObject;
  i: Integer;
  r: TPdfAFRelationship;
begin
  Result := False;
  AValue := afrUnspecified;
  if ADoc.Catalog = nil then
    exit;
  keys := TCosObjectList.Create(True);
  values := TCosObjectList.Create(True);
  try
    CollectTree(ADoc, DictValue(ADoc, DictValue(ADoc, ADoc.Catalog, 'Names'), 'EmbeddedFiles'), 'Names', keys, values, 0);
    for i := 0 to values.Count - 1 do
    begin
      fs := ADoc.Resolve(values[i]);
      if (fs = nil) or not fs.IsDict or (FileSpecName(ADoc, fs) <> AName) then
        continue;
      rel := DictValue(ADoc, fs, 'AFRelationship');
      if (rel = nil) or (rel.Kind <> ckName) then
        exit;
      for r := Low(TPdfAFRelationship) to High(TPdfAFRelationship) do
      begin
        if AF_RELATIONSHIP_NAMES[r] = rel.Value then
        begin
          AValue := r;
          Result := True;
          exit;
        end;
      end;
      exit;
    end;
  finally
    keys.Free;
    values.Free;
  end;
end;

procedure ApplyFileSpecMeta(ADoc: TCosDocument; AFileSpec: TCosObject; AMeta: TPdfAFMetaItem; AFull: Boolean;
  const ANowPdf: String);
var
  name: String;
  desc: UnicodeString;
  descObj: TCosObject;
  ef, stream, params, created: TCosObject;
begin
  name := FileSpecName(ADoc, AFileSpec);
  if AFull then
  begin
    AFileSpec.Put('Type', TCosObject.NewName('Filespec'));
    if (AFileSpec.Get('UF') = nil) and (AFileSpec.Get('F') <> nil) then
      AFileSpec.Put('UF', TCosObject.NewTextString(UnicodeString(name)));
    if (AFileSpec.Get('F') = nil) and (AFileSpec.Get('UF') <> nil) then
      AFileSpec.Put('F', ADoc.Resolve(AFileSpec.Get('UF')).Clone);
  end;
  ef := DictValue(ADoc, AFileSpec, 'EF');
  stream := DictValue(ADoc, ef, 'F');
  params := nil;
  if (stream <> nil) and (stream.Kind = ckStream) then
    params := DictValue(ADoc, stream, 'Params');
  descObj := DictValue(ADoc, params, 'Desc');
  if (descObj = nil) or (descObj.Kind <> ckString) then
    descObj := DictValue(ADoc, AFileSpec, 'Desc');
  if (descObj <> nil) and (descObj.Kind <> ckString) then
    descObj := nil;
  if (AMeta <> nil) and (AMeta.Language <> '') then
  begin
    desc := '';
    if descObj <> nil then
      desc := PdfStripLanguageEscapes(descObj.AsText);
    if desc = '' then
      desc := UnicodeString(name);
    AFileSpec.Put('Desc', TCosObject.NewString(TextStringWithLanguage(desc, AMeta.Language)));
    if params <> nil then
      params.Put('Desc', TCosObject.NewString(TextStringWithLanguage(desc, AMeta.Language)));
  end
  else if AFull and (descObj <> nil) and (descObj <> DictValue(ADoc, AFileSpec, 'Desc')) then
    AFileSpec.Put('Desc', descObj.Clone);
  if (AMeta <> nil) and AMeta.HasRelationship then
    AFileSpec.Put('AFRelationship', TCosObject.NewName(AF_RELATIONSHIP_NAMES[AMeta.Relationship]))
  else if AFull and (AFileSpec.Get('AFRelationship') = nil) then
    AFileSpec.Put('AFRelationship', TCosObject.NewName(AF_RELATIONSHIP_NAMES[afrUnspecified]));
  ef := DictValue(ADoc, AFileSpec, 'EF');
  stream := DictValue(ADoc, ef, 'F');
  if (stream = nil) or (stream.Kind <> ckStream) then
    exit;
  if (AMeta <> nil) and (AMeta.MimeType <> '') then
    stream.Put('Subtype', TCosObject.NewName(AMeta.MimeType))
  else if AFull and (stream.Get('Subtype') = nil) then
    stream.Put('Subtype', TCosObject.NewName(PdfMimeTypeFromFileName(name)));
  if not AFull then
    exit;
  stream.Put('Type', TCosObject.NewName('EmbeddedFile'));
  params := DictValue(ADoc, stream, 'Params');
  if params = nil then
  begin
    params := TCosObject.NewDict;
    stream.Put('Params', params);
  end;
  if params.Get('ModDate') = nil then
  begin
    created := DictValue(ADoc, params, 'CreationDate');
    if (created <> nil) and (created.Kind = ckString) then
      params.Put('ModDate', created.Clone)
    else
      params.Put('ModDate', TCosObject.NewString(ANowPdf));
  end;
end;

procedure ApplyDocumentLanguage(ADoc: TCosDocument; AMeta: TPdfAFMetaList);
begin
  if (AMeta <> nil) and (AMeta.DocumentLanguage <> '') and (ADoc.Catalog <> nil) then
    ADoc.Catalog.Put('Lang', TCosObject.NewString(AMeta.DocumentLanguage));
end;

{ Deletes every occurrence of a simple property, in element or attribute form. }
function RemoveXmpProperty(var AXmp: String; const APrefix, AName: String): Boolean;
var
  startTag, endTag, attr: String;
  p, q, e: SizeInt;
  quote: Char;
begin
  Result := False;
  if APrefix = '' then
    exit;
  startTag := '<' + APrefix + ':' + AName + '>';
  endTag := '</' + APrefix + ':' + AName + '>';
  p := Pos(startTag, AXmp);
  while p > 0 do
  begin
    e := PosEx(endTag, AXmp, p);
    if e = 0 then
      break;
    System.Delete(AXmp, p, e + Length(endTag) - p);
    Result := True;
    p := Pos(startTag, AXmp);
  end;
  attr := APrefix + ':' + AName + '=';
  p := Pos(attr, AXmp);
  while p > 1 do
  begin
    q := p + Length(attr);
    if (AXmp[p - 1] in [' ', #9, #10, #13]) and (q <= Length(AXmp)) and (AXmp[q] in ['"', '''']) then
    begin
      quote := AXmp[q];
      e := q + 1;
      while (e <= Length(AXmp)) and (AXmp[e] <> quote) do
        Inc(e);
      System.Delete(AXmp, p - 1, e - p + 2);
      Result := True;
      p := Pos(attr, AXmp);
    end
    else
      p := PosEx(attr, AXmp, p + 1);
  end;
end;

function CosRemovePdfAIdentification(ADoc: TCosDocument): Boolean;
const
  PDFAID_NAMES: array[0..3] of String = ('part', 'conformance', 'amd', 'rev');
var
  meta: TCosObject;
  xmp, prefix, name: String;
begin
  Result := False;
  meta := MetadataStream(ADoc);
  if (meta = nil) or not DecodeStreamData(ADoc, meta, xmp) then
    exit;
  prefix := FindPrefix(xmp, NS_PDFAID);
  for name in PDFAID_NAMES do
  begin
    if RemoveXmpProperty(xmp, prefix, name) then
      Result := True;
  end;
  if not Result then
    exit;
  meta.Remove('Filter');
  meta.Remove('DecodeParms');
  meta.Remove('DL');
  meta.Data := xmp;
end;

procedure PdfCopyWithoutPdfAIdentification(ASource: TMemoryStream; ADest: TStream);
var
  cos: TCosDocument;
  stripped: Boolean;
begin
  stripped := False;
  cos := TCosDocument.Create;
  try
    try
      ASource.Position := 0;
      cos.LoadFromStream(ASource);
      stripped := CosRemovePdfAIdentification(cos);
    except
      on EPdfiumError do
        stripped := False;
    end;
    if stripped then
      cos.SaveToStream(ADest)
    else
    begin
      ASource.Position := 0;
      ADest.CopyFrom(ASource, ASource.Size);
    end;
  finally
    cos.Free;
  end;
end;

procedure CosApplyAttachmentMeta(ADoc: TCosDocument; AMeta: TPdfAFMetaList);
var
  specs: TCosIntList;
  i: Integer;
  fs: TCosObject;
begin
  if (AMeta = nil) or (ADoc.Catalog = nil) then
    exit;
  ApplyDocumentLanguage(ADoc, AMeta);
  specs := EmbeddedFileSpecs(ADoc, ADoc.Catalog, nil);
  try
    for i := 0 to specs.Count - 1 do
    begin
      fs := ADoc.GetObject(specs[i]);
      if (fs <> nil) and fs.IsDict then
        ApplyFileSpecMeta(ADoc, fs, AMeta.Lookup(FileSpecName(ADoc, fs)), False, '');
    end;
  finally
    specs.Free;
  end;
end;

function PdfDateStrings(ANow: TDateTime; out AXmp: String): String;
var
  bias, h, m: Integer;
  sign: String;
begin
  bias := -GetLocalTimeOffset;
  if bias >= 0 then
    sign := '+'
  else
    sign := '-';
  h := Abs(bias) div 60;
  m := Abs(bias) mod 60;
  Result := 'D:' + FormatDateTime('yyyymmddhhnnss', ANow) + sign + Format('%.2d''%.2d''', [h, m]);
  AXmp := FormatDateTime('yyyy"-"mm"-"dd"T"hh":"nn":"ss', ANow) + sign + Format('%.2d:%.2d', [h, m]);
end;

procedure CosApplyPdfA3(ADoc: TCosDocument; AMeta: TPdfAFMetaList; ANow: TDateTime; ALevel: TPdfA3Conformance);
const
  CONFORMANCE_LETTERS: array[TPdfA3Conformance] of String = ('', 'B', 'U', 'A');
var
  cat, af, item, fs, info, meta: TCosObject;
  specs: TCosIntList;
  newAf: TCosObject;
  i, j: Integer;
  nowPdf, nowXmp, xmp, name: String;
  inTree: Boolean;
  start, len: SizeInt;
  metaItem: TPdfAFMetaItem;
begin
  cat := ADoc.Catalog;
  if cat = nil then
    exit;
  nowPdf := PdfDateStrings(ANow, nowXmp);
  ApplyDocumentLanguage(ADoc, AMeta);
  specs := EmbeddedFileSpecs(ADoc, cat, nil);
  try
    for i := 0 to specs.Count - 1 do
    begin
      fs := ADoc.GetObject(specs[i]);
      if (fs = nil) or not fs.IsDict then
        continue;
      metaItem := nil;
      if AMeta <> nil then
        metaItem := AMeta.Lookup(FileSpecName(ADoc, fs));
      ApplyFileSpecMeta(ADoc, fs, metaItem, True, nowPdf);
    end;
    newAf := TCosObject.NewArray;
    af := ArrayValue(ADoc, cat, 'AF');
    try
      for i := 0 to af.Count - 1 do
      begin
        item := af.Items[i];
        fs := ADoc.Resolve(item);
        if (fs = nil) or not fs.IsDict then
          continue;
        inTree := (item.Kind = ckRef) and (specs.IndexOf(item.RefNum) >= 0);
        if not inTree and (AMeta <> nil) and (fs.Get('EF') <> nil) then
        begin
          name := FileSpecName(ADoc, fs);
          metaItem := AMeta.Lookup(name);
          if (metaItem <> nil) and metaItem.Deleted then
            continue;
        end;
        if not inTree then
          ApplyFileSpecMeta(ADoc, fs, nil, True, nowPdf);
        newAf.Add(item.Clone);
      end;
    finally
      af.Free;
    end;
    for i := 0 to specs.Count - 1 do
    begin
      inTree := False;
      for j := 0 to newAf.Count - 1 do
      begin
        if (newAf.Items[j].Kind = ckRef) and (newAf.Items[j].RefNum = specs[i]) then
          inTree := True;
      end;
      if not inTree then
        newAf.Add(TCosObject.NewRef(specs[i]));
    end;
    if newAf.Count > 0 then
      cat.Put('AF', newAf)
    else
    begin
      newAf.Free;
      cat.Remove('AF');
    end;
  finally
    specs.Free;
  end;
  info := DictValue(ADoc, ADoc.Trailer, 'Info');
  if (info <> nil) and info.IsDict then
    info.Put('ModDate', TCosObject.NewString(nowPdf));
  meta := MetadataStream(ADoc);
  if (meta <> nil) and DecodeStreamData(ADoc, meta, xmp) then
  begin
    XmpSetDates(xmp, nowXmp);
    if (ALevel <> pdfaNone) and FindXmpProperty(xmp, FindPrefix(xmp, NS_PDFAID), 'conformance', start, len) then
    begin
      System.Delete(xmp, start, len);
      System.Insert(CONFORMANCE_LETTERS[ALevel], xmp, start);
    end;
    meta.Remove('Filter');
    meta.Remove('DecodeParms');
    meta.Remove('DL');
    meta.Data := xmp;
  end;
end;

{ Structure tree }

function StructKids(ADoc: TCosDocument; AElem: TCosObject): TCosObject;
begin
  Result := TCosObject.NewArray;
  if AElem.Get('K') = nil then
    exit;
  if ADoc.Resolve(AElem.Get('K')) <> nil then
  begin
    if ADoc.Resolve(AElem.Get('K')).Kind = ckArray then
    begin
      Result.Free;
      Result := ADoc.Resolve(AElem.Get('K')).Clone;
    end
    else
      Result.Add(AElem.Get('K').Clone);
  end;
end;

function PruneStructElem(ADoc: TCosDocument; AElem: TCosObject; AInheritedPg: Integer; ARemoved, AKept: TBits;
  AElemNum, ADepth: Integer): Boolean;
var
  kids, kid, newKids: TCosObject;
  i, pg, kidPg: Integer;
  keep: Boolean;
begin
  Result := True;
  if ADepth > MAX_DEPTH then
    exit;
  pg := AInheritedPg;
  if (AElem.Get('Pg') <> nil) and (AElem.Get('Pg').Kind = ckRef) then
    pg := AElem.Get('Pg').RefNum;
  kids := StructKids(ADoc, AElem);
  newKids := TCosObject.NewArray;
  try
    for i := 0 to kids.Count - 1 do
    begin
      kid := ADoc.Resolve(kids.Items[i]);
      if kid = nil then
        continue;
      if kid.Kind = ckNumber then
        keep := not InSet(ARemoved, pg)
      else if kid.IsDict and (NameIs(DictValue(ADoc, kid, 'Type'), 'MCR') or NameIs(DictValue(ADoc, kid, 'Type'), 'OBJR')) then
      begin
        kidPg := pg;
        if (kid.Get('Pg') <> nil) and (kid.Get('Pg').Kind = ckRef) then
          kidPg := kid.Get('Pg').RefNum;
        keep := not InSet(ARemoved, kidPg);
      end
      else if kid.IsDict then
      begin
        if kids.Items[i].Kind = ckRef then
          keep := PruneStructElem(ADoc, kid, pg, ARemoved, AKept, kids.Items[i].RefNum, ADepth + 1)
        else
          keep := PruneStructElem(ADoc, kid, pg, ARemoved, AKept, 0, ADepth + 1);
      end
      else
        keep := True;
      if keep then
        newKids.Add(kids.Items[i].Clone);
    end;
    if (kids.Count > 0) and (newKids.Count = 0) then
      Result := False
    else if (kids.Count = 0) and InSet(ARemoved, pg) then
      Result := False;
    if Result then
    begin
      if kids.Count > 0 then
      begin
        AElem.Put('K', newKids);
        newKids := nil;
      end;
      if InSet(ARemoved, pg) then
        AElem.Remove('Pg');
      if AElemNum > 0 then
        AddToSet(AKept, AElemNum);
    end;
  finally
    newKids.Free;
    kids.Free;
  end;
end;

procedure RebuildIdTree(ADoc: TCosDocument; ARoot: TCosObject; AKept: TBits);
var
  keys, values: TCosObjectList;
  i: Integer;
begin
  if ARoot.Get('IDTree') = nil then
    exit;
  keys := TCosObjectList.Create(True);
  values := TCosObjectList.Create(True);
  try
    CollectTree(ADoc, DictValue(ADoc, ARoot, 'IDTree'), 'Names', keys, values, 0);
    for i := values.Count - 1 downto 0 do
    begin
      if (AKept <> nil) and ((values[i].Kind <> ckRef) or not InSet(AKept, values[i].RefNum)) then
      begin
        keys.Delete(i);
        values.Delete(i);
      end;
    end;
    ARoot.Put('IDTree', TCosObject.NewRef(ADoc.AddObject(BuildFlatTree('Names', keys, values))));
  finally
    keys.Free;
    values.Free;
  end;
end;

procedure PruneStructTree(ADoc: TCosDocument; ACatalog: TCosObject; ARemoved: TBits);
var
  root, kids, newKids, kid, entry, ref: TCosObject;
  keys, values: TCosObjectList;
  kept: TBits;
  i, j, rootNum: Integer;
  used: Boolean;
begin
  root := IndirectDict(ADoc, ACatalog, 'StructTreeRoot', False, rootNum);
  if root = nil then
    exit;
  kept := TBits.Create(ADoc.ObjectCount + 1);
  keys := TCosObjectList.Create(True);
  values := TCosObjectList.Create(True);
  try
    kids := StructKids(ADoc, root);
    newKids := TCosObject.NewArray;
    try
      for i := 0 to kids.Count - 1 do
      begin
        kid := ADoc.Resolve(kids.Items[i]);
        if (kid = nil) or not kid.IsDict then
          continue;
        if kids.Items[i].Kind = ckRef then
          used := PruneStructElem(ADoc, kid, 0, ARemoved, kept, kids.Items[i].RefNum, 0)
        else
          used := PruneStructElem(ADoc, kid, 0, ARemoved, kept, 0, 0);
        if used then
          newKids.Add(kids.Items[i].Clone);
      end;
      if root.Get('K') <> nil then
      begin
        root.Put('K', newKids);
        newKids := nil;
      end;
    finally
      newKids.Free;
      kids.Free;
    end;
    if root.Get('ParentTree') <> nil then
    begin
      CollectTree(ADoc, DictValue(ADoc, root, 'ParentTree'), 'Nums', keys, values, 0);
      for i := values.Count - 1 downto 0 do
      begin
        entry := ADoc.Resolve(values[i]);
        used := False;
        if entry = nil then
          used := False
        else if entry.Kind = ckArray then
        begin
          entry := entry.Clone;
          for j := 0 to entry.Count - 1 do
          begin
            ref := entry.Items[j];
            if (ref.Kind = ckRef) and InSet(kept, ref.RefNum) then
              used := True
            else if ref.Kind = ckRef then
              entry.FItems[j] := TCosObject.NewNull;
          end;
          values[i] := entry;
        end
        else if (values[i].Kind = ckRef) and InSet(kept, values[i].RefNum) then
          used := True;
        if not used then
        begin
          keys.Delete(i);
          values.Delete(i);
        end;
      end;
      root.Put('ParentTree', TCosObject.NewRef(ADoc.AddObject(BuildFlatTree('Nums', keys, values))));
    end;
    RebuildIdTree(ADoc, root, kept);
  finally
    keys.Free;
    values.Free;
    kept.Free;
  end;
end;

{ Split }

procedure PruneNamedDests(ADoc: TCosDocument; ACatalog: TCosObject; ARemoved: TBits);
var
  dests, names, d: TCosObject;
  keys, values: TCosObjectList;
  i, pg, dummy: Integer;
begin
  dests := DictValue(ADoc, ACatalog, 'Dests');
  if dests <> nil then
  begin
    for i := dests.Count - 1 downto 0 do
    begin
      d := ADoc.Resolve(dests.Items[i]);
      if (d <> nil) and d.IsDict then
        d := DictValue(ADoc, d, 'D');
      pg := 0;
      if (d <> nil) and (d.Kind = ckArray) and (d.Count > 0) and (d.Items[0].Kind = ckRef) then
        pg := d.Items[0].RefNum;
      if InSet(ARemoved, pg) then
        dests.Delete(i);
    end;
  end;
  names := DictValue(ADoc, ACatalog, 'Names');
  if (names = nil) or (names.Get('Dests') = nil) then
    exit;
  keys := TCosObjectList.Create(True);
  values := TCosObjectList.Create(True);
  try
    CollectTree(ADoc, DictValue(ADoc, names, 'Dests'), 'Names', keys, values, 0);
    for i := values.Count - 1 downto 0 do
    begin
      d := ADoc.Resolve(values[i]);
      if (d <> nil) and d.IsDict then
        d := DictValue(ADoc, d, 'D');
      pg := 0;
      if (d <> nil) and (d.Kind = ckArray) and (d.Count > 0) and (d.Items[0].Kind = ckRef) then
        pg := d.Items[0].RefNum;
      if InSet(ARemoved, pg) then
      begin
        keys.Delete(i);
        values.Delete(i);
      end;
    end;
    names := IndirectDict(ADoc, ACatalog, 'Names', True, dummy);
    names.Put('Dests', BuildFlatTree('Names', keys, values));
  finally
    keys.Free;
    values.Free;
  end;
end;

function FieldHasWidget(ADoc: TCosDocument; AField: TCosObject; AFieldNum: Integer; AAnnots: TBits;
  ADepth: Integer; out AUnknown: Boolean): Boolean;
var
  kids: TCosObject;
  i: Integer;
  unknownKid: Boolean;
begin
  Result := InSet(AAnnots, AFieldNum);
  AUnknown := False;
  if Result or (ADepth > MAX_DEPTH) then
    exit;
  kids := DictValue(ADoc, AField, 'Kids');
  if (kids = nil) or (kids.Kind <> ckArray) or (kids.Count = 0) then
  begin
    AUnknown := not NameIs(DictValue(ADoc, AField, 'Subtype'), 'Widget');
    exit;
  end;
  for i := kids.Count - 1 downto 0 do
  begin
    if (kids.Items[i].Kind = ckRef) and FieldHasWidget(ADoc, ADoc.Resolve(kids.Items[i]), kids.Items[i].RefNum, AAnnots,
      ADepth + 1, unknownKid) then
      Result := True
    else if (kids.Items[i].Kind = ckRef) and not unknownKid then
      kids.Delete(i);
  end;
end;

procedure PruneAcroForm(ADoc: TCosDocument; ACatalog: TCosObject; APages: TCosIntList);
var
  form, fields, page, annots: TCosObject;
  annotSet: TBits;
  i, j: Integer;
  unknown: Boolean;
begin
  form := DictValue(ADoc, ACatalog, 'AcroForm');
  fields := DictValue(ADoc, form, 'Fields');
  if (fields = nil) or (fields.Kind <> ckArray) then
    exit;
  annotSet := TBits.Create(ADoc.ObjectCount + 1);
  try
    for i := 0 to APages.Count - 1 do
    begin
      page := ADoc.GetObject(APages[i]);
      annots := DictValue(ADoc, page, 'Annots');
      if (annots = nil) or (annots.Kind <> ckArray) then
        continue;
      for j := 0 to annots.Count - 1 do
      begin
        if annots.Items[j].Kind = ckRef then
          AddToSet(annotSet, annots.Items[j].RefNum);
      end;
    end;
    for i := fields.Count - 1 downto 0 do
    begin
      if (fields.Items[i].Kind = ckRef) and not FieldHasWidget(ADoc, ADoc.Resolve(fields.Items[i]),
        fields.Items[i].RefNum, annotSet, 0, unknown) and not unknown then
        fields.Delete(i);
    end;
  finally
    annotSet.Free;
  end;
end;

procedure CosSplit(ADoc: TCosDocument; const APages: array of Integer; AExcluded: TBits);
var
  cat, page, annots, annot, action: TCosObject;
  all, kept: TCosIntList;
  outline: TCosOutlineNodeList;
  i, j, pg: Integer;
begin
  cat := ADoc.Catalog;
  if cat = nil then
    raise EPdfiumError.Create('PDF/A split: the document catalog is missing.');
  all := FlattenPages(ADoc, cat);
  kept := TCosIntList.Create;
  outline := TCosOutlineNodeList.Create(True);
  try
    for i := 0 to High(APages) do
    begin
      if (APages[i] < 0) or (APages[i] >= all.Count) then
        raise EPdfiumError.Create(Format('PDF/A split: page index %d is out of range (0..%d).', [APages[i], all.Count - 1]));
      if kept.IndexOf(all[APages[i]]) >= 0 then
        raise EPdfiumError.Create(Format('PDF/A split: page index %d is listed more than once.', [APages[i]]));
      kept.Add(all[APages[i]]);
    end;
    for i := 0 to all.Count - 1 do
    begin
      if kept.IndexOf(all[i]) < 0 then
        AddToSet(AExcluded, all[i]);
    end;
    LoadOutline(ADoc, cat, outline);
    PruneOutline(ADoc, cat, outline, AExcluded);
    for i := 0 to kept.Count - 1 do
    begin
      page := ADoc.GetObject(kept[i]);
      annots := DictValue(ADoc, page, 'Annots');
      if (annots = nil) or (annots.Kind <> ckArray) then
        continue;
      for j := 0 to annots.Count - 1 do
      begin
        annot := ADoc.Resolve(annots.Items[j]);
        if (annot = nil) or not annot.IsDict then
          continue;
        pg := ItemDestPage(ADoc, cat, annot);
        if (pg > 0) and InSet(AExcluded, pg) then
          RemoveDest(ADoc, annot);
      end;
    end;
    action := ADoc.Resolve(cat.Get('OpenAction'));
    if action <> nil then
    begin
      pg := 0;
      if action.Kind = ckArray then
        pg := DestPage(ADoc, cat, cat.Get('OpenAction'))
      else if action.IsDict and NameIs(DictValue(ADoc, action, 'S'), 'GoTo') then
        pg := DestPage(ADoc, cat, action.Get('D'));
      if (pg > 0) and InSet(AExcluded, pg) then
        cat.Remove('OpenAction');
    end;
    PruneStructTree(ADoc, cat, AExcluded);
    PruneNamedDests(ADoc, cat, AExcluded);
    PruneAcroForm(ADoc, cat, kept);
    cat.Remove('PageLabels');
    SetOutline(ADoc, cat, outline);
    SetPagesNode(ADoc, cat, kept);
  finally
    outline.Free;
    kept.Free;
    all.Free;
  end;
end;

{ Merge }

procedure RemapRefs(AObj: TCosObject; AMap: TCosIntList);
var
  i: Integer;
begin
  if AObj.Kind = ckRef then
  begin
    if (AObj.FRefNum > 0) and (AObj.FRefNum < AMap.Count) and (AMap[AObj.FRefNum] > 0) then
      AObj.FRefNum := AMap[AObj.FRefNum]
    else
      AObj.FKind := ckNull;
    exit;
  end;
  for i := 0 to AObj.Count - 1 do
    RemapRefs(AObj.Items[i], AMap);
end;

procedure ShiftStructParents(AObj: TCosObject; AOffset: Integer);
var
  i: Integer;
begin
  if AObj.IsDict then
  begin
    for i := 0 to AObj.Count - 1 do
    begin
      if ((AObj.Keys[i] = 'StructParents') or (AObj.Keys[i] = 'StructParent')) and AObj.Items[i].IsInteger then
        AObj.FItems[i] := TCosObject.NewInteger(AObj.Items[i].AsInteger + AOffset)
      else
        ShiftStructParents(AObj.Items[i], AOffset);
    end;
  end
  else if AObj.Kind = ckArray then
  begin
    for i := 0 to AObj.Count - 1 do
      ShiftStructParents(AObj.Items[i], AOffset);
  end;
end;

{ Copies every object reachable from ASource's catalog into ATarget and
  returns the new number of the catalog. }
function ImportDocument(ATarget, ASource: TCosDocument; AStructOffset: Integer): Integer;
var
  reach: TBits;
  map: TCosIntList;
  i: Integer;
  obj: TCosObject;
begin
  reach := ASource.CollectReachable(ASource.Trailer.Get('Root'));
  map := TCosIntList.Create;
  try
    for i := 0 to ASource.ObjectCount - 1 do
    begin
      if InSet(reach, i) then
        map.Add(ATarget.AddObject(TCosObject.NewNull))
      else
        map.Add(0);
    end;
    for i := 0 to ASource.ObjectCount - 1 do
    begin
      if map[i] = 0 then
        continue;
      obj := ASource.GetObject(i).Clone;
      RemapRefs(obj, map);
      ShiftStructParents(obj, AStructOffset);
      ATarget.SetObject(map[i], obj);
    end;
    Result := map[ASource.Trailer.Get('Root').RefNum];
  finally
    map.Free;
    reach.Free;
  end;
end;

function StructNextKey(ADoc: TCosDocument; ACatalog: TCosObject): Integer;
var
  root, next: TCosObject;
  keys, values: TCosObjectList;
  i: Integer;
begin
  Result := 0;
  root := DictValue(ADoc, ACatalog, 'StructTreeRoot');
  if root = nil then
    exit;
  next := DictValue(ADoc, root, 'ParentTreeNextKey');
  if next <> nil then
    Result := next.AsInteger;
  keys := TCosObjectList.Create(True);
  values := TCosObjectList.Create(True);
  try
    CollectTree(ADoc, DictValue(ADoc, root, 'ParentTree'), 'Nums', keys, values, 0);
    for i := 0 to keys.Count - 1 do
    begin
      if keys[i].AsInteger + 1 > Result then
        Result := keys[i].AsInteger + 1;
    end;
  finally
    keys.Free;
    values.Free;
  end;
end;

function OutputIntentComponents(ADoc: TCosDocument): Integer;
var
  intents, intent, profile: TCosObject;
  i: Integer;
begin
  Result := 0;
  intents := DictValue(ADoc, ADoc.Catalog, 'OutputIntents');
  if (intents = nil) or (intents.Kind <> ckArray) then
    exit;
  for i := 0 to intents.Count - 1 do
  begin
    intent := ADoc.Resolve(intents.Items[i]);
    if not NameIs(DictValue(ADoc, intent, 'S'), 'GTS_PDFA1') then
      continue;
    profile := DictValue(ADoc, intent, 'DestOutputProfile');
    if DictValue(ADoc, profile, 'N') <> nil then
      Result := DictValue(ADoc, profile, 'N').AsInteger;
    exit;
  end;
end;

procedure MergeDictKeys(ADoc: TCosDocument; ATarget: TCosObject; const AKey: String; ASource: TCosObject);
var
  src, dst: TCosObject;
  i, dummy: Integer;
begin
  src := DictValue(ADoc, ASource, AKey);
  if (src = nil) or not src.IsDict then
    exit;
  dst := IndirectDict(ADoc, ATarget, AKey, True, dummy);
  for i := 0 to src.Count - 1 do
  begin
    if dst.Get(src.Keys[i]) = nil then
      dst.Put(src.Keys[i], src.Items[i].Clone);
  end;
end;

procedure AddPageAnnotsDestsExplicit(ADoc: TCosDocument; ACatalog: TCosObject; APages: TCosIntList);
var
  i, j: Integer;
  annots, annot: TCosObject;
begin
  for i := 0 to APages.Count - 1 do
  begin
    annots := DictValue(ADoc, ADoc.GetObject(APages[i]), 'Annots');
    if (annots = nil) or (annots.Kind <> ckArray) then
      continue;
    for j := 0 to annots.Count - 1 do
    begin
      annot := ADoc.Resolve(annots.Items[j]);
      if (annot <> nil) and annot.IsDict then
        MakeDestExplicit(ADoc, ACatalog, annot);
    end;
  end;
end;

function HasOnlyElemKids(ADoc: TCosDocument; AElem: TCosObject): Boolean;
var
  kids, kid: TCosObject;
  i: Integer;
begin
  kids := StructKids(ADoc, AElem);
  try
    Result := kids.Count > 0;
    for i := 0 to kids.Count - 1 do
    begin
      kid := ADoc.Resolve(kids.Items[i]);
      if (kids.Items[i].Kind <> ckRef) or (kid = nil) or not kid.IsDict or NameIs(DictValue(ADoc, kid, 'Type'), 'MCR') or
        NameIs(DictValue(ADoc, kid, 'Type'), 'OBJR') then
        Result := False;
    end;
  finally
    kids.Free;
  end;
end;

procedure AppendStructKid(ADoc: TCosDocument; ATargetKids, AKidRef: TCosObject; AParentNum: Integer; const ALang: String);
var
  elem: TCosObject;
begin
  elem := ADoc.Resolve(AKidRef);
  if (elem = nil) or not elem.IsDict then
    exit;
  elem.Put('P', TCosObject.NewRef(AParentNum));
  if (ALang <> '') and (elem.Get('Lang') = nil) then
    elem.Put('Lang', TCosObject.NewString(ALang));
  ATargetKids.Add(AKidRef.Clone);
end;

{ Appends the top-level elements of ASrcRoot to ATargetKids. When AUnwrapAs
  is set and the source has a single top-level element of that type, its
  children are moved instead, so the result keeps one root element. }
procedure MergeStructKids(ADoc: TCosDocument; ASrcRoot, ATargetKids: TCosObject; AParentNum: Integer;
  const AUnwrapAs, ALang: String);
var
  top, sub, elem: TCosObject;
  i: Integer;
  subLang: String;
begin
  top := StructKids(ADoc, ASrcRoot);
  try
    elem := nil;
    if (AUnwrapAs <> '') and (top.Count = 1) then
      elem := ADoc.Resolve(top.Items[0]);
    if (elem <> nil) and elem.IsDict and NameIs(DictValue(ADoc, elem, 'S'), AUnwrapAs) and HasOnlyElemKids(ADoc, elem) then
    begin
      subLang := ALang;
      if DictValue(ADoc, elem, 'Lang') <> nil then
        subLang := DictValue(ADoc, elem, 'Lang').Value;
      sub := StructKids(ADoc, elem);
      try
        for i := 0 to sub.Count - 1 do
          AppendStructKid(ADoc, ATargetKids, sub.Items[i], AParentNum, subLang);
      finally
        sub.Free;
      end;
    end
    else
    begin
      for i := 0 to top.Count - 1 do
        AppendStructKid(ADoc, ATargetKids, top.Items[i], AParentNum, ALang);
    end;
  finally
    top.Free;
  end;
end;

procedure CosMerge(ATarget: TCosDocument; const AOthers: array of TCosDocument);
var
  docElem, docKids: TCosObject;
  docNum: Integer;
  docType, applyLang: String;
  cat, srcCat, root, srcRoot, kids, kid, elem, srcNames, tmp, labelDict: TCosObject;
  pages, srcPages: TCosIntList;
  outline, srcOutline: TCosOutlineNodeList;
  ptKeys, ptValues, efKeys, efValues, idKeys, idValues, plKeys, plValues, keys, values: TCosObjectList;
  af, fields, form: TCosObject;
  i, j, k, offset, rootNum, srcCatNum, components, dummy, pageStart: Integer;
  lang, srcLang: String;
  keyText: String;
  unique: Boolean;
  anyLabels: Boolean;
begin
  cat := ATarget.Catalog;
  if cat = nil then
    raise EPdfiumError.Create('PDF/A merge: the document catalog is missing.');
  components := OutputIntentComponents(ATarget);
  pages := FlattenPages(ATarget, cat);
  outline := TCosOutlineNodeList.Create(True);
  ptKeys := TCosObjectList.Create(True);
  ptValues := TCosObjectList.Create(True);
  efKeys := TCosObjectList.Create(True);
  efValues := TCosObjectList.Create(True);
  idKeys := TCosObjectList.Create(True);
  idValues := TCosObjectList.Create(True);
  plKeys := TCosObjectList.Create(True);
  plValues := TCosObjectList.Create(True);
  keys := TCosObjectList.Create(True);
  values := TCosObjectList.Create(True);
  try
    LoadOutline(ATarget, cat, outline);
    root := IndirectDict(ATarget, cat, 'StructTreeRoot', True, rootNum);
    root.Put('Type', TCosObject.NewName('StructTreeRoot'));
    offset := StructNextKey(ATarget, cat);
    CollectTree(ATarget, DictValue(ATarget, root, 'ParentTree'), 'Nums', ptKeys, ptValues, 0);
    CollectTree(ATarget, DictValue(ATarget, root, 'IDTree'), 'Names', idKeys, idValues, 0);
    CollectTree(ATarget, DictValue(ATarget, DictValue(ATarget, cat, 'Names'), 'EmbeddedFiles'), 'Names', efKeys, efValues, 0);
    CollectTree(ATarget, DictValue(ATarget, cat, 'PageLabels'), 'Nums', plKeys, plValues, 0);
    anyLabels := plKeys.Count > 0;
    kids := StructKids(ATarget, root);
    for i := 0 to kids.Count - 1 do
    begin
      elem := ATarget.Resolve(kids.Items[i]);
      if (elem <> nil) and elem.IsDict then
        elem.Put('P', TCosObject.NewRef(rootNum));
    end;
    docElem := nil;
    docKids := nil;
    docNum := 0;
    docType := '';
    if (kids.Count = 1) and (kids.Items[0].Kind = ckRef) then
    begin
      docElem := ATarget.Resolve(kids.Items[0]);
      if (docElem <> nil) and docElem.IsDict and (DictValue(ATarget, docElem, 'S') <> nil) and
        (DictValue(ATarget, docElem, 'S').Kind = ckName) then
      begin
        docNum := kids.Items[0].RefNum;
        docType := DictValue(ATarget, docElem, 'S').Value;
        docKids := StructKids(ATarget, docElem);
      end
      else
        docElem := nil;
    end;
    af := ArrayValue(ATarget, cat, 'AF');
    lang := '';
    if DictValue(ATarget, cat, 'Lang') <> nil then
      lang := DictValue(ATarget, cat, 'Lang').Value;
    try
      for i := 0 to High(AOthers) do
      begin
        if OutputIntentComponents(AOthers[i]) <> components then
          raise EPdfiumError.Create(Format('PDF/A merge: source %d uses an output intent with a different number of ' +
            'color components (%d vs. %d).', [i + 1, OutputIntentComponents(AOthers[i]), components]));
        srcCat := AOthers[i].Catalog;
        srcPages := FlattenPages(AOthers[i], srcCat);
        try
          AddPageAnnotsDestsExplicit(AOthers[i], srcCat, srcPages);
          srcOutline := TCosOutlineNodeList.Create(True);
          try
            LoadOutline(AOthers[i], srcCat, srcOutline);
            ForEachOutlineItem(AOthers[i], srcCat, srcOutline);
          finally
            srcOutline.Free;
          end;
        finally
          srcPages.Free;
        end;
        srcCatNum := ImportDocument(ATarget, AOthers[i], offset);
        srcCat := ATarget.GetObject(srcCatNum);
        pageStart := pages.Count;
        srcPages := FlattenPages(ATarget, srcCat);
        try
          for j := 0 to srcPages.Count - 1 do
            pages.Add(srcPages[j]);
        finally
          srcPages.Free;
        end;
        LoadOutline(ATarget, srcCat, outline);
        srcRoot := DictValue(ATarget, srcCat, 'StructTreeRoot');
        srcLang := '';
        if DictValue(ATarget, srcCat, 'Lang') <> nil then
          srcLang := DictValue(ATarget, srcCat, 'Lang').Value;
        if srcRoot <> nil then
        begin
          applyLang := '';
          if srcLang <> lang then
            applyLang := srcLang;
          if docElem <> nil then
            MergeStructKids(ATarget, srcRoot, docKids, docNum, docType, applyLang)
          else
            MergeStructKids(ATarget, srcRoot, kids, rootNum, '', applyLang);
          CollectTree(ATarget, DictValue(ATarget, srcRoot, 'ParentTree'), 'Nums', keys, values, 0);
          for j := 0 to keys.Count - 1 do
          begin
            ptKeys.Add(TCosObject.NewInteger(keys[j].AsInteger + offset));
            ptValues.Add(values[j].Clone);
          end;
          keys.Clear;
          values.Clear;
          CollectTree(ATarget, DictValue(ATarget, srcRoot, 'IDTree'), 'Names', keys, values, 0);
          for j := 0 to keys.Count - 1 do
          begin
            unique := True;
            for k := 0 to idKeys.Count - 1 do
            begin
              if idKeys[k].Value = keys[j].Value then
                unique := False;
            end;
            if unique then
            begin
              idKeys.Add(keys[j].Clone);
              idValues.Add(values[j].Clone);
            end;
          end;
          keys.Clear;
          values.Clear;
          MergeDictKeys(ATarget, root, 'RoleMap', srcRoot);
          MergeDictKeys(ATarget, root, 'ClassMap', srcRoot);
        end;
        offset := offset + StructNextKey(ATarget, srcCat);
        srcNames := DictValue(ATarget, srcCat, 'Names');
        CollectTree(ATarget, DictValue(ATarget, srcNames, 'EmbeddedFiles'), 'Names', keys, values, 0);
        for j := 0 to keys.Count - 1 do
        begin
          keyText := keys[j].Value;
          k := 1;
          repeat
            unique := True;
            for dummy := 0 to efKeys.Count - 1 do
            begin
              if efKeys[dummy].Value = keyText then
                unique := False;
            end;
            if not unique then
            begin
              Inc(k);
              keyText := keys[j].Value + ' (' + IntToStr(k) + ')';
            end;
          until unique;
          efKeys.Add(TCosObject.NewString(keyText, keys[j].FHex));
          efValues.Add(values[j].Clone);
        end;
        keys.Clear;
        values.Clear;
        tmp := ArrayValue(ATarget, srcCat, 'AF');
        try
          for j := 0 to tmp.Count - 1 do
            af.Add(tmp.Items[j].Clone);
        finally
          tmp.Free;
        end;
        CollectTree(ATarget, DictValue(ATarget, srcCat, 'PageLabels'), 'Nums', keys, values, 0);
        if keys.Count > 0 then
          anyLabels := True;
        if (keys.Count = 0) or (keys[0].AsInteger <> 0) then
        begin
          labelDict := TCosObject.NewDict;
          labelDict.Put('S', TCosObject.NewName('D'));
          labelDict.Put('St', TCosObject.NewInteger(pageStart + 1));
          plKeys.Add(TCosObject.NewInteger(pageStart));
          plValues.Add(labelDict);
        end;
        for j := 0 to keys.Count - 1 do
        begin
          plKeys.Add(TCosObject.NewInteger(keys[j].AsInteger + pageStart));
          plValues.Add(values[j].Clone);
        end;
        keys.Clear;
        values.Clear;
        fields := DictValue(ATarget, DictValue(ATarget, srcCat, 'AcroForm'), 'Fields');
        if (fields <> nil) and (fields.Kind = ckArray) and (fields.Count > 0) then
        begin
          form := IndirectDict(ATarget, cat, 'AcroForm', True, dummy);
          tmp := ArrayValue(ATarget, form, 'Fields');
          for j := 0 to fields.Count - 1 do
            tmp.Add(fields.Items[j].Clone);
          form.Put('Fields', tmp);
          MergeDictKeys(ATarget, form, 'DR', DictValue(ATarget, srcCat, 'AcroForm'));
        end;
      end;
      root.Put('K', kids);
      kids := nil;
      if docElem <> nil then
      begin
        docElem.Put('K', docKids);
        docKids := nil;
      end;
      root.Put('ParentTree', TCosObject.NewRef(ATarget.AddObject(BuildFlatTree('Nums', ptKeys, ptValues))));
      root.Put('ParentTreeNextKey', TCosObject.NewInteger(offset));
      if idKeys.Count > 0 then
        root.Put('IDTree', TCosObject.NewRef(ATarget.AddObject(BuildFlatTree('Names', idKeys, idValues))));
      if efKeys.Count > 0 then
      begin
        srcNames := IndirectDict(ATarget, cat, 'Names', True, dummy);
        srcNames.Put('EmbeddedFiles', BuildFlatTree('Names', efKeys, efValues));
      end;
      if af.Count > 0 then
      begin
        cat.Put('AF', af);
        af := nil;
      end;
      if anyLabels and ((plKeys.Count = 0) or (plKeys[0].AsInteger <> 0)) then
      begin
        labelDict := TCosObject.NewDict;
        labelDict.Put('S', TCosObject.NewName('D'));
        plKeys.Insert(0, TCosObject.NewInteger(0));
        plValues.Insert(0, labelDict);
      end;
      if anyLabels then
        cat.Put('PageLabels', BuildFlatTree('Nums', plKeys, plValues))
      else
        cat.Remove('PageLabels');
      SetOutline(ATarget, cat, outline);
      SetPagesNode(ATarget, cat, pages);
    finally
      docKids.Free;
      kids.Free;
      af.Free;
    end;
  finally
    values.Free;
    keys.Free;
    plValues.Free;
    plKeys.Free;
    idValues.Free;
    idKeys.Free;
    efValues.Free;
    efKeys.Free;
    ptValues.Free;
    ptKeys.Free;
    outline.Free;
    pages.Free;
  end;
end;

end.
