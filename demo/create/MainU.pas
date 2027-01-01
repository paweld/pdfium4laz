unit MainU;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Forms, Controls, Graphics, Dialogs, StdCtrls, ExtCtrls,
  PdfiumCore, PdfiumViewer;

type

  { TMainF }

  TMainF = class(TForm)
    btnCreate: TButton;
    btnSave: TButton;
    mmLog: TMemo;
    PdfViewer1: TPdfViewer;
    pnlContents: TPanel;
    pnlTop: TPanel;
    SaveDialog1: TSaveDialog;
    procedure btnCreateClick(Sender: TObject);
    procedure btnSaveClick(Sender: TObject);
    procedure FormCreate(Sender: TObject);
    procedure FormDestroy(Sender: TObject);
  private
    FPdfStream: TMemoryStream; // the created PDF; FPdfDoc reads from it
    FPdfDoc: TPdfDocument;     // what the viewer shows
    procedure CloseDocument;
    procedure Log(const AText: String);
  end;

var
  MainF: TMainF;

implementation

uses
  CreatePdfU;

{$R *.lfm}

{ TMainF }

procedure TMainF.Log(const AText: String);
begin
  mmLog.Lines.Add(AText);
end;

procedure TMainF.FormCreate(Sender: TObject);
begin
  FPdfStream := TMemoryStream.Create;
end;

procedure TMainF.FormDestroy(Sender: TObject);
begin
  CloseDocument;
  FPdfStream.Free;
end;

{ Order matters: the viewer lets go of the document, the document of the stream. }
procedure TMainF.CloseDocument;
begin
  btnSave.Enabled := False;
  PdfViewer1.Document := nil;
  FreeAndNil(FPdfDoc);
  FPdfStream.Clear;
end;

{ Creates the PDF in memory and shows it; nothing is written to disk. }
procedure TMainF.btnCreateClick(Sender: TObject);
var
  fontFile: String;
  start, viewStart: Double;
begin
  btnCreate.Enabled := False;
  Screen.Cursor := crHourGlass;
  try
    CloseDocument;
    mmLog.Clear;
    Log('Creation started...');
    Application.ProcessMessages; // show the line before the work begins
    try
      fontFile := FindDefaultFont;
      if fontFile = '' then
        raise Exception.Create('No TrueType font found (Arial or DejaVu Sans).');
      Log('Font: ' + fontFile);
      start := NowMs; // messages above are not part of the measured time
      CreateDemoPdf(fontFile, '', FPdfStream, @Log);

      viewStart := NowMs;
      FPdfStream.Position := 0;
      FPdfDoc := TPdfDocument.Create;
      FPdfDoc.LoadFromStream(FPdfStream);
      PdfViewer1.Document := FPdfDoc;
      PdfViewer1.ZoomToFitWidth;

      Log(Format('Loading into the viewer: %.2f ms', [NowMs - viewStart]));

      btnSave.Enabled := True;
      Log(Format('PDF creation completed in %.2f ms.', [NowMs - start]));
    except
      on E: Exception do
      begin
        CloseDocument;
        Log('ERROR: ' + E.Message);
      end;
    end;
  finally
    Screen.Cursor := crDefault;
    btnCreate.Enabled := True;
  end;
end;

procedure TMainF.btnSaveClick(Sender: TObject);
begin
  if SaveDialog1.InitialDir = '' then
    SaveDialog1.InitialDir := ExtractFilePath(Application.ExeName);
  if not SaveDialog1.Execute then
    exit;
  try
    FPdfStream.SaveToFile(SaveDialog1.FileName);
    Log('File saved: ' + SaveDialog1.FileName);
  except
    on E: Exception do
      Log('ERROR: ' + E.Message);
  end;
end;

end.
