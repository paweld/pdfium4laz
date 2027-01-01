unit PdfiumMerge;

{$mode objfpc}{$H+}{$inline on}

interface

uses
  Classes, SysUtils, PdfiumLib, PdfiumCore, PdfiumPdfA;

{ AConformance other than pdfaNone: every source must be PDF/A-3 of at least
  that level (EPdfiumError otherwise) and the result is written with that
  level, keeping the structure tree, outlines, embedded files and the first
  source's XMP/output intent. }
procedure PdfMergeStreams(const ASources: array of TStream; ADest: TStream; AConformance: TPdfA3Conformance = pdfaNone);
procedure PdfMergeFiles(const ASourceFiles: array of String; const AOutputFile: String; AConformance: TPdfA3Conformance = pdfaNone);

procedure PdfSplitToStream(ASource: TStream; const APages: array of Integer; ADest: TStream; AConformance: TPdfA3Conformance = pdfaNone); overload;
procedure PdfSplitToStream(ASource: TStream; AFirstPage, ALastPage: Integer; ADest: TStream; AConformance: TPdfA3Conformance = pdfaNone); overload;

procedure PdfSplitPages(const ASourceFile: String; const AOutputDir: String; const APages: array of Integer; AConformance: TPdfA3Conformance = pdfaNone); overload;
procedure PdfSplitRange(const ASourceFile: String; const AOutputFile: String; AFirstPage, ALastPage: Integer; AConformance: TPdfA3Conformance = pdfaNone); overload;

implementation

function CreateEmptyDocument: FPDF_DOCUMENT;
begin
  PdfiumGlobalLock.Enter;
  try
    Result := FPDF_CreateNewDocument();
  finally
    PdfiumGlobalLock.Leave;
  end;
  if Result = nil then
    raise EPdfiumError.Create('Could not create an empty document.');
end;

type
  TStreamFileWrite = record
    Base: FPDF_FILEWRITE;
    Stream: TStream;
  end;
  PStreamFileWrite = ^TStreamFileWrite;

function StreamWriteBlockCallback(AThis: PFPDF_FILEWRITE; AData: Pointer; ASize: FPDF_ULONG): Integer; cdecl;
begin
  PStreamFileWrite(AThis)^.Stream.WriteBuffer(AData^, ASize);
  Result := 1;
end;

procedure SaveDocumentToStream(ADocHandle: FPDF_DOCUMENT; ADest: TStream);
var
  sfw: TStreamFileWrite;
  ok: FPDF_BOOL;
begin
  sfw.Base.version := 1;
  sfw.Base.WriteBlock := @StreamWriteBlockCallback;
  sfw.Stream := ADest;
  PdfiumGlobalLock.Enter;
  try
    ok := FPDF_SaveAsCopy(ADocHandle, @sfw.Base, 0);
  finally
    PdfiumGlobalLock.Leave;
  end;
  if ok = 0 then
    raise EPdfiumError.Create('Could not save the resulting document.');
end;

function LoadPdfA3Source(ASource: TStream; const AContext: String; ALevel: TPdfA3Conformance): TCosDocument;
var
  doc: TPdfDocument;
  reason: String;
  level: TPdfA3Conformance;
begin
  doc := TPdfDocument.Create;
  try
    doc.LoadFromStream(ASource);
    level := doc.PdfA3Conformance(reason);
    if level = pdfaNone then
      raise EPdfiumError.Create(Format('%s is not PDF/A-3 - %s.', [AContext, reason]));
    if level < ALevel then
      raise EPdfiumError.Create(Format('%s is %s, lower than the requested %s.', [AContext, PDFA3_CONFORMANCE_NAMES[level],
        PDFA3_CONFORMANCE_NAMES[ALevel]]));
    Result := doc.CreateCosDocument;
  finally
    doc.Free;
  end;
end;

procedure PdfMergeStreamsPdfA3(const ASources: array of TStream; ADest: TStream; ALevel: TPdfA3Conformance);
var
  docs: array of TCosDocument;
  i: Integer;
begin
  SetLength(docs, Length(ASources));
  try
    for i := 0 to High(ASources) do
      docs[i] := LoadPdfA3Source(ASources[i], Format('PdfMergeStreams: source %d', [i]), ALevel);
    CosMerge(docs[0], docs[1..High(docs)]);
    docs[0].Version := '1.7';
    CosApplyPdfA3(docs[0], nil, Now, ALevel);
    docs[0].SaveToStream(ADest);
  finally
    for i := 0 to High(docs) do
      docs[i].Free;
  end;
end;

procedure PdfSplitToStreamPdfA3(ASource: TStream; const APages: array of Integer; ADest: TStream; ALevel: TPdfA3Conformance);
var
  doc: TCosDocument;
  excluded: TBits;
begin
  doc := LoadPdfA3Source(ASource, 'PdfSplitToStream: the source', ALevel);
  excluded := TBits.Create;
  try
    CosSplit(doc, APages, excluded);
    doc.Version := '1.7';
    CosApplyPdfA3(doc, nil, Now, ALevel);
    doc.SaveToStream(ADest, excluded);
  finally
    excluded.Free;
    doc.Free;
  end;
end;

procedure PdfMergeStreams(const ASources: array of TStream; ADest: TStream; AConformance: TPdfA3Conformance);
var
  ms: TMemoryStream;
  destDoc: TPdfDocument;
  srcDoc: TPdfDocument;
  i, insertAt: Integer;
  imported: FPDF_BOOL;
begin
  PdfiumEnsureInitialized;
  if Length(ASources) = 0 then
    raise EPdfiumError.Create('PdfMergeStreams: ASources must not be empty.');
  if AConformance <> pdfaNone then
  begin
    PdfMergeStreamsPdfA3(ASources, ADest, AConformance);
    exit;
  end;
  // The first source doubles as the growing destination document.
  destDoc := TPdfDocument.Create;
  try
    destDoc.LoadFromStream(ASources[0]);
    insertAt := destDoc.PageCount;
    for i := 1 to High(ASources) do
    begin
      srcDoc := TPdfDocument.Create;
      try
        srcDoc.LoadFromStream(ASources[i]);
        PdfiumGlobalLock.Enter;
        try
          imported := FPDF_ImportPages(destDoc.Handle, srcDoc.Handle, nil, insertAt);
        finally
          PdfiumGlobalLock.Leave;
        end;
        if imported = 0 then
          raise EPdfiumError.Create(Format('PdfMergeStreams: failed to import pages from source %d.', [i]));
        Inc(insertAt, srcDoc.PageCount);
      finally
        srcDoc.Free;
      end;
    end;
    ms := TMemoryStream.Create;
    try
      SaveDocumentToStream(destDoc.Handle, ms);
      PdfCopyWithoutPdfAIdentification(ms, ADest);
    finally
      ms.Free;
    end;
  finally
    destDoc.Free;
  end;
end;

procedure PdfMergeFiles(const ASourceFiles: array of String; const AOutputFile: String; AConformance: TPdfA3Conformance);
var
  streams: array of TStream;
  destStream: TFileStream;
  i: Integer;
begin
  if Length(ASourceFiles) = 0 then
    raise EPdfiumError.Create('PdfMergeFiles: ASourceFiles must not be empty.');
  SetLength(streams, Length(ASourceFiles));
  try
    for i := 0 to High(ASourceFiles) do
      streams[i] := TFileStream.Create(ASourceFiles[i], fmOpenRead or fmShareDenyWrite);
    destStream := TFileStream.Create(AOutputFile, fmCreate);
    try
      PdfMergeStreams(streams, destStream, AConformance);
    finally
      destStream.Free;
    end;
  finally
    for i := 0 to High(streams) do
      streams[i].Free;
  end;
end;

procedure PdfSplitToStream(ASource: TStream; const APages: array of Integer; ADest: TStream; AConformance: TPdfA3Conformance);
var
  destDoc: FPDF_DOCUMENT;
  srcDoc: TPdfDocument;
  indices: array of Integer;
  i: Integer;
  imported: FPDF_BOOL;
begin
  PdfiumEnsureInitialized;
  if Length(APages) = 0 then
    raise EPdfiumError.Create('PdfSplitToStream: APages must not be empty.');
  if AConformance <> pdfaNone then
  begin
    PdfSplitToStreamPdfA3(ASource, APages, ADest, AConformance);
    exit;
  end;
  SetLength(indices, Length(APages));
  for i := 0 to High(APages) do
    indices[i] := APages[i];

  destDoc := CreateEmptyDocument;
  try
    srcDoc := TPdfDocument.Create;
    try
      srcDoc.LoadFromStream(ASource);
      PdfiumGlobalLock.Enter;
      try
        imported := FPDF_ImportPagesByIndex(destDoc, srcDoc.Handle, @indices[0], Length(indices), 0);
      finally
        PdfiumGlobalLock.Leave;
      end;
      if imported = 0 then
        raise EPdfiumError.Create('PdfSplitToStream: failed to import the requested pages.');
    finally
      srcDoc.Free;
    end;
    SaveDocumentToStream(destDoc, ADest);
  finally
    PdfiumGlobalLock.Enter;
    try
      FPDF_CloseDocument(destDoc);
    finally
      PdfiumGlobalLock.Leave;
    end;
  end;
end;

procedure PdfSplitToStream(ASource: TStream; AFirstPage, ALastPage: Integer; ADest: TStream; AConformance: TPdfA3Conformance);
var
  indices: array of Integer;
  i, n: Integer;
begin
  if ALastPage < AFirstPage then
    raise EPdfiumError.Create('PdfSplitToStream: ALastPage must not be less than AFirstPage.');
  n := ALastPage - AFirstPage + 1;
  SetLength(indices, n);
  for i := 0 to n - 1 do
    indices[i] := AFirstPage + i;
  PdfSplitToStream(ASource, indices, ADest, AConformance);
end;

procedure PdfSplitPages(const ASourceFile: String; const AOutputDir: String; const APages: array of Integer; AConformance: TPdfA3Conformance);
var
  srcStream: TFileStream;
  destStream: TFileStream;
  i: Integer;
  outPath: String;
begin
  srcStream := TFileStream.Create(ASourceFile, fmOpenRead or fmShareDenyWrite);
  try
    for i := 0 to High(APages) do
    begin
      outPath := IncludeTrailingPathDelimiter(AOutputDir) + Format('page_%.4d.pdf', [APages[i] + 1]);
      destStream := TFileStream.Create(outPath, fmCreate);
      try
        srcStream.Position := 0;
        PdfSplitToStream(srcStream, [APages[i]], destStream, AConformance);
      finally
        destStream.Free;
      end;
    end;
  finally
    srcStream.Free;
  end;
end;

procedure PdfSplitRange(const ASourceFile: String; const AOutputFile: String; AFirstPage, ALastPage: Integer; AConformance: TPdfA3Conformance);
var
  srcStream, destStream: TFileStream;
begin
  srcStream := TFileStream.Create(ASourceFile, fmOpenRead or fmShareDenyWrite);
  try
    destStream := TFileStream.Create(AOutputFile, fmCreate);
    try
      PdfSplitToStream(srcStream, AFirstPage, ALastPage, destStream, AConformance);
    finally
      destStream.Free;
    end;
  finally
    srcStream.Free;
  end;
end;

end.
