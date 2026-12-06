{ Resident immutable parameter templates and sparse per-pass initialization. }
unit CastleInstanceParameterCompute;
{$I castleconf.inc}
interface
uses CastleShaderPreparation, Classes,SysUtils,Generics.Collections,CastleVectors,CastleInstanceParameters;
type
  TInstanceParameterInitJob=record Data:array[0..3]of Cardinal end;
  TInstanceParameterResident=class
    Owner:ICastleInstanceParameters;
    Revision,LastUsed:QWord;
    Base,Count:Integer;
    Layout:TInstanceParameterLayout;
  end;
  TInstanceParameterCompute=class
  private
    FTemplates:{$ifdef FPC}specialize{$endif} TObjectList<TInstanceParameterResident>;
    FKeys:{$ifdef FPC}specialize{$endif} TDictionary<String,Integer>;
    FStaticRows,FCpuRows:TInstanceParameterVectors;
    FStaticUsed,FCpuUsed,FJobsUsed:Integer;
    FJobs:array of TInstanceParameterInitJob;
    FCacheFrame:QWord;
    FFrameCacheAge:Boolean;
    FStaticDirty:Boolean;
    FProgram,FStaticBuffer,FCpuBuffer,FJobBuffer:Cardinal;
    FCountLocation,FPhaseLocation:Integer;
    FContext:TObject;
    function EnsureProgram(Wait: Boolean = True): Boolean;
    procedure ContextClose(Sender:TObject);
    procedure AddJob(Src,Dst,Count,Kind:Integer);
    function TemplateKey(const P:ICastleInstanceParameters):String;
  public
    constructor Create;
    destructor Destroy;override;
    procedure Clear;
    procedure BeginPass;
    procedure GLContextClose;
    function PrepareProgram(Wait: Boolean = True): Boolean;
    procedure CopyCpu(Values:PVector4;Count,Destination:Integer);
    procedure Initialize(const P:ICastleInstanceParameters;const Sparse:ICastleInstanceSparseParameters;
      Destination:Integer;const FullInitialize:Boolean=True;
      const Restore:PInstanceParameterPatch=nil;const RestoreCount:Integer=0);
    procedure Execute(TextureId:Cardinal;AtlasRows:Integer);
    class function Supported:Boolean;static;
  end;
var
  InstanceParameterTemplateBuilds,InstanceParameterTemplateEvictions:QWord;
implementation
uses Math,CastleApplicationProperties,CastleGLVersion,CastleRenderContext,CastleTimeUtils,CastleComputeProgramCache,
  {$ifdef OpenGLES}CastleGLES{$else}CastleGL{$endif};
type TPatchBuffer=array[0..MaxInt div SizeOf(TInstanceParameterPatch)-1]of TInstanceParameterPatch;
  PPatchBuffer=^TPatchBuffer;
constructor TInstanceParameterCompute.Create;
begin
  inherited;
  FFrameCacheAge:=GetEnvironmentVariable('REZVIVO_INSTANCE_FRAME_CACHE')<>'0';
  FTemplates:={$ifdef FPC}specialize{$endif} TObjectList<TInstanceParameterResident>.Create(True);
  FKeys:={$ifdef FPC}specialize{$endif} TDictionary<String,Integer>.Create;
  FStaticDirty:=True;
  ApplicationProperties.OnGLContextCloseObject.Add({$ifdef FPC}@{$endif}ContextClose);
end;
destructor TInstanceParameterCompute.Destroy;
begin
  ApplicationProperties.OnGLContextCloseObject.Remove({$ifdef FPC}@{$endif}ContextClose);
  ContextClose(nil);FTemplates.Free;FKeys.Free;inherited;
end;
class function TInstanceParameterCompute.Supported:Boolean;
begin
  Result:=False;
  {$ifndef OpenGLES}
  Result:=(GLVersion<>nil)and GLVersion.AtLeast(4,3)and Assigned(glDispatchCompute)and Assigned(glBindImageTexture);
  {$endif}
end;
function TInstanceParameterCompute.TemplateKey(const P:ICastleInstanceParameters):String;
var Address:Pointer;Revision:QWord;
begin
  Address:=Pointer(P);Revision:=P.ParameterRevision;
  SetLength(Result,SizeOf(Address)+SizeOf(Revision));
  Move(Address,Result[1],SizeOf(Address));Move(Revision,Result[SizeOf(Address)+1],SizeOf(Revision));
end;
procedure TInstanceParameterCompute.Clear;
begin FCpuUsed:=0;FJobsUsed:=0 end;
procedure TInstanceParameterCompute.BeginPass;
var I,At:Integer;Changed:Boolean;T:TInstanceParameterResident;
begin
  Clear;
  { Template data is immutable across render passes. Several shadow/world
    passes in one frame must not expire and compact the same template. }
  if FFrameCacheAge then FCacheFrame:=TFramesPerSecond.FrameId
  else Inc(FCacheFrame);
  Changed:=False;
  for I:=FTemplates.Count-1 downto 0 do
    if FTemplates[I].LastUsed+2<FCacheFrame then begin
      FTemplates.Delete(I);Changed:=True;Inc(InstanceParameterTemplateEvictions);
    end;
  if Changed then begin
    At:=0;FKeys.Clear;
    for I:=0 to FTemplates.Count-1 do begin
      T:=FTemplates[I];
      if At<>T.Base then Move(FStaticRows[T.Base],FStaticRows[At],T.Count*SizeOf(TVector4));
      T.Base:=At;Inc(At,T.Count);FKeys.Add(TemplateKey(T.Owner),I);
    end;
    FStaticUsed:=At;FStaticDirty:=True;
  end;
end;
procedure TInstanceParameterCompute.ContextClose(Sender:TObject);
begin
  if(Sender<>nil)and(FContext<>nil)and(FContext<>RenderContext)then Exit;
  {$ifndef OpenGLES}
  if(FContext<>nil)and(FContext=RenderContext)then begin
    if FStaticBuffer<>0 then glDeleteBuffers(1,@FStaticBuffer);
    if FCpuBuffer<>0 then glDeleteBuffers(1,@FCpuBuffer);
    if FJobBuffer<>0 then glDeleteBuffers(1,@FJobBuffer);
  end;
  {$endif}
  FProgram:=0;FStaticBuffer:=0;FCpuBuffer:=0;FJobBuffer:=0;FContext:=nil;FStaticDirty:=True;
end;
procedure TInstanceParameterCompute.GLContextClose;
begin ContextClose(nil);Clear end;
procedure TInstanceParameterCompute.AddJob(Src,Dst,Count,Kind:Integer);
begin
  if Count=0 then Exit;
  if(Src<0)or(Dst<0)or(Count<0)then raise EInstanceBatchUnsupported.Create('Invalid parameter initialization range');
  if FJobsUsed=Length(FJobs)then SetLength(FJobs,Max(64,Length(FJobs)*2));
  FJobs[FJobsUsed].Data[0]:=Src;FJobs[FJobsUsed].Data[1]:=Dst;
  FJobs[FJobsUsed].Data[2]:=Count;FJobs[FJobsUsed].Data[3]:=Kind;Inc(FJobsUsed);
end;
procedure TInstanceParameterCompute.CopyCpu(Values:PVector4;Count,Destination:Integer);
var Base,Need:Integer;
begin
  if Count=0 then Exit;
  if(Values=nil)or(Count<0)or(Count>16777216-FCpuUsed)then
    raise EInstanceBatchUnsupported.Create('Invalid CPU parameter patch');
  Base:=FCpuUsed;Need:=Base+Count;
  if Need>Length(FCpuRows)then SetLength(FCpuRows,Max(Need,Max(64,Length(FCpuRows)*2)));
  Move(Values^,FCpuRows[Base],Count*SizeOf(TVector4));FCpuUsed:=Need;
  AddJob(Base,Destination,Count,1);
end;
procedure TInstanceParameterCompute.Initialize(const P:ICastleInstanceParameters;
  const Sparse:ICastleInstanceSparseParameters;Destination:Integer;
  const FullInitialize:Boolean;const Restore:PInstanceParameterPatch;const RestoreCount:Integer);
var Base:ICastleInstanceParameters;L:TInstanceParameterLayout;Key:String;Index,I,J,N:Integer;
  T:TInstanceParameterResident;Values:PVector4;Patches:PInstanceParameterPatch;Patch,Previous:TInstanceParameterPatch;
begin
  Base:=Sparse.ParameterTemplate;
  if(Base=nil)or(Base.ParameterRevision=0)then raise EInstanceBatchUnsupported.Create('Missing immutable parameter template');
  L:=P.ParameterLayout;
  if(L=nil)or(Base.ParameterLayout<>L)then raise EInstanceBatchUnsupported.Create('Sparse parameter layout mismatch');
  Key:=TemplateKey(Base);
  if not FKeys.TryGetValue(Key,Index)then begin
    Values:=Base.ParameterValues;
    if(Values=nil)or(L.Stride<=0)or(L.Stride>16777216-FStaticUsed)then
      raise EInstanceBatchUnsupported.Create('Invalid resident parameter template');
    if FStaticUsed+L.Stride>Length(FStaticRows)then
      SetLength(FStaticRows,Max(FStaticUsed+L.Stride,Max(64,Length(FStaticRows)*2)));
    T:=TInstanceParameterResident.Create;T.Owner:=Base;T.Revision:=Base.ParameterRevision;
    T.Layout:=L;T.Base:=FStaticUsed;T.Count:=L.Stride;
    Move(Values^,FStaticRows[FStaticUsed],L.Stride*SizeOf(TVector4));Inc(FStaticUsed,L.Stride);
    Index:=FTemplates.Add(T);FKeys.Add(Key,Index);FStaticDirty:=True;
    Inc(InstanceParameterTemplateBuilds);
  end;
  T:=FTemplates[Index];
  if(T.Layout<>L)or(T.Count<>L.Stride)or(T.Revision<>Base.ParameterRevision)then
    raise EInstanceBatchUnsupported.Create('Resident template changed without new identity');
  T.LastUsed:=FCacheFrame;
  if FullInitialize then AddJob(T.Base,Destination,T.Count,0)
  else for I:=0 to RestoreCount-1 do begin
    Previous:=PPatchBuffer(Restore)^[I];
    if(Previous.Offset<0)or(Previous.Count<=0)or
      (Previous.Count>T.Count-Previous.Offset)then
      raise EInstanceBatchUnsupported.Create('Invalid previous sparse range');
    AddJob(T.Base+Previous.Offset,Destination+Previous.Offset,Previous.Count,0);
  end;
  Patches:=Sparse.ParameterPatches(N);
  if(N<0)or(N>L.Stride)or((N>0)and(Patches=nil))then
    raise EInstanceBatchUnsupported.Create('Invalid sparse patch list');
  for I:=0 to N-1 do begin
    Patch:=PPatchBuffer(Patches)^[I];
    if(Patch.Offset<0)or(Patch.Count<=0)or(Patch.Offset>L.Stride)or
      (Patch.Count>L.Stride-Patch.Offset)then raise EInstanceBatchUnsupported.Create('Sparse patch outside layout');
    for J:=0 to I-1 do begin
      Previous:=PPatchBuffer(Patches)^[J];
      if(Patch.Offset<Previous.Offset+Previous.Count)and(Previous.Offset<Patch.Offset+Patch.Count)then
        raise EInstanceBatchUnsupported.Create('Overlapping sparse patches');
    end;
    CopyCpu(Patch.Values,Patch.Count,Destination+Patch.Offset);
  end;
end;

function TInstanceParameterCompute.EnsureProgram(Wait: Boolean): Boolean;
{$ifndef OpenGLES}
const Code:AnsiString=
  '#version 430 core'#10+
  'layout(local_size_x=64)in;'#10+
  'layout(std430,binding=0)readonly buffer StaticRows{vec4 staticRows[];};'#10+
  'layout(std430,binding=1)readonly buffer CpuRows{vec4 cpuRows[];};'#10+
  'layout(std430,binding=2)readonly buffer Jobs{uvec4 jobs[];};'#10+
  'layout(rgba32f,binding=0)writeonly uniform image2D targetAtlas;'#10+
  'uniform uint jobCount;uniform uint phase;'#10+
  'void main(){uint i=gl_GlobalInvocationID.x;if(i>=jobCount)return;uvec4 j=jobs[i];if(j.w!=phase)return;'#10+
  ' for(uint k=0u;k<j.z;++k){uint d=j.y+k;vec4 v;'#10+
  ' if(j.w==0u)v=staticRows[j.x+k];else v=cpuRows[j.x+k];'#10+
  ' imageStore(targetAtlas,ivec2(int(d%1024u),int(d/1024u)),v);}}'#10;
begin
  if not Supported then raise EInstanceBatchUnsupported.Create('Parameter init unavailable');
  if(FContext<>nil)and(FContext<>RenderContext)then
    raise EInstanceBatchUnsupported.Create('Instance matrices used in another GL context');
  Result:=True;
  if FProgram<>0 then Exit;
  if not Wait and not PrepareComputeProgram(Code,'instance parameter initialization') then Exit(False);
  FContext:=RenderContext;
  FProgram:=AcquireComputeProgram(Code,'instance parameter initialization');
  FCountLocation:=glGetUniformLocation(FProgram,'jobCount');
  FPhaseLocation:=glGetUniformLocation(FProgram,'phase');
end;
{$else}begin raise EInstanceBatchUnsupported.Create('Parameter init unavailable') end;{$endif}

function TInstanceParameterCompute.PrepareProgram(Wait: Boolean): Boolean;
begin
  Result:=not Supported or EnsureProgram(Wait);
end;


procedure TInstanceParameterCompute.Execute(TextureId:Cardinal;AtlasRows:Integer);
{$ifndef OpenGLES}
var I,Groups,MaxGroups,OldProgram,OldBuffer:Integer;DataPointer:Pointer;MaxStorage:Int64;
  Bindings:array[0..2]of Integer;Starts,Sizes:array[0..2]of Int64;
  ImageState:array[0..5]of Integer;
begin
  if FJobsUsed=0 then Exit;
  EnsureProgram;
  glGetInteger64v(GL_MAX_SHADER_STORAGE_BLOCK_SIZE,@MaxStorage);
  if(Int64(Max(1,FStaticUsed))*SizeOf(TVector4)>MaxStorage)or
    (Int64(Max(1,FCpuUsed))*SizeOf(TVector4)>MaxStorage)or
    (Int64(FJobsUsed)*SizeOf(TInstanceParameterInitJob)>MaxStorage)then
    raise EInstanceBatchUnsupported.Create('Parameter init SSBO size limit');
  for I:=0 to FJobsUsed-1 do
    if QWord(FJobs[I].Data[1])+QWord(FJobs[I].Data[2])>QWord(AtlasRows)then
      raise EInstanceBatchUnsupported.Create('Instance parameters outside atlas');
  Groups:=(FJobsUsed+63)div 64;
  glGetIntegeri_v(GL_MAX_COMPUTE_WORK_GROUP_COUNT,0,@MaxGroups);
  if Groups>MaxGroups then raise EInstanceBatchUnsupported.Create('Parameter init group limit');
  glGetIntegerv(GL_CURRENT_PROGRAM,@OldProgram);
  glGetIntegerv(GL_SHADER_STORAGE_BUFFER_BINDING,@OldBuffer);
  for I:=0 to 2 do begin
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
    if FStaticBuffer=0 then begin glGenBuffers(1,@FStaticBuffer);FStaticDirty:=True end;
    if FCpuBuffer=0 then glGenBuffers(1,@FCpuBuffer);
    if FJobBuffer=0 then glGenBuffers(1,@FJobBuffer);
    if FStaticDirty then begin
      glBindBuffer(GL_SHADER_STORAGE_BUFFER,FStaticBuffer);
      DataPointer:=nil;if FStaticUsed>0 then DataPointer:=@FStaticRows[0];
      glBufferData(GL_SHADER_STORAGE_BUFFER,Max(1,FStaticUsed)*SizeOf(TVector4),DataPointer,GL_STATIC_DRAW);
      FStaticDirty:=False;
    end;
    glBindBufferBase(GL_SHADER_STORAGE_BUFFER,0,FStaticBuffer);
    glBindBuffer(GL_SHADER_STORAGE_BUFFER,FCpuBuffer);
    DataPointer:=nil;if FCpuUsed>0 then DataPointer:=@FCpuRows[0];
    glBufferData(GL_SHADER_STORAGE_BUFFER,Max(1,FCpuUsed)*SizeOf(TVector4),DataPointer,GL_STREAM_DRAW);
    glBindBufferBase(GL_SHADER_STORAGE_BUFFER,1,FCpuBuffer);
    glBindBuffer(GL_SHADER_STORAGE_BUFFER,FJobBuffer);
    glBufferData(GL_SHADER_STORAGE_BUFFER,FJobsUsed*SizeOf(TInstanceParameterInitJob),@FJobs[0],GL_STREAM_DRAW);
    glBindBufferBase(GL_SHADER_STORAGE_BUFFER,2,FJobBuffer);
    glBindImageTexture(0,TextureId,0,GL_FALSE,0,GL_WRITE_ONLY,GL_RGBA32F);
    glUseProgram(FProgram);
    glUniform1ui(FCountLocation,FJobsUsed);
    { This atlas is reused. Complete previous draw texture reads before the
      first compute phase overwrites their storage. }
    glMemoryBarrier(GL_SHADER_IMAGE_ACCESS_BARRIER_BIT);
    glUniform1ui(FPhaseLocation,0);glDispatchCompute(Groups,1,1);
    glMemoryBarrier(GL_SHADER_IMAGE_ACCESS_BARRIER_BIT);
    glUniform1ui(FPhaseLocation,1);glDispatchCompute(Groups,1,1);
    glMemoryBarrier(GL_SHADER_IMAGE_ACCESS_BARRIER_BIT or GL_TEXTURE_FETCH_BARRIER_BIT);
  finally
    if ImageState[0]<>0 then glBindImageTexture(0,ImageState[0],ImageState[1],Ord(ImageState[2]<>0),
      ImageState[3],ImageState[4],ImageState[5])
    else glBindImageTexture(0,0,0,GL_FALSE,0,GL_READ_ONLY,GL_RGBA32F);
    for I:=0 to 2 do
      if(Bindings[I]<>0)and(Sizes[I]>0)then glBindBufferRange(GL_SHADER_STORAGE_BUFFER,I,Bindings[I],Starts[I],Sizes[I])
      else glBindBufferBase(GL_SHADER_STORAGE_BUFFER,I,Bindings[I]);
    glBindBuffer(GL_SHADER_STORAGE_BUFFER,OldBuffer);glUseProgram(OldProgram);
  end;
end;
{$else}begin raise EInstanceBatchUnsupported.Create('Parameter init unavailable') end;{$endif}
end.
