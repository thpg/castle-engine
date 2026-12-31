unit CastleInternalStaticMesh;

{ Only explicitly sealed IndexedFaceSet meshes are eligible. Capture the
  immutable numeric storage while the graph belongs to the calling thread.
  The worker does not dereference a shape, an X3D node or a GL context. }
{$I castleconf.inc}
interface

uses Classes, SysUtils, Generics.Collections, CastleVectors, X3DNodes,
  CastleInternalArraysGenerator, CastleInternalGeometryArrays,
  CastleInternalMeshIndexRanges;

type
  TStaticMeshState = (smsUnsupported, smsPending, smsReady);
  TStaticStream = record
    Name:string;
    Width:Integer;
    Values:specialize TArray<Single>;
    Source:TCastleFloatStreamSnapshot;
  end;

  TStaticMeshJob = class
  private
    FRefs,FReady,FStop:LongInt;
    FCount,FIndices,FTexCoords:Integer;
    FPoints,FNormals:specialize TArray<TVector3>;
    FUV:specialize TArray<TVector2>;
    FTangent:specialize TArray<TVector4>;
    FNeedsTangent:Boolean;
    FIndex:specialize TArray<LongInt>;
    FStreams:array of TStaticStream;
    FAlias:string;
    FRanges:Boolean;
    FPadding:Single;
    FGroupEnds:TOpaqueGroupEnds;
    FArrays:TGeometryArrays;
    FBounds:TStaticMeshIndexRanges;
    FBytes,FLastWanted:QWord;
    FDiscarded,FPrefetched:Boolean;
    function Capture(const Geo:TIndexedFaceSetNode; UVCount:Integer;
      WantRanges,NeedsTangent:Boolean):Boolean;
    function Pack:Boolean;
    procedure ReleaseSource;
    procedure Work;
    procedure Release;
    function Stopped:Boolean;inline;
  public
    function Ready:Boolean;
    property Prefetched:Boolean read FPrefetched;
    destructor Destroy;override;
  end;

function PrepareStaticMesh(var Job:TStaticMeshJob; const Geo:TIndexedFaceSetNode;
  UVCount:Integer; WantRanges:Boolean; out ResultArrays:TGeometryArrays;
  out Bounds:TStaticMeshIndexRanges;NeedsTangent:Boolean=False;
  Prefetch:Boolean=False):TStaticMeshState;
procedure CancelStaticMesh(var Job:TStaticMeshJob);
function OpaqueMeshGroups(const Geo:TAbstractNode):TOpaqueGroupEnds;
function CanPrefetchStaticMesh(const Geo:TIndexedFaceSetNode):Boolean;

procedure ReleaseStaticUpload(const Arrays:TGeometryArrays);

implementation

uses SyncObjs, CastleUtils;

const
  MaxPendingBytes = QWord(448)*1024*1024;
  MaxMeshQueueLength = 12;
  MinStreamingVertices = 32768;
  { Reserve a separate, small amount for first-frame meshes. A ready
    prefetched mesh must never starve a full-size ground transfer. }
  MaxPrefetchBytes = QWord(24)*1024*1024;
  MaxPrefetchMeshBytes = QWord(2)*1024*1024;
  ColdResultMs = 2500;

type
  TStaticWorker=class(TThread)
    procedure Execute;override;
  end;

var
  Guard:TRTLCriticalSection;
  MeshQueue,Completed:Classes.TList;
  Wake:TEvent;
  Worker:TStaticWorker;
  Closing:Boolean;
  PendingBytes,RetiredBytes,PrefetchBytes:QWord;
  RetiredUpload:TObject;

function OpaqueMeshGroups(const Geo:TAbstractNode):TOpaqueGroupEnds;
var Node:TAbstractMetadataNode;
begin
  Result:=nil;
  Node:=Geo.FindMetadata('castle.opaqueGroupEnds');
  if Node is TMetadataIntegerNode then
    with TMetadataIntegerNode(Node).FdValue do
      if (Count>1) and (Count<=16384) then begin
        SetLength(Result,Count);
        Move(Items.L[0],Result[0],Count*SizeOf(LongInt));
      end;
end;

function CanPrefetchStaticMesh(const Geo:TIndexedFaceSetNode):Boolean;
var Count:Integer;
begin
  if (Geo=nil) or not (Geo.Coord is TCoordinateNode) then Exit(False);
  Count:=TCoordinateNode(Geo.Coord).FdPoint.Count;
  Result:=(Count>=16384) and (Count<MinStreamingVertices);
end;

function TStaticMeshJob.Capture(const Geo:TIndexedFaceSetNode; UVCount:Integer;
  WantRanges,NeedsTangent:Boolean):Boolean;
var I:Integer;Attr:TFloatVertexAttributeNode;
begin
  Result:=False;
  if (Geo=nil) or (UVCount<0) or (UVCount>1) or
     not (Geo.Coord is TCoordinateNode) or not (Geo.Normal is TNormalNode) or
     not Geo.NormalPerVertex or not Geo.Ccw or not Geo.Convex or
     (Geo.FdNormalIndex.Count<>0) or (Geo.FdColorIndex.Count<>0) or
     (Geo.FdTexCoordIndex.Count<>0) or (Geo.Color<>nil) or
     (Geo.FdAttrib.Count>24) then Exit;
  FCount:=TCoordinateNode(Geo.Coord).FdPoint.Count;
  FIndices:=Geo.FdCoordIndex.Count;
  if FPrefetched then begin
    if not CanPrefetchStaticMesh(Geo) then Exit;
  end else if FCount<MinStreamingVertices then Exit;
  if (FIndices<4) or ((FIndices mod 4)<>0) or
     (FCount<>TNormalNode(Geo.Normal).FdVector.Count) then Exit;
  FPoints:=TCoordinateNode(Geo.Coord).FdPoint.Items.InternalStaticArray;
  FNormals:=TNormalNode(Geo.Normal).FdVector.Items.InternalStaticArray;
  FIndex:=Geo.FdCoordIndex.Items.InternalStaticArray;
  FAlias:=Geo.MetadataString[CastleNormalAttributeKey];
  FTexCoords:=UVCount;
  FRanges:=WantRanges and Geo.MetadataBoolean['castle.staticIndexRangeCulling'] and
    (FIndices>=4096*4);
  if FRanges then begin
    FPadding:=Geo.MetadataDouble['castle.staticIndexRangePadding'];
    FGroupEnds:=OpaqueMeshGroups(Geo);
  end;
  if UVCount>0 then begin
    if not (Geo.TexCoord is TTextureCoordinateNode) or
       (TTextureCoordinateNode(Geo.TexCoord).FdPoint.Count<>FCount) then Exit;
    FUV:=TTextureCoordinateNode(Geo.TexCoord).FdPoint.Items.InternalStaticArray;
  end;
  FBytes:=QWord(FCount)*(24+8*UVCount)+QWord(FIndices div 4)*3*SizeOf(TGeometryIndex);
  FNeedsTangent:=NeedsTangent;
  if NeedsTangent then begin
    { Only explicit per-vertex tangents are immutable inputs. If tangents
      have to be derived, retain the regular arrays generator. }
    if (Geo.InternalTangent=nil) or (Geo.InternalTangent.Count<>FCount) then Exit;
    FTangent:=Geo.InternalTangent.InternalStaticArray;
    Inc(FBytes,QWord(FCount)*SizeOf(TVector4));
  end;
  { Include the index hierarchy and the per-leaf draw arrays in the budget. }
  if FRanges then begin
    Inc(FBytes,QWord((FIndices div 4+255) div 256)*160);
    Inc(FBytes,QWord(Length(FGroupEnds))*144);
  end;
  SetLength(FStreams,Geo.FdAttrib.Count);
  for I:=0 to High(FStreams) do with FStreams[I] do begin
    if not (Geo.FdAttrib[I] is TFloatVertexAttributeNode) then Exit;
    Attr:=TFloatVertexAttributeNode(Geo.FdAttrib[I]);
    Name:=Attr.NameField;
    Width:=Attr.NumComponents;
    if (Name='') or (Width<1) or (Width>4) then Exit;
    if (Attr is TCastleFloatAttributeStream) and
       (TCastleFloatAttributeStream(Attr).StreamCount>0) then begin
      if TCastleFloatAttributeStream(Attr).StreamCount<>FCount then Exit;
      Source:=TCastleFloatAttributeStream(Attr).StaticSnapshot;
      if Source=nil then Exit;
    end else begin
      if Attr.FdValue.Count<>Int64(Width)*FCount then Exit;
      Values:=Attr.FdValue.Items.InternalStaticArray;
    end;
    Inc(FBytes,QWord(FCount)*Width*4);
  end;
  Result:=(FBytes<=MaxPendingBytes) and (SizeOf(TGeometryIndex)=4) and
    (not FPrefetched or (FBytes<=MaxPrefetchMeshBytes));
end;

function TStaticMeshJob.Stopped:Boolean;
begin
  Result:=InterlockedCompareExchange(FStop,0,0)<>0;
end;

function TStaticMeshJob.Pack:Boolean;
type
  TCoordPair=packed record Position,Normal:TVector3 end;
  PCoordPair=^TCoordPair;
  TCoordTangent=packed record Position,Normal:TVector3;Tangent:TVector4 end;
  PCoordTangent=^TCoordTangent;
  PV4=^TVector4;
var
  I,K,S,Stride,Base,Last:Integer;
  Attr:array of TGeometryAttrib;
  A,B,C:Cardinal;
  Dest:PByte;
  Coords:PCoordPair;
  Tangents:PCoordTangent;
  Output:^TGeometryIndex;
begin
  Result:=False;
  FArrays:=TGeometryArrays.Create;
  FArrays.Primitive:=gpTriangles;
  FArrays.NormalAttributeAlias:=FAlias;
  FArrays.CoordinatePreserveGeometryOrder:=True;
  FArrays.Indexes:=TGeometryIndexList.Create;
  FArrays.Indexes.Capacity:=(FIndices div 4)*3;
  FArrays.Indexes.Count:=(FIndices div 4)*3;
  Output:=Pointer(FArrays.Indexes.L);
  I:=0;
  while I<FIndices do begin
    if ((I and 65535)=0) and Stopped then Exit;
    A:=Cardinal(FIndex[I]);B:=Cardinal(FIndex[I+1]);C:=Cardinal(FIndex[I+2]);
    if (A>=Cardinal(FCount)) or (B>=Cardinal(FCount)) or (C>=Cardinal(FCount)) or
       (FIndex[I+3]<>-1) then Exit;
    Output^:=A;Inc(Output);Output^:=B;Inc(Output);Output^:=C;Inc(Output);
    Inc(I,4);
  end;
  if FNeedsTangent then FArrays.AddTangent;
  if FTexCoords>0 then FArrays.AddTexCoord2D(0);
  SetLength(Attr,Length(FStreams));
  for S:=0 to High(FStreams) do with FStreams[S] do
    case Width of
      1:Attr[S]:=FArrays.AddGLSLAttributeFloat(Name,False);
      2:Attr[S]:=FArrays.AddGLSLAttributeVector2(Name,False);
      3:Attr[S]:=FArrays.AddGLSLAttributeVector3(Name,False);
      4:Attr[S]:=FArrays.AddGLSLAttributeVector4(Name,False);
    end;
  FArrays.Count:=FCount;
  if FNeedsTangent then begin
    if FArrays.CoordinateSize<>SizeOf(TCoordTangent) then Exit;
  end else if FArrays.CoordinateSize<>SizeOf(TCoordPair) then Exit;
  Coords:=Pointer(FArrays.Position);Tangents:=Pointer(Coords);
  Stride:=FArrays.AttributeSize;
  { Write the interleaved layout by cache-sized strips. Streamed attributes
    own their optional run-length source and can expand independently. }
  Base:=0;
  while Base<FCount do begin
    if Stopped then Exit;
    Last:=Base+4095;if Last>=FCount then Last:=FCount-1;
    if FNeedsTangent then begin
      for K:=Base to Last do begin
        Tangents^.Position:=FPoints[K];Tangents^.Normal:=FNormals[K];
        Tangents^.Tangent:=FTangent[K];Inc(Tangents);
      end;
    end else
      for K:=Base to Last do begin
        Coords^.Position:=FPoints[K];Coords^.Normal:=FNormals[K];Inc(Coords);
      end;
    if FTexCoords>0 then begin
      Dest:=PByte(FArrays.TexCoord2D(0,Base));
      for K:=Base to Last do begin PVector2(Dest)^:=FUV[K];Inc(Dest,Stride) end;
    end;
    for S:=0 to High(FStreams) do with FStreams[S] do if Source=nil then begin
      Dest:=PByte(FArrays.GLSLAttribute(Attr[S]))+Base*Stride;
      case Width of
        1:for K:=Base to Last do begin PSingle(Dest)^:=Values[K];Inc(Dest,Stride) end;
        2:for K:=Base to Last do begin PVector2(Dest)^:=PVector2(@Values[K*2])^;Inc(Dest,Stride) end;
        3:for K:=Base to Last do begin PVector3(Dest)^:=PVector3(@Values[K*3])^;Inc(Dest,Stride) end;
        4:for K:=Base to Last do begin PV4(Dest)^:=PV4(@Values[K*4])^;Inc(Dest,Stride) end;
      end;
    end;
    Base:=Last+1;
  end;
  for S:=0 to High(FStreams) do with FStreams[S] do if Source<>nil then begin
    if Stopped then Exit;
    Source.WriteStream(Pointer(FArrays.GLSLAttribute(Attr[S])),Stride);
  end;
  if FRanges and not Stopped then
    FBounds:=TStaticMeshIndexRanges.Create(FArrays,FPadding,FGroupEnds);
  Result:=not Stopped;
end;

procedure TStaticMeshJob.ReleaseSource;
var I:Integer;
begin
  for I:=0 to High(FStreams) do FreeAndNil(FStreams[I].Source);
  FTangent:=nil;FGroupEnds:=nil;
  FStreams:=nil;FPoints:=nil;FNormals:=nil;FIndex:=nil;FUV:=nil;
end;

function TStaticMeshJob.Ready:Boolean;
begin
  Result:=InterlockedCompareExchange(FReady,0,0)<>0;
  if not Result then Exit;
  { Waiting for a transfer slot counts as a live consumer. }
  EnterCriticalSection(Guard);
  try FLastWanted:=GetTickCount64 finally LeaveCriticalSection(Guard) end;
end;

{ Guard held. A completed entry belongs to a shape cache, which must
  remove it before either consuming or releasing its reference. }
procedure ReturnBudget(const Job:TStaticMeshJob);
begin
  if Job.FPrefetched then Dec(PrefetchBytes,Job.FBytes)
  else Dec(PendingBytes,Job.FBytes);
end;

procedure ForgetCompleted(const Job:TStaticMeshJob);
begin
  if Completed.Remove(Job)>=0 then ReturnBudget(Job);
end;

procedure TStaticMeshJob.Work;
var OK:Boolean;
begin
  OK:=False;
  try
    if not Stopped then OK:=Pack;
  except
    { A resource or unsupported layout can still use the ordinary generator. }
    OK:=False;
  end;
  if not OK then begin FreeAndNil(FArrays);FreeAndNil(FBounds) end;
  ReleaseSource;
  EnterCriticalSection(Guard);
  try
    if OK and not Stopped then begin
      FLastWanted:=GetTickCount64;
      Completed.Add(Self);
    end else ReturnBudget(Self);
    InterlockedExchange(FReady,1);
  finally LeaveCriticalSection(Guard) end;
end;

destructor TStaticMeshJob.Destroy;
begin
  ReleaseSource;
  FArrays.Free;FBounds.Free;
  inherited;
end;

procedure TStaticMeshJob.Release;
begin
  if InterlockedDecrement(FRefs)=0 then Free;
end;

procedure CancelStaticMesh(var Job:TStaticMeshJob);
begin
  if Job=nil then Exit;
  EnterCriticalSection(Guard);
  try
    InterlockedExchange(Job.FStop,1);
    ForgetCompleted(Job);
  finally LeaveCriticalSection(Guard) end;
  Job.Release;
  Job:=nil;
end;

procedure ReleaseStaticUpload(const Arrays:TGeometryArrays);
var Bytes:QWord;
begin
  { glBufferSubData has copied the last slice. The single active upload is
    already allocated outside the pending queue. Move that same allocation
    into a return slot even if the worker has refilled the queue meanwhile.
    Charge it immediately to block new reservations until it is freed. }
  Bytes:=QWord(Arrays.Count)*(Arrays.CoordinateSize+Arrays.AttributeSize)+
    QWord(Arrays.IndexesCount)*SizeOf(TGeometryIndex);
  if Bytes>=8*1024*1024 then begin
    EnterCriticalSection(Guard);
    try
      if not Closing and (Worker<>nil) and (RetiredBytes=0) and
         (Bytes<=MaxPendingBytes) then begin
        RetiredUpload:=Arrays.DetachUploadData;
        RetiredBytes:=Bytes;
        Inc(PendingBytes,Bytes);
        Wake.SetEvent;
        Exit;
      end;
    finally LeaveCriticalSection(Guard) end;
  end;
  Arrays.FreeData;
end;

procedure TStaticWorker.Execute;
var
  Job,Old:TStaticMeshJob;
  Upload:TObject;
  DropArrays:TGeometryArrays;
  DropBounds:TStaticMeshIndexRanges;
  NowMs:QWord;
  I:Integer;
begin
  while True do begin
    Job:=nil;DropArrays:=nil;DropBounds:=nil;
    EnterCriticalSection(Guard);
    try
      { A camera cut can hide a shape between submission and consumption.
        Retain the reservation while its result is ready. Recycle stale
        numeric buffers on this thread, never while holding the lock. }
      NowMs:=GetTickCount64;
      Upload:=RetiredUpload;RetiredUpload:=nil;
      if Upload=nil then for I:=0 to Completed.Count-1 do begin
        Old:=TStaticMeshJob(Completed[I]);
        if Old.FPrefetched or (NowMs-Old.FLastWanted<ColdResultMs) then Continue;
        DropArrays:=Old.FArrays;Old.FArrays:=nil;
        DropBounds:=Old.FBounds;Old.FBounds:=nil;
        Old.FDiscarded:=True;
        ForgetCompleted(Old);
        Break;
      end;
      if (Upload=nil) and (DropArrays=nil) then begin
        if MeshQueue.Count>0 then begin
          Job:=TStaticMeshJob(MeshQueue[0]);MeshQueue.Delete(0);
        end else if Closing then Exit
        else Wake.ResetEvent;
      end;
    finally LeaveCriticalSection(Guard) end;
    if Upload<>nil then begin
      Upload.Free;
      EnterCriticalSection(Guard);
      try
        Dec(PendingBytes,RetiredBytes);RetiredBytes:=0;
      finally LeaveCriticalSection(Guard) end;
      Continue;
    end;
    if DropArrays<>nil then begin
      DropArrays.Free;DropBounds.Free;
      Continue;
    end;
    if Job=nil then Wake.WaitFor(1000)
    else begin
      Job.Work;
      Job.Release;
    end;
  end;
end;

function PrepareStaticMesh(var Job:TStaticMeshJob; const Geo:TIndexedFaceSetNode;
  UVCount:Integer; WantRanges:Boolean; out ResultArrays:TGeometryArrays;
  out Bounds:TStaticMeshIndexRanges;NeedsTangent:Boolean=False;
  Prefetch:Boolean=False):TStaticMeshState;
var Pending:TStaticMeshJob; Resubmit:Boolean;
begin
  ResultArrays:=nil;Bounds:=nil;
  if Prefetch and (Job<>nil) then Exit(smsPending);
  if Job<>nil then begin
    if InterlockedCompareExchange(Job.FReady,0,0)=0 then Exit(smsPending);
    EnterCriticalSection(Guard);
    try
      { Keep a second large payload in the queue while the worker is
        returning the previous one. Poll only. No added buffer or wait on GL. }
      if not Job.FPrefetched and (RetiredBytes<>0) and
         (Job.FBytes>=8*1024*1024) and (Job.FArrays<>nil) then begin
        Job.FLastWanted:=GetTickCount64;
        Exit(smsPending);
      end;
      ForgetCompleted(Job);
      Resubmit:=Job.FDiscarded or (Job.FTexCoords<>UVCount) or
        (Job.FNeedsTangent<>NeedsTangent);
      if not Resubmit then begin
        ResultArrays:=Job.FArrays;Job.FArrays:=nil;
        Bounds:=Job.FBounds;Job.FBounds:=nil;
      end;
    finally LeaveCriticalSection(Guard) end;
    Job.Release;Job:=nil;
    if ResultArrays<>nil then Exit(smsReady);
    if not Resubmit then Exit(smsUnsupported);
  end;
  Pending:=TStaticMeshJob.Create;
  try
    Pending.FPrefetched:=Prefetch;
    if not Pending.Capture(Geo,UVCount,WantRanges,NeedsTangent) then Exit(smsUnsupported);
    EnterCriticalSection(Guard);
    try
      if Closing then Exit(smsUnsupported);
      if Prefetch then begin
        if (MeshQueue.Count>=MaxMeshQueueLength div 2) or
           (PrefetchBytes+Pending.FBytes>MaxPrefetchBytes) then Exit(smsUnsupported);
      end else if (MeshQueue.Count>=MaxMeshQueueLength) or
         (PendingBytes+Pending.FBytes>MaxPendingBytes) then Exit(smsPending);
      if Worker=nil then begin
        Worker:=TStaticWorker.Create(True);
        Worker.FreeOnTerminate:=False;Worker.Start;
      end;
      Pending.FRefs:=2;
      MeshQueue.Add(Pending);
      if Prefetch then Inc(PrefetchBytes,Pending.FBytes)
      else Inc(PendingBytes,Pending.FBytes);
      Job:=Pending;Pending:=nil;
      Wake.SetEvent;
    finally LeaveCriticalSection(Guard) end;
    Result:=smsPending;
  finally Pending.Free end;
end;

procedure ShutdownWorker;
var I:Integer;
begin
  if Worker=nil then Exit;
  EnterCriticalSection(Guard);
  try
    Closing:=True;
    for I:=0 to MeshQueue.Count-1 do
      InterlockedExchange(TStaticMeshJob(MeshQueue[I]).FStop,1);
    Wake.SetEvent;
  finally LeaveCriticalSection(Guard) end;
  Worker.WaitFor;Worker.Free;
end;

initialization
  InitCriticalSection(Guard);
  MeshQueue:=Classes.TList.Create;
  Completed:=Classes.TList.Create;
  Wake:=TEvent.Create(nil,True,False,'');
finalization
  ShutdownWorker;
  Wake.Free;MeshQueue.Free;Completed.Free;
  DoneCriticalSection(Guard);
end.
