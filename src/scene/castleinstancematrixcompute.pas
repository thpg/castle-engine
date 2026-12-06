{ Batched optional GL 4.3 matrix preparation. Retains no actor/scene pointers. }
unit CastleInstanceMatrixCompute;
{$I castleconf.inc}
interface
uses CastleShaderPreparation, Classes,SysUtils,Generics.Collections,CastleVectors,CastleInstanceParameters;
type
  TInstanceMatrixJob=record Data:array[0..3]of Cardinal end;
  TInstanceMatrixCompute=class
  private
    FRows:TInstanceParameterVectors;
    FJobs:array of TInstanceMatrixJob;
    FRowsUsed,FJobsUsed:Integer;
    FMatrixKeys:{$ifdef FPC}specialize{$endif} TDictionary<String,Integer>;
    FProgram,FRowBuffer,FJobBuffer:Cardinal;
    FViewLocation,FCountLocation:Integer;
    FContext:TObject;
    function MatrixBase(const M:TMatrix4):Integer;
    function EnsureProgram(Wait: Boolean = True): Boolean;
    procedure ContextClose(Sender:TObject);
  public
    constructor Create;
    destructor Destroy;override;
    procedure Clear;
    procedure GLContextClose;
    function PrepareProgram(Wait: Boolean = True): Boolean;
    procedure Add(const ActorModel,ShapeLocal:TMatrix4;Destination:Integer);
    procedure Execute(TextureId:Cardinal;const View:TMatrix4;AtlasRows:Integer);
    class function Supported:Boolean;static;
    property Count:Integer read FJobsUsed;
  end;
implementation
uses Math,CastleApplicationProperties,CastleGLVersion,CastleRenderContext,CastleComputeProgramCache,
  {$ifdef OpenGLES}CastleGLES{$else}CastleGL{$endif};

constructor TInstanceMatrixCompute.Create;
begin
  inherited;
  FMatrixKeys:={$ifdef FPC}specialize{$endif} TDictionary<String,Integer>.Create;
  ApplicationProperties.OnGLContextCloseObject.Add({$ifdef FPC}@{$endif}ContextClose);
end;
destructor TInstanceMatrixCompute.Destroy;
begin
  ApplicationProperties.OnGLContextCloseObject.Remove({$ifdef FPC}@{$endif}ContextClose);
  ContextClose(nil);FMatrixKeys.Free;inherited;
end;
procedure TInstanceMatrixCompute.Clear;
begin FRowsUsed:=0;FJobsUsed:=0;FMatrixKeys.Clear end;
procedure TInstanceMatrixCompute.GLContextClose;
begin ContextClose(nil);Clear end;
class function TInstanceMatrixCompute.Supported:Boolean;
begin
  Result:=False;
  {$ifndef OpenGLES}
  Result:=(GLVersion<>nil)and GLVersion.AtLeast(4,3)and
    Assigned(glDispatchCompute)and Assigned(glBindImageTexture)and Assigned(glBindBufferBase);
  {$endif}
end;
procedure TInstanceMatrixCompute.ContextClose(Sender:TObject);
begin
  if(Sender<>nil)and(FContext<>nil)and(FContext<>RenderContext)then Exit;
  {$ifndef OpenGLES}
  if(FContext<>nil)and(FContext=RenderContext)then begin
    if FRowBuffer<>0 then glDeleteBuffers(1,@FRowBuffer);
    if FJobBuffer<>0 then glDeleteBuffers(1,@FJobBuffer);
  end;
  {$endif}
  FProgram:=0;FRowBuffer:=0;FJobBuffer:=0;FContext:=nil;
end;
function TInstanceMatrixCompute.MatrixBase(const M:TMatrix4):Integer;
var Key:String;C,R:Integer;
begin
  SetLength(Key,SizeOf(M));Move(M,Key[1],SizeOf(M));
  if FMatrixKeys.TryGetValue(Key,Result)then Exit;
  for C:=0 to 3 do for R:=0 to 3 do
    if IsNan(M.Data[C,R])or IsInfinite(M.Data[C,R])then
      raise EInstanceBatchUnsupported.Create('Non-finite instance matrix');
  if FRowsUsed+4>Length(FRows)then SetLength(FRows,Max(64,Length(FRows)*2));
  Result:=FRowsUsed;Move(M,FRows[Result],SizeOf(M));Inc(FRowsUsed,4);
  FMatrixKeys.Add(Key,Result);
end;
procedure TInstanceMatrixCompute.Add(const ActorModel,ShapeLocal:TMatrix4;Destination:Integer);
var J:TInstanceMatrixJob;
begin
  if Destination<0 then raise EInstanceBatchUnsupported.Create('Negative instance matrix destination');
  J.Data[0]:=MatrixBase(ActorModel);J.Data[1]:=MatrixBase(ShapeLocal);
  J.Data[2]:=Destination;J.Data[3]:=0;
  if FJobsUsed=Length(FJobs)then SetLength(FJobs,Max(64,Length(FJobs)*2));
  FJobs[FJobsUsed]:=J;Inc(FJobsUsed);
end;
function TInstanceMatrixCompute.EnsureProgram(Wait: Boolean): Boolean;
{$ifndef OpenGLES}
const Code:AnsiString=
  '#version 430 core'#10+
  'layout(local_size_x=64)in;'#10+
  'layout(std430,binding=0)readonly buffer Matrices{vec4 rows[];};'#10+
  'layout(std430,binding=1)readonly buffer Jobs{uvec4 jobs[];};'#10+
  'layout(rgba32f,binding=0)writeonly uniform image2D targetAtlas;'#10+
  'uniform mat4 viewMatrix;uniform uint jobCount;'#10+
  'mat4 matrixAt(uint b){return mat4(rows[b],rows[b+1u],rows[b+2u],rows[b+3u]);}'#10+
  'void put(uint b,vec4 v){imageStore(targetAtlas,ivec2(int(b%1024u),int(b/1024u)),v);}'#10+
  'void main(){uint i=gl_GlobalInvocationID.x;if(i>=jobCount)return;uvec4 j=jobs[i];'#10+
  ' mat4 m=matrixAt(j.x)*matrixAt(j.y);mat4 mv=viewMatrix*m;mat3 n=mat3(mv);'#10+
  ' float d=determinant(n);if(d!=0.0)n=transpose(inverse(n));'#10+
  ' for(uint c=0u;c<4u;++c){put(j.z+c,m[c]);put(j.z+4u+c,mv[c]);}'#10+
  ' for(uint c=0u;c<3u;++c)put(j.z+8u+c,vec4(n[c],0.0));}'#10;
begin
  if not Supported then raise EInstanceBatchUnsupported.Create('Matrix compute unavailable');
  if(FContext<>nil)and(FContext<>RenderContext)then
    raise EInstanceBatchUnsupported.Create('Instance matrices used in another GL context');
  Result:=True;
  if FProgram<>0 then Exit;
  if not Wait and not PrepareComputeProgram(Code,'instance matrix preparation') then Exit(False);
  FContext:=RenderContext;
  FProgram:=AcquireComputeProgram(Code,'instance matrix preparation');
  FViewLocation:=glGetUniformLocation(FProgram,'viewMatrix');
  FCountLocation:=glGetUniformLocation(FProgram,'jobCount');
end;
{$else}begin raise EInstanceBatchUnsupported.Create('Matrix compute unavailable') end;{$endif}

function TInstanceMatrixCompute.PrepareProgram(Wait: Boolean): Boolean;
begin
  Result:=not Supported or EnsureProgram(Wait);
end;

procedure TInstanceMatrixCompute.Execute(TextureId:Cardinal;const View:TMatrix4;AtlasRows:Integer);
{$ifndef OpenGLES}
var I,Groups,MaxGroups,OldProgram,OldBuffer:Integer;MaxStorage:Int64;
  Bindings:array[0..1]of Integer;Starts,Sizes:array[0..1]of Int64;
  ImageState:array[0..5]of Integer;
begin
  if FJobsUsed=0 then Exit;
  EnsureProgram;
  glGetInteger64v(GL_MAX_SHADER_STORAGE_BLOCK_SIZE,@MaxStorage);
  if(Int64(FRowsUsed)*SizeOf(TVector4)>MaxStorage)or
    (Int64(FJobsUsed)*SizeOf(TInstanceMatrixJob)>MaxStorage)then
    raise EInstanceBatchUnsupported.Create('Matrix compute SSBO size limit');
  for I:=0 to FJobsUsed-1 do
    if QWord(FJobs[I].Data[2])+11>QWord(AtlasRows)then
      raise EInstanceBatchUnsupported.Create('Instance matrix outside atlas');
  Groups:=(FJobsUsed+63)div 64;
  glGetIntegeri_v(GL_MAX_COMPUTE_WORK_GROUP_COUNT,0,@MaxGroups);
  if Groups>MaxGroups then raise EInstanceBatchUnsupported.Create('Matrix compute group limit');
  glGetIntegerv(GL_CURRENT_PROGRAM,@OldProgram);
  glGetIntegerv(GL_SHADER_STORAGE_BUFFER_BINDING,@OldBuffer);
  for I:=0 to 1 do begin
    glGetIntegeri_v(GL_SHADER_STORAGE_BUFFER_BINDING,I,@Bindings[I]);
    glGetInteger64i_v(GL_SHADER_STORAGE_BUFFER_START,I,@Starts[I]);
    glGetInteger64i_v(GL_SHADER_STORAGE_BUFFER_SIZE,I,@Sizes[I]);
  end;
  glGetIntegeri_v(GL_IMAGE_BINDING_NAME,0,@ImageState[0]);
  glGetIntegeri_v(GL_IMAGE_BINDING_LEVEL,0,@ImageState[1]);
  glGetIntegeri_v(GL_IMAGE_BINDING_LAYERED,0,@ImageState[2]);
  glGetIntegeri_v(GL_IMAGE_BINDING_LAYER,0,@ImageState[3]);
  glGetIntegeri_v(GL_IMAGE_BINDING_ACCESS,0,@ImageState[4]);
  glGetIntegeri_v(GL_IMAGE_BINDING_FORMAT,0,@ImageState[5]);
  try
    if FRowBuffer=0 then glGenBuffers(1,@FRowBuffer);
    if FJobBuffer=0 then glGenBuffers(1,@FJobBuffer);
    glBindBuffer(GL_SHADER_STORAGE_BUFFER,FRowBuffer);
    glBufferData(GL_SHADER_STORAGE_BUFFER,FRowsUsed*SizeOf(TVector4),@FRows[0],GL_STREAM_DRAW);
    glBindBufferBase(GL_SHADER_STORAGE_BUFFER,0,FRowBuffer);
    glBindBuffer(GL_SHADER_STORAGE_BUFFER,FJobBuffer);
    glBufferData(GL_SHADER_STORAGE_BUFFER,FJobsUsed*SizeOf(TInstanceMatrixJob),@FJobs[0],GL_STREAM_DRAW);
    glBindBufferBase(GL_SHADER_STORAGE_BUFFER,1,FJobBuffer);
    glBindImageTexture(0,TextureId,0,GL_FALSE,0,GL_WRITE_ONLY,GL_RGBA32F);
    glUseProgram(FProgram);glUniformMatrix4fv(FViewLocation,1,GL_FALSE,@View.Data[0,0]);
    glUniform1ui(FCountLocation,FJobsUsed);
    glMemoryBarrier(GL_SHADER_IMAGE_ACCESS_BARRIER_BIT);
    glDispatchCompute(Groups,1,1);
    glMemoryBarrier(GL_SHADER_IMAGE_ACCESS_BARRIER_BIT or GL_TEXTURE_FETCH_BARRIER_BIT);
  finally
    if ImageState[0]<>0 then glBindImageTexture(0,ImageState[0],ImageState[1],Ord(ImageState[2]<>0),
      ImageState[3],ImageState[4],ImageState[5])
    else glBindImageTexture(0,0,0,GL_FALSE,0,GL_READ_ONLY,GL_RGBA32F);
    for I:=0 to 1 do
      if(Bindings[I]<>0)and(Sizes[I]>0)then glBindBufferRange(GL_SHADER_STORAGE_BUFFER,I,Bindings[I],Starts[I],Sizes[I])
      else glBindBufferBase(GL_SHADER_STORAGE_BUFFER,I,Bindings[I]);
    glBindBuffer(GL_SHADER_STORAGE_BUFFER,OldBuffer);glUseProgram(OldProgram);
  end;
end;
{$else}begin raise EInstanceBatchUnsupported.Create('Matrix compute unavailable') end;{$endif}
end.
