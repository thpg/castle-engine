unit CastleShaderPreparation;

{$I castleconf.inc}

interface

uses SysUtils;

type
  EShaderPreparationRequired = class(Exception);
  TShaderPreparationStatistics = record
    Epoch, CompileAttempts, CompileCalls, LinkAttempts, LinkCalls: QWord;
    BinaryAttempts, BinaryCalls, PipelineAttempts, PipelineCalls, ActiveViolations: QWord;
    LibraryEnabled, Sealed: Boolean;
    Reason, LastOperation: String;
  end;

{ The application owns this boundary. Camera look-ahead and ordinary resource
  uploads do NOT grant permission to compile shaders in a sealed world. }
procedure BeginShaderPreparation(const Reason: String);
procedure SealShaderPreparation;
procedure ShaderPreparationContextClosed;
function ShaderPreparationStatistics: TShaderPreparationStatistics;
function ShaderProgramResidencyEnabled: Boolean;
procedure ShaderCompilationRequested(const Owner: String);
procedure ShaderLinkRequested(const Owner: String);
procedure ShaderBinaryLoadRequested(const Owner: String);
{ Backend pipeline requests are counted separately from GL compilation/linking.
  Count is the number of fixed pipelines the following backend call can create. }
procedure ShaderPipelineCreationRequested(const Owner: String; const Count: Cardinal);

implementation

var Stats: TShaderPreparationStatistics;

procedure BeginShaderPreparation(const Reason: String);
begin
  Inc(Stats.Epoch);
  Stats.LibraryEnabled := True;
  Stats.Sealed := False;
  Stats.Reason := Reason;
end;

procedure SealShaderPreparation;
begin
  if not Stats.LibraryEnabled then
    raise EShaderPreparationRequired.Create('Shader preparation has not started');
  Stats.Sealed := True;
end;

procedure ShaderPreparationContextClosed;
begin
  { An Android context loss invalidates ALL previously prepared programs. }
  Stats.Sealed := False;
  Inc(Stats.Epoch);
  Stats.Reason := 'graphics context closed';
end;

function ShaderPreparationStatistics: TShaderPreparationStatistics;
begin
  Result := Stats;
end;

function ShaderProgramResidencyEnabled: Boolean;
begin
  Result := Stats.LibraryEnabled;
end;

procedure CheckPreparation(const Operation, Owner: String);
begin
  Stats.LastOperation := Operation + ': ' + Owner;
  if Stats.Sealed then
  begin
    Inc(Stats.ActiveViolations);
    raise EShaderPreparationRequired.Create('Unprepared shader in active world (' +
      Stats.LastOperation + '), preparation epoch ' + IntToStr(Stats.Epoch));
  end;
end;

procedure ShaderCompilationRequested(const Owner: String);
begin
  Inc(Stats.CompileAttempts);
  CheckPreparation('source compile', Owner);
  Inc(Stats.CompileCalls);
end;

procedure ShaderLinkRequested(const Owner: String);
begin
  Inc(Stats.LinkAttempts);
  CheckPreparation('program link', Owner);
  Inc(Stats.LinkCalls);
end;

procedure ShaderBinaryLoadRequested(const Owner: String);
begin
  Inc(Stats.BinaryAttempts);
  CheckPreparation('program binary load', Owner);
  Inc(Stats.BinaryCalls);
end;

procedure ShaderPipelineCreationRequested(const Owner: String; const Count: Cardinal);
begin
  if Count = 0 then Exit;
  Inc(Stats.PipelineAttempts, Count);
  CheckPreparation('backend pipeline creation', Owner);
  Inc(Stats.PipelineCalls, Count);
end;

end.
