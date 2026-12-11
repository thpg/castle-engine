unit CastleComputeProgramCache;

{$I castleconf.inc}
{$if defined(ANDROID) or defined(OpenGLES) or defined(WASI) or defined(CASTLE_WEBASSEMBLY)}
  {$define NO_DESKTOP_COMPUTE}
{$endif}

interface
uses Classes;

{ The GL context owns the returned program. Callers own only their independent
  buffers, profile rows and dispatch arguments; they MUST NOT delete the program.
  Exact final source (including the compute ABI) identifies the shared code. }
function AcquireComputeProgram(const Source, Owner: AnsiString): Cardinal;
{ During preparation, submit a link once and poll its completion on later
  frames. On drivers without asynchronous status a single program can block. }
function PrepareComputeProgram(const Source, Owner: AnsiString): Boolean;

procedure CollectReadyComputeKeys(Destination:TStrings);
implementation

uses {$ifdef FPC}MD5,{$endif} SysUtils, CastleApplicationProperties, CastleRenderContext, CastleShaderPreparation
  {$ifndef NO_DESKTOP_COMPUTE}, CastleGL{$endif};

type
  TComputeEntry = record
    Digest:AnsiString;
    Source: AnsiString;
    Context: TObject;
    ProgramId, PendingShader: Cardinal;
  end;
  TComputeProgramCache = class
  private
    Entries: array of TComputeEntry;
    procedure ContextClose(Sender: TObject);
  public
    constructor Create;
    destructor Destroy; override;
    function Acquire(const Source, Owner: AnsiString; Wait: Boolean): Cardinal;
  end;

var Cache: TComputeProgramCache;

constructor TComputeProgramCache.Create;
begin
  inherited;
  ApplicationProperties.OnGLContextCloseObject.Add({$ifdef FPC}@{$endif}ContextClose);
end;

destructor TComputeProgramCache.Destroy;
begin
  ApplicationProperties.OnGLContextCloseObject.Remove({$ifdef FPC}@{$endif}ContextClose);
  ContextClose(nil);
  inherited;
end;

procedure TComputeProgramCache.ContextClose(Sender: TObject);
var I, J: Integer;
begin
  for I := High(Entries) downto 0 do
    if (Sender = nil) or (Entries[I].Context = RenderContext) then
    begin
      {$ifndef NO_DESKTOP_COMPUTE}
      if (Entries[I].Context <> nil) and (Entries[I].Context = RenderContext) then
      begin
        glDeleteProgram(Entries[I].ProgramId);
        if Entries[I].PendingShader<>0 then glDeleteShader(Entries[I].PendingShader);
      end;
      {$endif}
      for J := I to High(Entries) - 1 do Entries[J] := Entries[J + 1];
      SetLength(Entries, Length(Entries) - 1);
    end;
end;

function TComputeProgramCache.Acquire(const Source, Owner: AnsiString; Wait: Boolean): Cardinal;
{$ifndef NO_DESKTOP_COMPUTE}
var
  I, J, Status, InfoLength: Integer;
  Shader, ProgramId: Cardinal;
  SourcePtr: PChar;
  Info: AnsiString;
{$endif}
begin
  {$ifdef NO_DESKTOP_COMPUTE}
  raise EInvalidOperation.Create('Desktop compute programs are unavailable on this backend');
  {$else}
  if (RenderContext = nil) or not Assigned(glDispatchCompute) then
    raise EInvalidOperation.Create('Compute program requires a current GL4.3 context');
  I:=0;
  while I<Length(Entries) do begin
    if (Entries[I].Context=RenderContext) and (Entries[I].Source=Source) then Break;
    Inc(I);
  end;
  if I=Length(Entries) then
  begin
    ShaderCompilationRequested(String(Owner));
    ShaderLinkRequested(String(Owner));
    I:=Length(Entries);
    SetLength(Entries,I+1);
    Entries[I].Source:=Source;
    Entries[I].Context:=RenderContext;
    try
      Entries[I].PendingShader:=glCreateShader(GL_COMPUTE_SHADER);
      Entries[I].ProgramId:=glCreateProgram();
      SourcePtr:=PChar(Source);
      glShaderSource(Entries[I].PendingShader,1,@SourcePtr,nil);
      glCompileShader(Entries[I].PendingShader);
      glAttachShader(Entries[I].ProgramId,Entries[I].PendingShader);
      glLinkProgram(Entries[I].ProgramId);
    except
      if Entries[I].ProgramId<>0 then glDeleteProgram(Entries[I].ProgramId);
      if Entries[I].PendingShader<>0 then glDeleteShader(Entries[I].PendingShader);
      SetLength(Entries,I);
      raise;
    end;
  end;
  ProgramId:=Entries[I].ProgramId;
  Shader:=Entries[I].PendingShader;
  if Shader=0 then Exit(ProgramId);
  if not Wait and GL_ARB_parallel_shader_compile then
  begin
    glGetProgramiv(ProgramId,GL_COMPLETION_STATUS_ARB,@Status);
    if Status=0 then Exit(0);
  end;
  try
    glGetProgramiv(ProgramId, GL_LINK_STATUS, @Status);
    if Status = 0 then
    begin
      glGetShaderiv(Shader,GL_COMPILE_STATUS,@Status);
      if Status=0 then begin
        glGetShaderiv(Shader,GL_INFO_LOG_LENGTH,@InfoLength);
        SetLength(Info,InfoLength);
        if InfoLength>0 then glGetShaderInfoLog(Shader,InfoLength,nil,PChar(Info));
        raise EInvalidOperation.Create(String(Owner)+' compute compile: '+String(Info));
      end;
      glGetProgramiv(ProgramId, GL_INFO_LOG_LENGTH, @InfoLength);
      SetLength(Info, InfoLength);
      if InfoLength > 0 then glGetProgramInfoLog(ProgramId, InfoLength, nil, PChar(Info));
      raise EInvalidOperation.Create(String(Owner) + ' compute link: ' + String(Info));
    end;
    glDetachShader(ProgramId, Shader);
    glDeleteShader(Shader);
    Entries[I].PendingShader:=0;
    Result:=ProgramId;
  except
    glDeleteProgram(ProgramId);
    glDeleteShader(Shader);
    for J:=I to High(Entries)-1 do Entries[J]:=Entries[J+1];
    SetLength(Entries,Length(Entries)-1);
    raise;
  end;
  {$endif}
end;

function AcquireComputeProgram(const Source, Owner: AnsiString): Cardinal;
begin
  Result := Cache.Acquire(Source, Owner, True);
end;

function PrepareComputeProgram(const Source, Owner: AnsiString): Boolean;
begin
  Result:=Cache.Acquire(Source,Owner,False)<>0;
end;

procedure CollectReadyComputeKeys(Destination:TStrings);
var I:Integer;
begin
  {$ifdef FPC}
  for I:=0 to High(Cache.Entries) do
    with Cache.Entries[I] do if (Context=RenderContext) and (ProgramId<>0) and (PendingShader=0) then begin
      if Digest='' then Digest:='compute|'+MD5Print(MD5String(Source));
      Destination.Add(Digest);
    end;
  {$endif}
end;

initialization
  Cache := TComputeProgramCache.Create;
finalization
  FreeAndNil(Cache);
end.
