{ A shared object-space vertex pool for instanced skin/garment draws.
  The first shadow draw may store its deformed vertices; GL 3.3 uses transform
  feedback with the same generated shader. Later passes reuse exact P/N/T.
  Entries identify immutable publications, not mutable actors. GPU storage
  is shared across shadow/colour renderers in one GL context. }
unit CastleInstanceDeformation;
{$I castleconf.inc}
interface
uses Classes,SysUtils,Generics.Collections;
const InstanceDeformationVertexBytes=48; { three RGBA32F texels: position, normal, tangent }
type
  TInstanceDeformationKey=record
    SourceId,Revision:QWord;
  end;
  TInstanceDeformationSource=class
    Id,LastUsed,MaxStoredRevision:QWord;
  end;
  TInstanceDeformationEntry=record
    Lease:IInterface;
    VertexBase:Integer;
    LastUsed:QWord;
  end;
  TInstanceDeformationSlot=record
    Key:TInstanceDeformationKey;
    Value:TInstanceDeformationEntry;
    State:Byte; { 0 empty, 1 occupied, 2 deleted }
  end;
  TInstanceDeformationSlots=array of TInstanceDeformationSlot;
  TInstanceDeformationPool=class
  private
    FEntries:TInstanceDeformationSlots;
    FEntryCount,FDeletedCount:Integer;
    FSources:{$ifdef FPC}specialize{$endif} TObjectDictionary<String,TInstanceDeformationSource>;
    FNextSource:QWord;
    FStorageChecked,FStorageSupported,FShaderWritesPending,FShaderReadsPending:Boolean;
    FStorageLimit:Int64;
    FStorageStep,FCaptureToken:Integer;
    FWrittenLeases:{$ifdef FPC}specialize{$endif} TList<IInterface>;
    FFree:array of record First,Count:Integer end;
    FBuffer,FTexture,FFeedback:Cardinal;
    FCapacity,FUsed:Integer;
    FFrame:QWord;
    FGeneration:QWord;
    FErrorSerial:QWord;
    FContext:TObject;
    FClosing:Boolean;
    procedure ContextClose(Sender:TObject);
    function Grow(Vertices:Integer):Boolean;
    function CheckError:Boolean;
    function EntrySlot(const Key:TInstanceDeformationKey;out Found:Boolean):Integer;
    procedure RehashEntries(Capacity:Integer);
  public
    constructor Create;
    destructor Destroy;override;
    procedure BeginFrame;
    function Available:Boolean;
    function Empty:Boolean;
    function Source(const Descriptor:String):QWord;overload;
    function Source(const Descriptor:String;out Data:TInstanceDeformationSource):QWord;overload;
    function Find(const Key:TInstanceDeformationKey;out VertexBase:Integer):Boolean;
    function Borrow(const Key:TInstanceDeformationKey;out VertexBase:Integer;out Lease:IInterface):Boolean;
    function Allocate(Vertices:Integer;out First:Integer;out Lease:IInterface):Boolean;
    function FeedbackObject:Cardinal;
    function StorageSupported:Boolean;
    function PlanStorage(First,Count:Integer;out AlignedBase,RangeCount,Token:Integer):Boolean;
    procedure MarkShaderWrite(const Lease:IInterface);
    procedure MarkShaderRead;
    procedure BeforeShaderWrite;
    procedure MakeVisible;
    procedure Release(First,Count:Integer;Generation:QWord);
    procedure Store(const Key:TInstanceDeformationKey;VertexBase:Integer;const Lease:IInterface;
      SourceData:TInstanceDeformationSource=nil);
    property Buffer:Cardinal read FBuffer;
    property Generation:QWord read FGeneration;
    property Texture:Cardinal read FTexture;
    property ErrorSerial:QWord read FErrorSerial;
  end;
function InstanceDeformationPool:TInstanceDeformationPool;
var
  { Opt in: the 100-character benchmark did not demonstrate a separate gain
    over prepared batches + resident parameters. Keep those two enabled and
    preserve this exact-output cross-pass path for workload-specific use. }
  UseCharacterDeformationCache:Boolean=False;
  UseCharacterFusedDeformation:Boolean=True;
  CharacterDeformationCaptures,CharacterDeformationReuses,CharacterDeformationVertices:QWord;
  CharacterDeformationFusedCaptures:QWord;
implementation
uses Math,CastleApplicationProperties,CastleRenderContext,CastleGLVersion,CastleTimeUtils,
  {$ifdef OpenGLES}CastleGLES{$else}CastleGL{$endif};
type
  TInstanceDeformationLease=class(TInterfacedObject)
    Owner:TInstanceDeformationPool;
    First,Count:Integer;
    Generation:QWord;
    destructor Destroy;override;
  end;
var SharedPool:TInstanceDeformationPool;
{$I norqcheckbegin.inc}
function DeformationKeyHash(const A:TInstanceDeformationKey):UInt32;inline;
var H:QWord;
begin
  H:=(A.SourceId*QWord($9E3779B97F4A7C15))xor A.Revision;
  H:=(H xor(H shr 30))*QWord($BF58476D1CE4E5B9);
  H:=(H xor(H shr 27))*QWord($94D049BB133111EB);
  H:=H xor(H shr 31);Result:=UInt32(H)xor UInt32(H shr 32);
end;
{$I norqcheckend.inc}
function InstanceDeformationPool:TInstanceDeformationPool;
begin
  if SharedPool=nil then SharedPool:=TInstanceDeformationPool.Create;
  Result:=SharedPool;
end;
destructor TInstanceDeformationLease.Destroy;
begin if Owner<>nil then Owner.Release(First,Count,Generation);inherited end;
constructor TInstanceDeformationPool.Create;
begin
  inherited;
  FSources:={$ifdef FPC}specialize{$endif} TObjectDictionary<String,TInstanceDeformationSource>.Create([doOwnsValues]);
  FWrittenLeases:={$ifdef FPC}specialize{$endif} TList<IInterface>.Create;
  ApplicationProperties.OnGLContextCloseObject.Add({$ifdef FPC}@{$endif}ContextClose);
end;
destructor TInstanceDeformationPool.Destroy;
begin
  ApplicationProperties.OnGLContextCloseObject.Remove({$ifdef FPC}@{$endif}ContextClose);
  ContextClose(nil);FSources.Free;FWrittenLeases.Free;inherited;
end;
procedure TInstanceDeformationPool.ContextClose(Sender:TObject);
begin
  if(Sender<>nil)and(FContext<>nil)and(FContext<>RenderContext)then Exit;
  Inc(FGeneration);
  FClosing:=True;
  try
    FEntries:=nil;FEntryCount:=0;FDeletedCount:=0;
    FSources.Clear;FWrittenLeases.Clear;
  finally FClosing:=False end;
  {$ifndef OpenGLES}
  if(FContext<>nil)and(FContext=RenderContext)then begin
    if FTexture<>0 then glDeleteTextures(1,@FTexture);
    if FBuffer<>0 then glDeleteBuffers(1,@FBuffer);
    if FFeedback<>0 then glDeleteTransformFeedbacks(1,@FFeedback);
  end;
  {$endif}
  FBuffer:=0;FTexture:=0;FFeedback:=0;FCapacity:=0;FUsed:=0;FFree:=nil;FContext:=nil;FFrame:=0;
  FStorageChecked:=False;FStorageSupported:=False;
  FShaderWritesPending:=False;FShaderReadsPending:=False;FCaptureToken:=0;
end;
function TInstanceDeformationPool.Available:Boolean;
begin
  Result:=False;
  {$ifndef OpenGLES}
  Result:=UseCharacterDeformationCache and(GLVersion<>nil)and GLVersion.AtLeast(3,3)and
    Assigned(glTexBuffer)and Assigned(glDrawArraysInstanced)and
    Assigned(glBeginTransformFeedback)and Assigned(glCopyBufferSubData)and
    ((FContext=nil)or(FContext=RenderContext));
  {$endif}
end;
function TInstanceDeformationPool.Empty:Boolean;
begin Result:=FEntryCount=0 end;
function TInstanceDeformationPool.StorageSupported:Boolean;
{$ifndef OpenGLES}
var Blocks,Bindings,Alignment:Integer;
{$endif}
begin
  Result:=False;
  {$ifndef OpenGLES}
  if not Available then Exit;
  if not FStorageChecked then begin
    FStorageChecked:=True;
    if GLVersion.AtLeast(4,3)and Assigned(glClearBufferData)and Assigned(glMemoryBarrier)then begin
      glGetIntegerv(GL_MAX_VERTEX_SHADER_STORAGE_BLOCKS,@Blocks);
      glGetIntegerv(GL_MAX_SHADER_STORAGE_BUFFER_BINDINGS,@Bindings);
      glGetIntegerv(GL_SHADER_STORAGE_BUFFER_OFFSET_ALIGNMENT,@Alignment);
      glGetInteger64v(GL_MAX_SHADER_STORAGE_BLOCK_SIZE,@FStorageLimit);
      FStorageSupported:=(Blocks>=1)and(Bindings>=1)and(Alignment>0)and(FStorageLimit>0);
      if Alignment mod 4=0 then FStorageStep:=Max(1,Alignment div 4)
      else FStorageStep:=Max(1,Alignment);
    end;
  end;
  Result:=FStorageSupported;
  {$endif}
end;
function TInstanceDeformationPool.PlanStorage(First,Count:Integer;
  out AlignedBase,RangeCount,Token:Integer):Boolean;
begin
  Result:=False;
  if not UseCharacterFusedDeformation or not StorageSupported or(FCaptureToken=High(Integer))then Exit;
  AlignedBase:=(First div FStorageStep)*FStorageStep;
  RangeCount:=Count+First-AlignedBase;
  if Int64(RangeCount)*InstanceDeformationVertexBytes>FStorageLimit then Exit;
  { Never wrap: old claims must not alias a new capture. TF remains available
    even after token exhaustion, until a new GL context clears storage. }
  Inc(FCaptureToken);Token:=FCaptureToken;Result:=True;
end;
procedure TInstanceDeformationPool.MarkShaderWrite(const Lease:IInterface);
begin
  FShaderWritesPending:=True;
  { A later allocation in this frame cannot overwrite an in-flight shader
    write, even if an entry is replaced or an interrupted draw is discarded. }
  FWrittenLeases.Add(Lease);
end;
procedure TInstanceDeformationPool.MakeVisible;
begin
  {$ifndef OpenGLES}
  if FShaderWritesPending then begin
    glMemoryBarrier(GL_TEXTURE_FETCH_BARRIER_BIT or GL_SHADER_STORAGE_BARRIER_BIT or
      GL_BUFFER_UPDATE_BARRIER_BIT or GL_TRANSFORM_FEEDBACK_BARRIER_BIT);
    FShaderWritesPending:=False;
  end;
  {$endif}
end;
procedure TInstanceDeformationPool.MarkShaderRead;
begin
  MakeVisible;FShaderReadsPending:=True;
end;
procedure TInstanceDeformationPool.BeforeShaderWrite;
begin
  {$ifndef OpenGLES}
  if FShaderReadsPending then begin
    { Reused ranges may still be read by queued earlier colour draws. The
      SSBO barrier orders subsequent stores/atomics after ALL preceding
      memory accesses, including TBO fetches. No CPU wait/fence is needed. }
    glMemoryBarrier(GL_SHADER_STORAGE_BARRIER_BIT);FShaderReadsPending:=False;
  end;
  {$endif}
end;
function TInstanceDeformationPool.FeedbackObject:Cardinal;
begin
  Result:=0;
  {$ifndef OpenGLES}
  { A private object preserves the caller's indexed ranges without three
    state queries per capture. GL 3.3 without TF2 retains the indexed-state
    fallback; all supported contexts produce the same deformation result. }
  if not Available or not(GLVersion.AtLeast(4,0)or GL_ARB_transform_feedback2)or
    not Assigned(glGenTransformFeedbacks)or not Assigned(glBindTransformFeedback)or
    not Assigned(glDeleteTransformFeedbacks)then Exit;
  if FFeedback=0 then glGenTransformFeedbacks(1,@FFeedback);
  Result:=FFeedback;
  {$endif}
end;
procedure TInstanceDeformationPool.BeginFrame;
var SourcePair:{$ifdef FPC}specialize{$endif} TPair<String,TInstanceDeformationSource>;
  OldSources:array of String;I:Integer;
begin
  if FFrame=TFramesPerSecond.FrameId then Exit;
  MakeVisible;FWrittenLeases.Clear;
  FFrame:=TFramesPerSecond.FrameId;
  for I:=0 to High(FEntries)do
    if(FEntries[I].State=1)and(FEntries[I].Value.LastUsed+2<FFrame)then begin
      FEntries[I].Value.Lease:=nil;FEntries[I].State:=2;
      Dec(FEntryCount);Inc(FDeletedCount);
    end;
  OldSources:=nil;
  for SourcePair in FSources do if SourcePair.Value.LastUsed+2<FFrame then begin
    I:=Length(OldSources);SetLength(OldSources,I+1);OldSources[I]:=SourcePair.Key;
  end;
  for I:=0 to High(OldSources)do FSources.Remove(OldSources[I]);
end;
function TInstanceDeformationPool.Source(const Descriptor:String):QWord;
var S:TInstanceDeformationSource;
begin Result:=Source(Descriptor,S) end;
function TInstanceDeformationPool.Source(const Descriptor:String;out Data:TInstanceDeformationSource):QWord;
var S:TInstanceDeformationSource;
begin
  { Exact source comparison happens once per batch. Per actor the key is two
    integers, with no copying/hashing of effect descriptors. IDs are never
    reused, including after expiry or context recreation. }
  if not FSources.TryGetValue(Descriptor,S)then begin
    if FNextSource=High(QWord)then raise EOverflow.Create('Deformation source ID exhausted');
    Inc(FNextSource);S:=TInstanceDeformationSource.Create;S.Id:=FNextSource;
    FSources.Add(Descriptor,S);
  end;
  S.LastUsed:=FFrame;Result:=S.Id;Data:=S;
end;
function TInstanceDeformationPool.Find(const Key:TInstanceDeformationKey;out VertexBase:Integer):Boolean;
var I:Integer;
begin
  I:=EntrySlot(Key,Result);
  if Result then begin
    FEntries[I].Value.LastUsed:=FFrame;VertexBase:=FEntries[I].Value.VertexBase;
  end;
end;
function TInstanceDeformationPool.Borrow(const Key:TInstanceDeformationKey;out VertexBase:Integer;out Lease:IInterface):Boolean;
var I:Integer;
begin
  I:=EntrySlot(Key,Result);
  if Result then begin
    FEntries[I].Value.LastUsed:=FFrame;
    VertexBase:=FEntries[I].Value.VertexBase;Lease:=FEntries[I].Value.Lease;
  end;
end;
function TInstanceDeformationPool.EntrySlot(const Key:TInstanceDeformationKey;
  out Found:Boolean):Integer;
var Mask,Deleted:Integer;
begin
  Found:=False;Result:=-1;if Length(FEntries)=0 then Exit;
  Mask:=Length(FEntries)-1;Result:=DeformationKeyHash(Key)and UInt32(Mask);Deleted:=-1;
  while FEntries[Result].State<>0 do begin
    if FEntries[Result].State=1 then begin
      { Exact full-width comparison, never a hash-only identity. }
      if(FEntries[Result].Key.SourceId=Key.SourceId)and
        (FEntries[Result].Key.Revision=Key.Revision)then begin Found:=True;Exit end;
    end else if Deleted<0 then Deleted:=Result;
    Result:=(Result+1)and Mask;
  end;
  if Deleted>=0 then Result:=Deleted;
end;
procedure TInstanceDeformationPool.RehashEntries(Capacity:Integer);
var Slots:TInstanceDeformationSlots;I,J,Mask:Integer;
begin
  { Flat, typed slots avoid comparer dispatch and one heap object per actor
    and shape publication. Leases retain exactly the same immutable ranges. }
  SetLength(Slots,Capacity);Mask:=Capacity-1;
  for I:=0 to High(FEntries)do if FEntries[I].State=1 then begin
    J:=DeformationKeyHash(FEntries[I].Key)and UInt32(Mask);
    while Slots[J].State<>0 do J:=(J+1)and Mask;
    Slots[J]:=FEntries[I];
  end;
  FEntries:=Slots;FDeletedCount:=0;
end;
function TInstanceDeformationPool.Grow(Vertices:Integer):Boolean;
{$ifndef OpenGLES}
var Need,Limit,OldRead,OldWrite,OldTexture,OldBuffer:Integer;Zero:Cardinal;
  NewBuffer,NewTexture,PreviousBuffer,PreviousTexture:Cardinal;ActualSize:Int64;
begin
  Result:=False;if not Available then Exit;
  if Vertices<=FCapacity then Exit(True);
  glGetIntegerv(GL_MAX_TEXTURE_BUFFER_SIZE,@Limit);
  { 256 MiB bounded cache; positions remain exact, fallback stays direct. }
  Limit:=Min(Limit div 3,(256*1024*1024)div InstanceDeformationVertexBytes);
  if Vertices>Limit then Exit;
  MakeVisible;
  Need:=Min(Limit,Max(Vertices,Max(65536,FCapacity*2)));
  glGetIntegerv(GL_COPY_READ_BUFFER_BINDING,@OldRead);
  glGetIntegerv(GL_COPY_WRITE_BUFFER_BINDING,@OldWrite);
  glGetIntegerv(GL_TEXTURE_BINDING_BUFFER,@OldTexture);
  glGetIntegerv(GL_TEXTURE_BUFFER_BINDING,@OldBuffer);
  { A failed allocation must not invalidate the previous cache. Build a new
    buffer AND texture, then publish them only after all GL operations pass. }
  if not CheckError then Exit;
  NewBuffer:=0;NewTexture:=0;
  try
    glGenBuffers(1,@NewBuffer);glBindBuffer(GL_COPY_WRITE_BUFFER,NewBuffer);
    glBufferData(GL_COPY_WRITE_BUFFER,Int64(Need)*InstanceDeformationVertexBytes,nil,GL_DYNAMIC_COPY);
    { The unused normal.w is an atomic claim in the fused path. Initialize
      new storage before copying old exact P/N/T and their previous claims. }
    if StorageSupported then begin
      Zero:=0;glClearBufferData(GL_COPY_WRITE_BUFFER,GL_R32UI,GL_RED_INTEGER,GL_UNSIGNED_INT,@Zero);
    end;
    ActualSize:=0;glGetBufferParameteri64v(GL_COPY_WRITE_BUFFER,GL_BUFFER_SIZE,@ActualSize);
    if not CheckError or
      (ActualSize<>Int64(Need)*InstanceDeformationVertexBytes)then Exit;
    if FBuffer<>0 then begin
      glBindBuffer(GL_COPY_READ_BUFFER,FBuffer);
      glCopyBufferSubData(GL_COPY_READ_BUFFER,GL_COPY_WRITE_BUFFER,0,0,
        Int64(FUsed)*InstanceDeformationVertexBytes);
    end;
    if not CheckError then Exit;
    glGenTextures(1,@NewTexture);
    glBindTexture(GL_TEXTURE_BUFFER,NewTexture);glTexBuffer(GL_TEXTURE_BUFFER,GL_RGBA32F,NewBuffer);
    if not CheckError then Exit;
    PreviousBuffer:=FBuffer;PreviousTexture:=FTexture;
    FBuffer:=NewBuffer;FTexture:=NewTexture;NewBuffer:=0;NewTexture:=0;
    FCapacity:=Need;FContext:=RenderContext;Result:=True;
    { Restore references to the replacement, never a deleted GL name. }
    if PreviousBuffer<>0 then begin
      if Cardinal(OldRead)=PreviousBuffer then OldRead:=FBuffer;
      if Cardinal(OldWrite)=PreviousBuffer then OldWrite:=FBuffer;
      if Cardinal(OldBuffer)=PreviousBuffer then OldBuffer:=FBuffer;
      glDeleteBuffers(1,@PreviousBuffer);
    end;
    if PreviousTexture<>0 then begin
      if Cardinal(OldTexture)=PreviousTexture then OldTexture:=FTexture;
      glDeleteTextures(1,@PreviousTexture);
    end;
  finally
    if NewBuffer<>0 then glDeleteBuffers(1,@NewBuffer);
    if NewTexture<>0 then glDeleteTextures(1,@NewTexture);
    glBindBuffer(GL_COPY_READ_BUFFER,OldRead);glBindBuffer(GL_COPY_WRITE_BUFFER,OldWrite);
    glBindBuffer(GL_TEXTURE_BUFFER,OldBuffer);glBindTexture(GL_TEXTURE_BUFFER,OldTexture);
  end;
end;
{$else}begin Result:=False end;{$endif}
function TInstanceDeformationPool.CheckError:Boolean;
begin
  {$ifndef OpenGLES}Result:=glGetError()=GL_NO_ERROR;{$else}Result:=True;{$endif}
  if not Result then Inc(FErrorSerial);
end;
function TInstanceDeformationPool.Allocate(Vertices:Integer;out First:Integer;out Lease:IInterface):Boolean;
var I,J,N:Integer;L:TInstanceDeformationLease;
begin
  Result:=False;Lease:=nil;if Vertices<=0 then Exit;
  First:=-1;
  for I:=0 to High(FFree)do if FFree[I].Count>=Vertices then begin
    First:=FFree[I].First;Inc(FFree[I].First,Vertices);Dec(FFree[I].Count,Vertices);
    if FFree[I].Count=0 then begin
      N:=Length(FFree);for J:=I+1 to N-1 do FFree[J-1]:=FFree[J];SetLength(FFree,N-1);
    end;
    Break;
  end;
  if First<0 then begin
    if(Vertices>High(Integer)-FUsed)or not Grow(FUsed+Vertices)then Exit;
    First:=FUsed;Inc(FUsed,Vertices);
  end;
  L:=TInstanceDeformationLease.Create;L.Owner:=Self;L.First:=First;L.Count:=Vertices;
  L.Generation:=FGeneration;
  Lease:=L;Result:=True;
end;
procedure TInstanceDeformationPool.Release(First,Count:Integer;Generation:QWord);
var I,J,K,N,Limit,Removed:Integer;
begin
  { A draw or diagnostic may retain its lease across context recreation.
    Its old buffer range must never enter the replacement context's pool. }
  if FClosing or(Generation<>FGeneration)or(Count<=0)then Exit;
  N:=Length(FFree);Limit:=First+Count;I:=0;
  { Keep ranges ordered and merge BOTH neighbours, including whole chains.
    Population/LOD churn must not strand capacity in adjacent small holes. }
  while(I<N)and(FFree[I].First+FFree[I].Count<First)do Inc(I);
  J:=I;
  while(J<N)and(FFree[J].First<=Limit)do begin
    First:=Min(First,FFree[J].First);Limit:=Max(Limit,FFree[J].First+FFree[J].Count);Inc(J);
  end;
  Removed:=J-I;
  if Limit=FUsed then begin
    FUsed:=First;
    for K:=J to N-1 do FFree[K-Removed]:=FFree[K];
    SetLength(FFree,N-Removed);
  end else begin
    if Removed=0 then begin
      SetLength(FFree,N+1);
      for K:=N-1 downto I do FFree[K+1]:=FFree[K];
    end else begin
      for K:=J to N-1 do FFree[K-Removed+1]:=FFree[K];
      SetLength(FFree,N-Removed+1);
    end;
    FFree[I].First:=First;FFree[I].Count:=Limit-First;
  end;
end;
procedure TInstanceDeformationPool.Store(const Key:TInstanceDeformationKey;VertexBase:Integer;
  const Lease:IInterface;SourceData:TInstanceDeformationSource);
var I,Capacity:Integer;Found:Boolean;
begin
  Capacity:=Length(FEntries);
  if Capacity=0 then RehashEntries(256)
  else if Int64(FEntryCount+FDeletedCount+1)*4>=Int64(Capacity)*3 then begin
    if FEntryCount>Capacity div 2 then begin
      if Capacity>High(Integer)div 2 then raise EOutOfMemory.Create('Deformation index capacity');
      Capacity:=Capacity*2;
    end;
    RehashEntries(Capacity);
  end;
  I:=EntrySlot(Key,Found);
  if not Found then begin
    if FEntries[I].State=2 then Dec(FDeletedCount);
    FEntries[I].Key:=Key;FEntries[I].State:=1;Inc(FEntryCount);
  end;
  FEntries[I].Value.VertexBase:=VertexBase;
  FEntries[I].Value.Lease:=Lease;FEntries[I].Value.LastUsed:=FFrame;
  if(SourceData<>nil)and(SourceData.Id=Key.SourceId)and
    (Key.Revision>SourceData.MaxStoredRevision)then SourceData.MaxStoredRevision:=Key.Revision;
end;
initialization
  UseCharacterDeformationCache:=GetEnvironmentVariable('REZVIVO_CHARACTER_DEFORMATION_CACHE')='1';
  UseCharacterFusedDeformation:=GetEnvironmentVariable('REZVIVO_CHARACTER_FUSED_DEFORMATION')<>'0';
finalization
  FreeAndNil(SharedPool);
end.
