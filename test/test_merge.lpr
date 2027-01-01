program test_merge;

{$mode objfpc}{$H+}
{$APPTYPE CONSOLE}

{ Tests of PdfiumMerge: merge, split and their file versions.

  The source documents are generated with TPdfCreator. Each page carries a tag
  T: it is 200 + T points wide and holds T mod 10 rectangles, so its position
  and content can be checked in the result.

  Usage: test_merge [a.pdf b.pdf]

  The two optional files must be PDF/A-3: with them the PDF/A merge and split
  are tested too. Output files are written in the test_merge_out folder. }

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Classes, SysUtils, Graphics, PdfiumLib, PdfiumCore, PdfiumCreate, PdfiumPdfA, PdfiumMerge;

const
  OUT_DIR = 'test_merge_out';

type
  TTestProc = procedure;

var
  DocA, DocB, DocC: TMemoryStream; // tags 1,2,3 / 11,12 / 21
  Passed: Integer = 0;
  Failed: Integer = 0;

procedure Check(ACondition: Boolean; const AText: String);
begin
  if not ACondition then
    raise Exception.Create(AText);
end;

function PageHeight(ATag: Integer): Double;
begin
  if ATag = 2 then
    Result := 150  // one landscape page
  else
    Result := 300;
end;

function MakeDoc(const ATags: array of Integer): TMemoryStream;
var
  creator: TPdfCreator;
  page: TPdfPage;
  i, k: Integer;
begin
  Result := TMemoryStream.Create;
  creator := TPdfCreator.Create;
  try
    for i := 0 to High(ATags) do
    begin
      page := creator.AddPage(200 + ATags[i], PageHeight(ATags[i]));
      for k := 1 to ATags[i] mod 10 do
        creator.DrawRect(page, 10 + k * 20, 20, 12, 12, clBlue);
    end;
    creator.SaveToStream(Result);
  finally
    creator.Free;
  end;
end;

{ Checks number, order, size and content of the pages in AStream. }
procedure ExpectPages(AStream: TStream; const ATags: array of Integer);
var
  doc: TPdfDocument;
  page: TPdfPage;
  i: Integer;
begin
  AStream.Position := 0;
  doc := TPdfDocument.Create;
  try
    doc.LoadFromStream(AStream);
    Check(doc.PageCount = Length(ATags), Format('expected %d pages, found %d', [Length(ATags), doc.PageCount]));
    for i := 0 to High(ATags) do
    begin
      page := doc.Pages[i];
      Check((Abs(page.Width - (200 + ATags[i])) < 0.5) and (Abs(page.Height - PageHeight(ATags[i])) < 0.5),
        Format('page %d: expected tag %d, found size %.0f x %.0f', [i + 1, ATags[i], page.Width, page.Height]));
      Check(FPDFPage_CountObjects(page.Handle) = ATags[i] mod 10,
        Format('page %d: wrong number of objects', [i + 1]));
    end;
  finally
    doc.Free;
  end;
end;

procedure ExpectFile(const AFileName: String; const ATags: array of Integer);
var
  fs: TFileStream;
begin
  fs := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
  try
    ExpectPages(fs, ATags);
  finally
    fs.Free;
  end;
end;

function OutFile(const AName: String): String;
begin
  Result := IncludeTrailingPathDelimiter(OUT_DIR) + AName;
end;

procedure Rewind;
begin
  DocA.Position := 0;
  DocB.Position := 0;
  DocC.Position := 0;
end;

{ ---------------------------------------------------------------- merge ---- }

procedure TestMergeTwo;
var
  dest: TMemoryStream;
begin
  dest := TMemoryStream.Create;
  try
    Rewind;
    PdfMergeStreams([DocA, DocB], dest);
    ExpectPages(dest, [1, 2, 3, 11, 12]);
  finally
    dest.Free;
  end;
end;

procedure TestMergeThree;
var
  dest: TMemoryStream;
begin
  dest := TMemoryStream.Create;
  try
    Rewind;
    PdfMergeStreams([DocC, DocA, DocB], dest);
    ExpectPages(dest, [21, 1, 2, 3, 11, 12]);
  finally
    dest.Free;
  end;
end;

procedure TestMergeOne;
var
  dest: TMemoryStream;
begin
  dest := TMemoryStream.Create;
  try
    Rewind;
    PdfMergeStreams([DocB], dest);
    ExpectPages(dest, [11, 12]);
  finally
    dest.Free;
  end;
end;

procedure TestMergeNothing;
var
  dest: TMemoryStream;
  none: array of TStream;
  raised: Boolean;
begin
  dest := TMemoryStream.Create;
  try
    none := nil;
    raised := False;
    try
      PdfMergeStreams(none, dest);
    except
      on EPdfiumError do
        raised := True;
    end;
    Check(raised, 'an empty source list should raise EPdfiumError');
  finally
    dest.Free;
  end;
end;

{ ---------------------------------------------------------------- split ---- }

procedure SplitAndCheck(const AIndices, ATags: array of Integer);
var
  dest: TMemoryStream;
  header: String;
begin
  dest := TMemoryStream.Create;
  try
    Rewind;
    PdfSplitToStream(DocA, AIndices, dest);
    SetString(header, PAnsiChar(dest.Memory), 8);
    Check(header = '%PDF-1.7', 'unexpected header: ' + header);
    ExpectPages(dest, ATags);
  finally
    dest.Free;
  end;
end;

procedure TestSplitOne;
begin
  SplitAndCheck([1], [2]);
end;

procedure TestSplitReordered;
begin
  SplitAndCheck([2, 0], [3, 1]);
end;

procedure TestSplitAll;
begin
  SplitAndCheck([0, 1, 2], [1, 2, 3]);
end;

procedure TestSplitInterval;
var
  dest: TMemoryStream;
begin
  dest := TMemoryStream.Create;
  try
    Rewind;
    PdfSplitToStream(DocA, 1, 2, dest);
    ExpectPages(dest, [2, 3]);
  finally
    dest.Free;
  end;
end;

procedure ExpectSplitError(const AIndices: array of Integer; AConformance: TPdfA3Conformance);
var
  dest: TMemoryStream;
  raised: Boolean;
begin
  dest := TMemoryStream.Create;
  try
    Rewind;
    raised := False;
    try
      PdfSplitToStream(DocA, AIndices, dest, AConformance);
    except
      on EPdfiumError do
        raised := True;
    end;
    Check(raised, 'EPdfiumError expected');
  finally
    dest.Free;
  end;
end;

procedure TestSplitBadIndex;
begin
  ExpectSplitError([7], pdfaNone);
end;

procedure TestSplitNoPages;
var
  none: array of Integer;
begin
  none := nil;
  ExpectSplitError(none, pdfaNone);
end;

procedure TestSplitBadInterval;
var
  dest: TMemoryStream;
  raised: Boolean;
begin
  dest := TMemoryStream.Create;
  try
    Rewind;
    raised := False;
    try
      PdfSplitToStream(DocA, 2, 1, dest);
    except
      on EPdfiumError do
        raised := True;
    end;
    Check(raised, 'EPdfiumError expected');
  finally
    dest.Free;
  end;
end;

procedure TestSplitThenMerge;
var
  first, rest, dest: TMemoryStream;
begin
  first := TMemoryStream.Create;
  rest := TMemoryStream.Create;
  dest := TMemoryStream.Create;
  try
    Rewind;
    PdfSplitToStream(DocA, [0], first);
    DocA.Position := 0;
    PdfSplitToStream(DocA, 1, 2, rest);
    first.Position := 0;
    rest.Position := 0;
    PdfMergeStreams([first, rest], dest);
    ExpectPages(dest, [1, 2, 3]);
  finally
    dest.Free;
    rest.Free;
    first.Free;
  end;
end;

{ ---------------------------------------------------------------- files ---- }

procedure TestMergeFiles;
begin
  Rewind;
  DocA.SaveToFile(OutFile('a.pdf'));
  DocB.SaveToFile(OutFile('b.pdf'));
  PdfMergeFiles([OutFile('a.pdf'), OutFile('b.pdf')], OutFile('merged.pdf'));
  ExpectFile(OutFile('merged.pdf'), [1, 2, 3, 11, 12]);
end;

procedure TestSplitPagesFiles;
begin
  Rewind;
  DocA.SaveToFile(OutFile('a.pdf'));
  PdfSplitPages(OutFile('a.pdf'), OUT_DIR, [0, 2]);
  ExpectFile(OutFile('page_0001.pdf'), [1]);
  ExpectFile(OutFile('page_0003.pdf'), [3]);
end;

procedure TestSplitRangeFile;
begin
  Rewind;
  DocA.SaveToFile(OutFile('a.pdf'));
  PdfSplitRange(OutFile('a.pdf'), OutFile('range.pdf'), 0, 1);
  ExpectFile(OutFile('range.pdf'), [1, 2]);
end;

{ ---------------------------------------------------------------- PDF/A ---- }

procedure TestPdfARejected;
var
  dest: TMemoryStream;
  raised: Boolean;
begin
  dest := TMemoryStream.Create;
  try
    Rewind;
    raised := False;
    try
      PdfMergeStreams([DocA, DocB], dest, pdfa3b);
    except
      on EPdfiumError do
        raised := True;
    end;
    Check(raised, 'merge: sources that are not PDF/A-3 should be rejected');
  finally
    dest.Free;
  end;
  ExpectSplitError([0], pdfa3b);
end;

function PageCountOf(const AFileName: String; out ALevel: TPdfA3Conformance): Integer;
var
  doc: TPdfDocument;
begin
  doc := TPdfDocument.Create;
  try
    doc.LoadFromFile(AFileName);
    Result := doc.PageCount;
    ALevel := doc.PdfA3Conformance;
  finally
    doc.Free;
  end;
end;

procedure TestPdfAMergeSplit;
var
  level: TPdfA3Conformance;
  total: Integer;
begin
  total := PageCountOf(ParamStr(1), level) + PageCountOf(ParamStr(2), level);
  PdfMergeFiles([ParamStr(1), ParamStr(2)], OutFile('merged_pdfa.pdf'), pdfa3b);
  Check(PageCountOf(OutFile('merged_pdfa.pdf'), level) = total, 'merge: wrong page count');
  Check(level >= pdfa3b, 'merge: the result is not PDF/A-3');
  PdfSplitRange(ParamStr(1), OutFile('split_pdfa.pdf'), 0, 0, pdfa3b);
  Check(PageCountOf(OutFile('split_pdfa.pdf'), level) = 1, 'split: wrong page count');
  Check(level >= pdfa3b, 'split: the result is not PDF/A-3');
end;

{ ----------------------------------------------------------------- main ---- }

procedure RunTest(const AName: String; ATest: TTestProc);
begin
  Write(Format('%-46s', [AName]));
  Flush(Output); // after a crash the last name shows where it happened
  try
    ATest();
    Inc(Passed);
    WriteLn('OK');
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAILED - ', E.ClassName, ': ', E.Message);
    end;
  end;
end;

begin
  try
    ForceDirectories(OUT_DIR);
    DocA := MakeDoc([1, 2, 3]);
    DocB := MakeDoc([11, 12]);
    DocC := MakeDoc([21]);
    try
      RunTest('Merge a single document', @TestMergeOne);
      RunTest('Merge two documents', @TestMergeTwo);
      RunTest('Merge three documents, order kept', @TestMergeThree);
      RunTest('Merge without sources', @TestMergeNothing);
      RunTest('Split one page', @TestSplitOne);
      RunTest('Split pages in a different order', @TestSplitReordered);
      RunTest('Split all pages', @TestSplitAll);
      RunTest('Split an interval', @TestSplitInterval);
      RunTest('Split a page that does not exist', @TestSplitBadIndex);
      RunTest('Split without pages', @TestSplitNoPages);
      RunTest('Split a reversed interval', @TestSplitBadInterval);
      RunTest('Split and merge again', @TestSplitThenMerge);
      RunTest('PdfMergeFiles', @TestMergeFiles);
      RunTest('PdfSplitPages', @TestSplitPagesFiles);
      RunTest('PdfSplitRange', @TestSplitRangeFile);
      RunTest('PDF/A requested on ordinary documents', @TestPdfARejected);
      if ParamCount >= 2 then
        RunTest('PDF/A merge and split', @TestPdfAMergeSplit)
      else
        WriteLn('PDF/A merge and split: skipped (pass two PDF/A-3 files)');
    finally
      DocC.Free;
      DocB.Free;
      DocA.Free;
    end;
    WriteLn;
    WriteLn(Format('RESULT: %d passed, %d failed', [Passed, Failed]));
    if Failed > 0 then
      ExitCode := 1;
  except
    on E: Exception do
    begin
      WriteLn('RESULT: setup failed - ', E.ClassName, ': ', E.Message);
      ExitCode := 1;
    end;
  end;
end.
