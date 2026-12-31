{%MainUnit castleinternalrenderer.pas}
{
  Copyright 2002-2023 Michalis Kamburelis.

  This file is part of "Castle Game Engine".

  "Castle Game Engine" is free software; see the file COPYING.md,
  included in this distribution, for details about the copyright.

  "Castle Game Engine" is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.

  ----------------------------------------------------------------------------
}

{ Types used by TRendererContextCache. }

{$ifdef read_interface}
//type
  TTextureImageCache = class
    { Full URL of used texture image. Empty ('') if not known
      (or maybe this texture didn't come from any URL, e.g. it's generated). }
    FullUrl: String;
    FlipVertically: Boolean;
    Filter: TTextureFilter;
    Anisotropy: TGLfloat;
    Wrap: TTextureWrap2D;
    GUITexture: boolean;
    References: Cardinal;
    GLName: TGLTexture;
    { Metadata of the source image, retained with the existing GL cache entry.
      Reusing a live GPU texture must not require decoding its URL again. }
    SourceWidth, SourceHeight: Cardinal;
    SourceAlpha: TAlphaChannel;
  end;
  TTextureImageCacheList = {$ifdef FPC}specialize{$endif} TObjectList<TTextureImageCache>;

  TTextureVideoCache = class
    { Full URL of used texture image. Empty ('') if not known
      (or maybe this texture didn't come from any URL, e.g. it's generated). }
    FullUrl: String;
    FlipVertically: Boolean;
    Filter: TTextureFilter;
    Anisotropy: TGLfloat;
    Wrap: TTextureWrap2D;
    GUITexture: boolean;
    References: Cardinal;
    GLVideo: TGLVideo3D;
  end;
  TTextureVideoCacheList = {$ifdef FPC}specialize{$endif} TObjectList<TTextureVideoCache>;

  TTextureCubeMapCache = class
    { Full URL of used texture image. Empty ('') if not known
      (or maybe this texture didn't come from any URL, e.g. it's generated). }
    FullUrl: String;
    Filter: TTextureFilter;
    Anisotropy: TGLfloat;
    References: Cardinal;
    GLName: TGLTexture;
  end;
  TTextureCubeMapCacheList = {$ifdef FPC}specialize{$endif} TObjectList<TTextureCubeMapCache>;

  TTexture3DCache = class
    { Full URL of used texture image. Empty ('') if not known
      (or maybe this texture didn't come from any URL, e.g. it's generated). }
    FullUrl: String;
    Filter: TTextureFilter;
    Anisotropy: TGLfloat;
    Wrap: TTextureWrap3D;
    References: Cardinal;
    GLName: TGLTexture;
  end;
  TTexture3DCacheList = {$ifdef FPC}specialize{$endif} TObjectList<TTexture3DCache>;

  { Cached depth or float texture.
    For now, depth and float textures require the same fields. }
  TTextureDepthOrFloatCache = class
    { Full URL of used texture image. Empty ('') if not known
      (or maybe this texture didn't come from any URL, e.g. it's generated). }
    FullUrl: String;
    Wrap: TTextureWrap2D;
    References: Cardinal;
    GLName: TGLTexture;
  end;
  TTextureDepthOrFloatCacheList = {$ifdef FPC}specialize{$endif} TObjectList<TTextureDepthOrFloatCache>;

  TX3DRendererShape = class;
  TVboType = (vtCoordinate, vtAttribute, vtIndex);
  TVboTypes = set of TVboType;
  TVboArrays = array [TVboType] of TGLBuffer;

  { Cached shape resources. }
  TShapePoseCache = class(TCastleRenderInstanceCache)
  private
    procedure CloseContext(Sender:TObject);
  public
    SharedLease:IInterface;
    SharedBase:Cardinal;
    SharedRevision,SharedGeneration,SharedGeometry:QWord;
    PoseVbo:array[0..1]of TGLBuffer;
    PoseFrame,PoseRevision,SourceGeometryId:QWord;
    PoseSize:Cardinal;
    PoseRead:Integer;
    PoseValid,PosePending:Boolean;
    constructor Create;override;
    destructor Destroy;override;
    procedure ClearPose;
  end;

  TShapeProfileStreams=class(TCastleRenderInstanceCache)
  private
    FLayoutId:QWord;
    procedure CloseContext(Sender:TObject);
  public
    Coordinate,Attribute:TGLBuffer;
    GeometryId:QWord;
    constructor Create;override;
    destructor Destroy;override;
    procedure Prepare(Data:TCastleRenderVertexData;Arrays:TGeometryArrays;LayoutId:QWord);
  end;

  TShapeCache = class(TShapePoseCache)
  private
    RenderOptions: TCastleRenderOptions;
    Geometry: TAbstractGeometryNode;
    State: TX3DGraphTraverseState;
    FogVolumetric: boolean;
    FogVolumetricDirection: TVector3;
    FogVolumetricVisibilityStart: Single;
    References: Cardinal;

    { An instance of TGeometryArrays, decomposing this shape geometry.
      Used to easily render and process this geometry.

      When VBO are supported (all non-ancient GPUs) then TShapeCache
      uses an instance of it only once (in LoadArraysToVbo,
      to load contents to GPU, and then calls Arrays.FreeData).
      But it is later used by outside code multiple times to make draw calls
      (as it is passed by TBaseCoordinateRenderer).
      So storing it in TShapeCache (to be shared when possible) makes sense.

      TShapeCache owns this -- it will be freed when TShapeCache is freed. }
    Arrays: TGeometryArrays;

    { Small CPU hierarchy over unchanged indexed triangle ranges, only
      present on static geometry explicitly marked by its producer. }
    IndexRangeCulling: TStaticMeshIndexRanges;
    {$ifdef STATIC_MESH_WORKER}
    StaticJob:TStaticMeshJob;
    StaticBounds:TStaticMeshIndexRanges;
    {$endif}
    SpatialJob: TSpatialMeshJob;
    SpatialStream: TSpatialMeshIndexStream;
    SpatialVbo, SpatialIndirectVbo: TGLBuffer;
    SpatialUploaded: SizeUInt;
    SpatialUploadFrame: Int64;

    { Geometry-only preparation for surface queries. The first normal draw
      replaces the minimal layout through the existing arrays/VBO path. }
    SurfaceQueryOnly: Boolean;
    GroundUploadPending: Boolean;
    GroundUploadedBytes: array [TVboType] of Cardinal;
    GroundUploadCompletedFrame: QWord;

    { Monotonic identity of the final GPU index topology. Unlike a GL name
      or object pointer this cannot alias a destroyed/recreated cache. Pose,
      origin and coordinate-only animation do not invalidate the indices. }
    DeformedTopologyId: QWord;
    DeformedGeometryId: QWord;

    { What VBOs do we need to reload at next LoadArraysToVbo call.
      This also implies that content for this VBOs needs to be created,
      which may mean we need to change Arrays.
      This is extended at each InvalidateVertexData call. }
    VboToReload: TVboTypes;

    Vbo: TVboArrays;
    SharedVbo: array [TVboType] of TSharedGeometryStream;
    VboAllocatedUsage: TGLenum;
    VboAllocatedSize: array [TVboType] of Cardinal;
    VboCoordinatePreserveGeometryOrder: Boolean; //< copied from TGeometryArrays.CoordinatePreserveGeometryOrder

    Vao: TVertexArrayObject;

    { Source geometry is shared. GPU pose storage belongs to this source in
      ordinary scenes, or to the spatial instance when using frame packets. }
    function PoseCache(const Instance:ICastleRenderInstance):TShapePoseCache;
    function ProfileStreams(Data:TCastleRenderVertexData):TShapeProfileStreams;
    procedure ClearSpatial;
    function PrepareSpatial: Boolean;

    { Like TX3DRendererShape.LoadArraysToVbo,
      but takes explicit DynamicGeometry. }
    procedure LoadArraysToVbo(const DynamicGeometry: Boolean; const StagedGround: Boolean = False);
    procedure GLContextClose;
  public
    constructor Create; override;
    destructor Destroy; override;
    procedure InvalidateVertexData(const Changed: TVboTypes);
    { Debug description of this shape cache. }
    function ToString: String; override;
  end;

  TShapeCacheList = {$ifdef FPC}specialize{$endif} TObjectList<TShapeCache>;

  TX3DGLSLProgram = class;

  TShaderProgramCache = class
  public
    { Drawn resource combinations, owned by the exact linked program. The
      context/program lifetime destroys this set; recycled GL handles can
      never inherit warm status from an earlier program. }
    WarmLayouts: TStringList;
    { Hash of TShader code when initializing this shader
      by LinkProgram. Used to decide when shader needs to be regenerated,
      and when it can be shared. }
    Hash: TShaderCodeHash;
    { Several provisional hashes may describe the same final depth source.
      Aliases refer to this one owner, never to duplicate program wrappers. }
    HashAliases: array of TShaderCodeHash;
    ResidentSourceKey: String;

    { Actual GLSL program. May be @nil (if it failed to link). }
    ShaderProgram: TX3DGLSLProgram;

    References: Cardinal;

    { Context-owned library entry. Shape references may reach zero while the
      code remains ready for another object using the same material family. }
    Resident: Boolean;

    function MatchesHash(const Value: TShaderCodeHash): Boolean;
    function WarmupKeyPrefix: String;
    procedure AddHashAlias(const Value: TShaderCodeHash);
    destructor Destroy; override;
  end;

  TShaderProgramCacheList = {$ifdef FPC}specialize{$endif} TObjectList<TShaderProgramCache>;
{$endif read_interface}

{$ifdef read_implementation}

{ TShapeCache ---------------------------------------------------------------- }

var
  LastDeformedTopologyId: QWord = 0;
  GroundArraysBuildFrame: QWord = High(QWord);
  {$ifndef OpenGLES}
  GroundUploadFrame: QWord;
  GroundUploadRemaining: Cardinal;
  GroundUploadStarted: Boolean;
  {$endif}

{$ifndef OpenGLES}
{ Staged ground meshes can contain several million vertices. A partially
  uploaded tile may leave the frustum before another draw. Retain at most
  one transfer per GL context, and advance it even when the owner is culled.
  This small list is render-thread-only, just like VBO creation and disposal.
  Cache references are weak. Closing or invalidating a cache cancels its slot. }
type
  TGroundTransfer = record
    Context: TRenderContext;
    Owner: TShapeCache;
  end;
var
  GroundTransfers: array of TGroundTransfer;

function ActiveGroundTransfer: TShapeCache;
var I: Integer;
begin
  for I := 0 to High(GroundTransfers) do
    if GroundTransfers[I].Context = RenderContext then
      Exit(GroundTransfers[I].Owner);
  Result := nil;
end;

procedure RegisterGroundTransfer(const Owner: TShapeCache);
var N: Integer;
begin
  Assert(ActiveGroundTransfer = nil);
  N := Length(GroundTransfers);
  SetLength(GroundTransfers, N + 1);
  GroundTransfers[N].Context := RenderContext;
  GroundTransfers[N].Owner := Owner;
end;

procedure UnregisterGroundTransfer(const Owner: TShapeCache);
var I: Integer;
begin
  for I := High(GroundTransfers) downto 0 do
    if GroundTransfers[I].Owner = Owner then
    begin
      GroundTransfers[I] := GroundTransfers[High(GroundTransfers)];
      SetLength(GroundTransfers, High(GroundTransfers));
      Exit;
    end;
end;

procedure AdvanceGroundTransfer;
var Owner: TShapeCache;
begin
  if (Length(GroundTransfers) = 0) or
     (GroundUploadStarted and (GroundUploadFrame = TFramesPerSecond.RenderFrameId)) then Exit;
  Owner := ActiveGroundTransfer;
  if Owner <> nil then
  begin
    Assert(Owner.GroundUploadPending and (Owner.Arrays <> nil));
    Owner.LoadArraysToVbo(False, True);
  end;
end;
{$endif}

function BeginGroundArrays: Boolean;
var Frame: QWord;
begin
  Frame := TFramesPerSecond.RenderFrameId;
  if GroundArraysBuildFrame = Frame then Exit(False);
  {$ifndef OpenGLES}
  { Also progress transfers in a surface-only pass without RenderBegin. }
  AdvanceGroundTransfer;
  if (ActiveGroundTransfer <> nil) or
     (GroundUploadStarted and (GroundUploadFrame = Frame) and (GroundUploadRemaining = 0)) then
    Exit(False);
  {$endif}
  GroundArraysBuildFrame := Frame;
  Result := True;
end;

function NextDeformedTopologyId: QWord;
begin
  Inc(LastDeformedTopologyId);
  Result := LastDeformedTopologyId;
end;

function SpatialIndexBuffersSupported: Boolean; inline;
begin
  {$ifdef OpenGLES}
  Result := False;
  {$else}
  { Upload uses COPY_WRITE_BUFFER to avoid disturbing VAO / CGE bindings.
    VBO and multidraw alone are insufficient on desktop GL 2.x / 3.0. }
  Result := (GLFeatures <> nil) and GLFeatures.VertexBufferObject and
    (GLFeatures.Version_3_1 or GL_ARB_copy_buffer) and
    Assigned(glMultiDrawElements);
  {$endif}
end;

constructor TShapeProfileStreams.Create;
begin
  inherited;
  ApplicationProperties.OnGLContextCloseObject.Add({$ifdef FPC}@{$endif}CloseContext);
end;
destructor TShapeProfileStreams.Destroy;
begin
  ApplicationProperties.OnGLContextCloseObject.Remove({$ifdef FPC}@{$endif}CloseContext);
  CloseContext(nil);inherited;
end;
procedure TShapeProfileStreams.CloseContext(Sender:TObject);
begin FreeBuffer(Coordinate);FreeBuffer(Attribute);FLayoutId:=0 end;
procedure TShapeProfileStreams.Prepare(Data:TCastleRenderVertexData;Arrays:TGeometryArrays;LayoutId:QWord);
const ComponentCounts:array[TGeometryAttribType]of Integer=(1,2,3,4,9,16);
var Coords,Attrs:Pointer;I,J,V:Integer;C,A:PtrUInt;
begin
  if(FLayoutId=LayoutId)and(Coordinate<>GLObjectNone)then Exit;
  if(Arrays=nil)or(Data=nil)then raise EArgumentException.Create('Missing fitted vertex streams');
  if Arrays.Count=0 then begin CloseContext(nil);Exit end;
  if Arrays.CoordinatePreserveGeometryOrder then begin
    if Arrays.Count<>Length(Data.Positions)then
      raise EArgumentException.Create('Fitted profile changed the vertex topology');
  end else if(Arrays.SourceCoordinateIndices=nil)or(Arrays.SourceCoordinateIndices.Count<>Arrays.Count)then
    raise EArgumentException.Create('Missing fitted vertex expansion mapping');
  if Arrays.HasTangent and(Length(Data.Tangents)<>Length(Data.Positions))then
    raise EArgumentException.Create('Fitted profile requires authored tangents');
  for I:=0 to Arrays.Attribs.Count-1 do begin
    J:=Data.AttributeIndex(Arrays.Attribs[I].Name);
    if(J>=0)and(Data.Attributes[J].Components<>ComponentCounts[Arrays.Attribs[I].AType])then
      raise EArgumentException.Create('Fitted attribute type mismatch: '+Arrays.Attribs[I].Name);
  end;
  CloseContext(nil);Coords:=nil;Attrs:=nil;
  try
  try
    GetMem(Coords,SizeUInt(Arrays.Count)*Arrays.CoordinateSize);
    GetMem(Attrs,SizeUInt(Arrays.Count)*Data.AttributeStride);
    for I:=0 to Arrays.Count-1 do begin
      V:=I;if not Arrays.CoordinatePreserveGeometryOrder then V:=Arrays.SourceCoordinateIndices[I];
      if(V<0)or(V>=Length(Data.Positions))then raise EArgumentException.Create('Invalid fitted vertex index');
      C:=PtrUInt(Coords)+SizeUInt(I)*Arrays.CoordinateSize;
      PVector3(C)^:=Data.Positions[V];PVector3(C+SizeOf(TVector3))^:=Data.Normals[V];
      if Arrays.HasTangent then PVector4(C+2*SizeOf(TVector3))^:=Data.Tangents[V];
      A:=PtrUInt(Attrs)+SizeUInt(I)*Data.AttributeStride;
      for J:=0 to High(Data.Attributes)do
        Move(Data.Attributes[J].Values[V*Data.Attributes[J].Components],
          Pointer(A+Data.Attributes[J].Offset)^,Data.Attributes[J].Components*SizeOf(Single));
    end;
    glGenBuffers(1,@Coordinate);RenderContext.BindBuffer[btArray]:=Coordinate;
    glBufferData(GL_ARRAY_BUFFER,SizeUInt(Arrays.Count)*Arrays.CoordinateSize,Coords,GL_STATIC_DRAW);
    if Data.AttributeStride>0 then begin
      glGenBuffers(1,@Attribute);RenderContext.BindBuffer[btArray]:=Attribute;
      glBufferData(GL_ARRAY_BUFFER,SizeUInt(Arrays.Count)*Data.AttributeStride,Attrs,GL_STATIC_DRAW);
    end;
    FLayoutId:=LayoutId;GeometryId:=NextDeformedTopologyId;
  except CloseContext(nil);raise end;
  finally FreeMem(Coords);FreeMem(Attrs) end;
end;
function TShapeCache.ProfileStreams(Data:TCastleRenderVertexData):TShapeProfileStreams;
begin
  Result:=TShapeProfileStreams(Data.ResolveCache(Self,TShapeProfileStreams));
  Result.Prepare(Data,Arrays,DeformedGeometryId);
end;

constructor TShapePoseCache.Create;
begin
  inherited;
  ApplicationProperties.OnGLContextCloseObject.Add({$ifdef FPC}@{$endif}CloseContext);
end;
destructor TShapePoseCache.Destroy;
begin
  ApplicationProperties.OnGLContextCloseObject.Remove({$ifdef FPC}@{$endif}CloseContext);
  ClearPose;
  inherited;
end;
procedure TShapePoseCache.CloseContext(Sender:TObject);
begin ClearPose end;
function TShapeCache.PoseCache(const Instance:ICastleRenderInstance):TShapePoseCache;
begin
  if Instance=nil then Exit(Self);
  Result:=TShapePoseCache(Instance.ResolveCache(Self,TShapePoseCache));
  if Result.SourceGeometryId<>DeformedGeometryId then begin
    Result.ClearPose;Result.SourceGeometryId:=DeformedGeometryId;
  end;
end;

constructor TShapeCache.Create;
begin
  inherited;
  DeformedTopologyId := NextDeformedTopologyId;
  DeformedGeometryId := NextDeformedTopologyId;
  VboToReload := AllVboTypes;
end;

destructor TShapeCache.Destroy;
begin
  FreeAndNil(IndexRangeCulling);
  FreeAndNil(Arrays);
  GLContextClose;
  inherited;
end;

procedure TShapeCache.GLContextClose;
var
  I: TVboType;
begin
  {$ifdef STATIC_MESH_WORKER}
  CancelStaticMesh(StaticJob);
  FreeAndNil(StaticBounds);
  {$endif}
  {$ifndef OpenGLES}
  if GroundUploadPending then
  begin
    UnregisterGroundTransfer(Self);
    { Partial arrays are not a valid draw or contact layout. A culled
      shape may never be drawn again after invalidation. }
    FreeAndNil(Arrays);
  end;
  {$endif}
  GroundUploadPending := False;
  FillChar(GroundUploadedBytes, SizeOf(GroundUploadedBytes), 0);
  DeformedTopologyId := NextDeformedTopologyId;
  DeformedGeometryId := NextDeformedTopologyId;
  FreeAndNil(IndexRangeCulling);
  ClearSpatial;
  ClearPose;
  for I := Low(I) to High(I) do
  begin
      if SharedVbo[I] <> nil then
      begin
        ReleaseSharedGeometry(SharedVbo[I]);
        Vbo[I] := GLObjectNone;
      end else
        FreeBuffer(Vbo[I]);
      VboAllocatedSize[I] := 0;
  end;

  FreeAndNil(Vao);
end;

procedure TShapePoseCache.ClearPose;
begin
  SharedLease:=nil;
  FreeBuffer(PoseVbo[0]);
  FreeBuffer(PoseVbo[1]);
  PoseSize := 0;
  PoseFrame := 0;
  PoseRead := 0;
  PoseValid := false;
  PosePending := false;
end;

procedure TShapeCache.InvalidateVertexData(const Changed: TVboTypes);
begin
  {$ifdef STATIC_MESH_WORKER}
  CancelStaticMesh(StaticJob);
  FreeAndNil(StaticBounds);
  {$endif}
  {$ifndef OpenGLES}
  if GroundUploadPending then
  begin
    UnregisterGroundTransfer(Self);
    { Partial arrays are not a valid draw or contact layout. A culled
      shape may never be drawn again after invalidation. }
    FreeAndNil(Arrays);
  end;
  {$endif}
  GroundUploadPending := False;
  FillChar(GroundUploadedBytes, SizeOf(GroundUploadedBytes), 0);
  ClearSpatial;
  FreeAndNil(IndexRangeCulling);
  { The old pose cannot be replayed after geometry or weights change. }
  PoseValid := false;
  VboToReload := VboToReload + Changed;
end;

procedure TShapeCache.ClearSpatial;
begin
  if SpatialJob<>nil then begin SpatialJob.Cancel;SpatialJob.Release;SpatialJob:=nil end;
  FreeAndNil(SpatialStream);
  FreeBuffer(SpatialVbo);FreeBuffer(SpatialIndirectVbo);
  SpatialUploaded:=0;SpatialUploadFrame:=-1;
end;
function TShapeCache.PrepareSpatial:Boolean;
{$ifndef OpenGLES}
var Bytes,Amount:SizeUInt;OldBuffer:GLint;
{$endif}
begin
  Result:=False;
  {$ifndef OpenGLES}
  if not UseSpatialIndexStreams or not SpatialRenderAllowed or
     not SpatialIndexBuffersSupported then Exit;
  if (SpatialJob<>nil) and SpatialJob.Ready then begin
    SpatialStream:=SpatialJob.TakeResult;SpatialJob.Release;SpatialJob:=nil;
  end;
  if SpatialStream=nil then Exit;
  Bytes:=SizeUInt(SpatialStream.IndexCount)*SizeOf(TGeometryIndex);
  if Bytes=0 then Exit;
  if SpatialUploaded<Bytes then begin
    if SpatialUploadFrame=TFramesPerSecond.RenderFrameId then Exit;
    SpatialUploadFrame:=TFramesPerSecond.RenderFrameId;
    Amount:=SpatialUploadAllowance(SpatialUploadFrame,Bytes-SpatialUploaded);
    if Amount=0 then Exit;
    glGetIntegerv(GL_COPY_WRITE_BUFFER_BINDING,@OldBuffer);
    try
      if SpatialVbo=0 then begin
        glGenBuffers(1,@SpatialVbo);glBindBuffer(GL_COPY_WRITE_BUFFER,SpatialVbo);
        glBufferData(GL_COPY_WRITE_BUFFER,Bytes,nil,GL_STATIC_DRAW);
      end else glBindBuffer(GL_COPY_WRITE_BUFFER,SpatialVbo);
      glBufferSubData(GL_COPY_WRITE_BUFFER,SpatialUploaded,Amount,
        Pointer(PtrUInt(SpatialStream.IndexData)+SpatialUploaded));
      Inc(SpatialUploaded,Amount);Inc(SpatialUploadBytes,Amount);
      if SpatialUploaded=Bytes then SpatialStream.ReleaseUploadedIndices;
    finally glBindBuffer(GL_COPY_WRITE_BUFFER,OldBuffer) end;
  end;
  Result:=SpatialUploaded=Bytes;
  {$endif}
end;

procedure TShapeCache.LoadArraysToVbo(const DynamicGeometry: Boolean; const StagedGround: Boolean);
var
  DataUsage: TGLenum;
  NewVbos: boolean;
  GroundTransferred: Boolean;

  {$ifndef OpenGLES}
  function UploadGroundStream(const Kind: TVboType; const Size: Cardinal;
    const Data: Pointer): Boolean;
  var Amount: Cardinal;
  begin
    if GroundUploadedBytes[Kind] = Size then Exit(True);
    if GroundUploadRemaining = 0 then Exit(False);
    if Vbo[Kind] = GLObjectNone then
      Vbo[Kind] := glCreateBuffer();
    glBindBuffer(GL_COPY_WRITE_BUFFER, Vbo[Kind]);
    if GroundUploadedBytes[Kind] = 0 then
    begin
      glBufferData(GL_COPY_WRITE_BUFFER, Size, nil, GL_STATIC_DRAW);
      VboAllocatedSize[Kind] := Size;
    end;
    Amount := Min(Size - GroundUploadedBytes[Kind], GroundUploadRemaining);
    glBufferSubData(GL_COPY_WRITE_BUFFER, GroundUploadedBytes[Kind], Amount,
      Pointer(PtrUInt(Data) + GroundUploadedBytes[Kind]));
    Inc(GroundUploadedBytes[Kind], Amount);
    Dec(GroundUploadRemaining, Amount);
    Result := GroundUploadedBytes[Kind] = Size;
  end;

  function UploadGround: Boolean;
  const BytesPerFrame = 16 * 1024 * 1024;
  var PreviousCopyBuffer: GLint; Frame, Started: QWord; Before: Cardinal;
  begin
    Frame := TFramesPerSecond.RenderFrameId;
    if not GroundUploadStarted or (GroundUploadFrame <> Frame) then
    begin
      GroundUploadStarted := True;
      GroundUploadFrame := Frame;
      GroundUploadRemaining := BytesPerFrame;
    end;
    if GroundUploadRemaining = 0 then Exit(False);
    Before := GroundUploadRemaining;
    Started := GetTickCount64;
    glGetIntegerv(GL_COPY_WRITE_BUFFER_BINDING, @PreviousCopyBuffer);
    try
      Result :=
        UploadGroundStream(vtCoordinate, Arrays.Count * Arrays.CoordinateSize, Arrays.CoordinateArray) and
        UploadGroundStream(vtAttribute, Arrays.Count * Arrays.AttributeSize, Arrays.AttributeArray);
      if Result and (Arrays.Indexes <> nil) then
        Result := UploadGroundStream(vtIndex, Arrays.Indexes.Count * SizeOf(TGeometryIndex), Arrays.Indexes.L);
    finally
      glBindBuffer(GL_COPY_WRITE_BUFFER, PreviousCopyBuffer);
    end;
    if GetEnvironmentVariable('REZVIVO_TILE_MOUNT_PROFILE') = '1' then
      WritelnLog('ResourcePrepare', 'stage=ground_vbo_slice frame=%d bytes=%d ms=%d complete=%d',
        [Frame, Before - GroundUploadRemaining, GetTickCount64 - Started, Ord(Result)]);
  end;
  {$endif}

  { Bind Vbo buffer and load data. Updates AllocatedSize.

    Uses glBufferSubData if possible, as it may be faster than glBufferData
    (not confirmed by tests, but OpenGL docs suggest it:
    https://registry.khronos.org/OpenGL-Refpages/gl4/html/glBufferSubData.xhtml
    "When replacing the entire data store, consider using glBufferSubData
    rather than completely recreating the data store with glBufferData.
    This avoids the cost of reallocating the data store. " ). }
  procedure BufferData(const VboType: TVboType;
    const Target: TBufferTarget; const Size: Cardinal; const Data: Pointer);
  var
    TargetGL: TGLenum;
    Shared: TSharedGeometryStream;
    Detached: Boolean;
  begin
    { It may happen that Data = nil, because Arrays.AttributeSize may be 0
      (some shapes just don't need extra per-vertex attributes).

      We should not proceed then.
      Passing Data = nil to glBufferSubData can make actual bugs:
      see the testcase from
      https://github.com/castle-engine/castle-engine/issues/389 :
      open dragon.json, turn on "Dynamic Batching", run some animation
      -- it will update VBOs each frame, and on at least some systems
      (confirmed on 3 systems with NVidia on Windows) it will cause
      weird problems (like unrelated buffers are trashed with garbage).
      Strangely glBufferData doesn't have a problem with Data = nil,
      but we also avoid it. }
    { A zero-length list may retain allocated storage. Its pointer is then
      non-nil although there is no stream to upload (e.g. hidden wardrobe
      faces). Size, not pointer identity, determines whether it is empty. }
    if Size = 0 then
    begin
      if SharedVbo[VboType] <> nil then
      begin
        ReleaseSharedGeometry(SharedVbo[VboType]);
        Vbo[VboType] := GLObjectNone;
      end else
        FreeBuffer(Vbo[VboType]);
      VboAllocatedSize[VboType] := 0;
      FreeAndNil(Vao);
      PoseValid := false;
      Exit;
    end;
    if Data = nil then
      raise EArgumentException.Create('Nonempty geometry stream has no data');

    if NewVbos or
       (VboType in VboToReload) or
       { In normal circumstances, when vbo is already loaded,
         it should have already the appropriate size. But through VRML/X3D
         events, user may be able to actually incorrectly change
         coordinates, such that new ones have different size than the old ones
         --- in this case, VboToReload optimization fails, and we have
         to reload data (or we'll get terrible OpenGL segfaults later,
         as it tries to access non-existent data from vertex arrays). }
       (VboAllocatedSize[VboType] <> Size) then
    begin
      if VboType = vtIndex then
        DeformedTopologyId := NextDeformedTopologyId;
      if VboType = vtCoordinate then
        DeformedGeometryId := NextDeformedTopologyId;
      if ((RenderOptions.ShareSourceGeometry) or ((not DynamicGeometry) and (Geometry <> nil) and
        Geometry.MetadataBoolean['castle.sharedSourceGeometry'])) and
        { A device may choose CPU skinning automatically even when GPU
          animation was requested. Animated CPU coordinates are mutable;
          never hash and retain a new source stream on every such frame. }
        ((State=nil) or (State.Skin=nil) or (State.Skin.InternalMeshCalculation<>mcCpu)) then
      begin
        { Only source bytes are interned. The shape's VAO, effect uniforms
          and transform-feedback result remain private to this instance.
          Acquire first: a reload of identical bytes can retain the buffer. }
        Shared := AcquireSharedGeometry(Ord(VboType), Target, Size, Data);
        if SharedVbo[VboType] <> nil then
          ReleaseSharedGeometry(SharedVbo[VboType])
        else
          FreeBuffer(Vbo[VboType]);
        SharedVbo[VboType] := Shared;
        Vbo[VboType] := Shared.Buffer;
        VboAllocatedSize[VboType] := Size;
        FreeAndNil(Vao);
        PoseValid := false;
        Exit;
      end;
      { A mutable/editor path can replace a shared source at any time.
        Detach before writing, even if this was its last reference. }
      Detached := SharedVbo[VboType] <> nil;
      if Detached then
      begin
        ReleaseSharedGeometry(SharedVbo[VboType]);
        Vbo[VboType] := GLObjectNone;
        FreeAndNil(Vao);
        PoseValid := false;
      end;
      if Vbo[VboType] = GLObjectNone then
      begin
        Vbo[VboType] := glCreateBuffer();
        Detached := true;
      end;
      RenderContext.BindBuffer[Target] := Vbo[VboType];
      TargetGL := BufferTargetGL[Target];
      if NewVbos or Detached or
        (VboAllocatedUsage <> DataUsage) or
        (VboAllocatedSize[VboType] <> Size) then
      begin
        glBufferData(TargetGL, Size, Data, DataUsage);
        VboAllocatedSize[VboType] := Size;
      end else
        glBufferSubData(TargetGL, 0, Size, Data);
    end;
  end;

  function VboTypesToStr(const VboTypes: TVboTypes): string;
  const
    Names: array [TVboType] of string =
    ( 'Coordinate', 'Attribute', 'Index' );
  var
    I: TVboType;
  begin
    Result := '';
    for I := Low(I) to High(I) do
      if I in VboTypes then
      begin
        if Result <> '' then Result := Result + ',';
        Result := Result + Names[I];
      end;
    Result := '[' + Result + ']';
  end;

  procedure CreateVbo;
  var
    VboType: TVboType;
  begin
    { Shared streams acquire an existing handle below. Do not allocate and
      immediately delete three dummy GL objects for every new character. }
    if RenderOptions.ShareSourceGeometry then Exit;
    for VboType := Low(VboType) to High(VboType) do
      Vbo[VboType] := glCreateBuffer();
  end;

begin
  GroundTransferred := False;
  {$ifndef OpenGLES}
  if StagedGround then
  begin
    if not GroundUploadPending then
    begin
      { Partial data is never eligible for drawing or contact queries. }
      RegisterGroundTransfer(Self);
      GroundUploadPending := True;
      FillChar(GroundUploadedBytes, SizeOf(GroundUploadedBytes), 0);
      FreeAndNil(Vao);
      DeformedTopologyId := NextDeformedTopologyId;
      DeformedGeometryId := NextDeformedTopologyId;
    end;
    if ActiveGroundTransfer <> Self then Exit;
    if not UploadGround then Exit;
    GroundTransferred := True;
    GroundUploadCompletedFrame := TFramesPerSecond.RenderFrameId;
  end;
  {$endif}
  { Build from the final arrays, not the source IndexedFaceSet: the arrays
    generator may duplicate/remap vertices for normals or UV seams. Keep
    triangle/index order intact for surface queries. Opted-in shaders must
    not use gl_PrimitiveID (each separate draw restarts that counter).
    Bounds are also created while the A/B switch is off, so switching on
    never requires VBO regeneration or synchronous readback. }
  ClearSpatial;
  {$ifndef OpenGLES}
  if UseSpatialIndexStreams and SpatialRenderAllowed and SpatialIndexBuffersSupported and
     not DynamicGeometry and (Geometry<>nil) and
     Geometry.MetadataBoolean['castle.spatialIndexStream'] and
     (Arrays<>nil) and not Arrays.DataFreed and (Arrays.Indexes<>nil) and
     (Arrays.Indexes.Count>=4096*3) then
    SpatialJob:=QueueSpatialMesh(Arrays,Geometry.MetadataDouble['castle.staticIndexRangePadding']);
  {$endif}
  FreeAndNil(IndexRangeCulling);
  {$ifdef STATIC_MESH_WORKER}
  IndexRangeCulling:=StaticBounds;
  StaticBounds:=nil;
  {$endif}
  { The individual-draw fallback was slower in measurements. GLES and
    desktop drivers without multi-draw keep the original single draw and
    do not pay the hierarchy's construction or memory cost. }
  {$ifndef OpenGLES}
  if (IndexRangeCulling=nil) and GLFeatures.VertexBufferObject and Assigned(glMultiDrawElements) and
     (not DynamicGeometry) and (Geometry <> nil) and
     Geometry.MetadataBoolean['castle.staticIndexRangeCulling'] and
     (Arrays <> nil) and (not Arrays.DataFreed) and
     (Arrays.Primitive = gpTriangles) and (Arrays.Counts = nil) and
     (Arrays.Indexes <> nil) and (Arrays.Indexes.Count >= 4096 * 3) then
    IndexRangeCulling := TStaticMeshIndexRanges.Create(Arrays,
      Geometry.MetadataDouble['castle.staticIndexRangePadding']
      {$ifdef STATIC_MESH_WORKER},OpaqueMeshGroups(Geometry){$endif});
  {$endif}

  if GLFeatures.VertexBufferObject then
  begin
    { In case of VBO not supported (ancient GPUs), we do not free data in Arrays,
      it will be used to provide data at each draw call. }
    Assert(not Arrays.DataFreed);

    NewVbos := Vbo[vtCoordinate] = GLObjectNone;
    if NewVbos then
    begin
      CreateVbo;
      if LogRenderer then
        WritelnLog('Renderer', Format('Creating and loading data to VBOs (%d,%d,%d)',
          [Vbo[vtCoordinate], Vbo[vtAttribute], Vbo[vtIndex]]));
    end else
    begin
      if LogRenderer then
        WritelnLog('Renderer', Format('Loading data to existing VBOs (%d,%d,%d), reloading %s',
          [Vbo[vtCoordinate], Vbo[vtAttribute], Vbo[vtIndex],
           VboTypesToStr(VboToReload)]));
    end;

    if DynamicGeometry then
      { GL_STREAM_DRAW is most suitable if we will modify this every frame,
        according to
        https://www.khronos.org/opengl/wiki/Buffer_Object
        https://computergraphics.stackexchange.com/questions/5712/gl-static-draw-vs-gl-dynamic-draw-vs-gl-stream-draw-does-it-matter
      }
      DataUsage := GL_STREAM_DRAW
    else
      DataUsage := GL_STATIC_DRAW;

    VboCoordinatePreserveGeometryOrder := Arrays.CoordinatePreserveGeometryOrder;

    if not GroundTransferred then
    begin
      BufferData(vtCoordinate, btArray,
        Arrays.Count * Arrays.CoordinateSize, Arrays.CoordinateArray);

      BufferData(vtAttribute, btArray,
        Arrays.Count * Arrays.AttributeSize, Arrays.AttributeArray);

      if Arrays.Indexes <> nil then
        BufferData(vtIndex, btElementArray,
          Arrays.Indexes.Count * SizeOf(TGeometryIndex), Arrays.Indexes.L)
      else
        BufferData(vtIndex, btElementArray, 0, nil);
    end;
    VboAllocatedUsage := DataUsage;

    {$ifdef STATIC_MESH_WORKER}
    if GroundTransferred then ReleaseStaticUpload(Arrays) else
    {$endif}
      Arrays.FreeData;

    if GLFeatures.VertexArrayObject and (Vao = nil) then
      Vao := TVertexArrayObject.Create(nil);
  end;

  {$ifndef OpenGLES}
  if GroundUploadPending then UnregisterGroundTransfer(Self);
  {$endif}
  GroundUploadPending := False;
  VboToReload := [];
end;

function TShapeCache.ToString: String;
var
  ShapeNodeName: String;
begin
  if State.ShapeNode <> nil then
    ShapeNodeName := ' ' + State.ShapeNode.X3DName
  else
    ShapeNodeName := '';
  Result := Format('Shape%s %s (%s): %d', [
    ShapeNodeName,
    PointerToStr(Self),
    Geometry.X3DType,
    References
  ]);
end;

{ TShaderProgramCache -------------------------------------------------------- }

function TShaderProgramCache.MatchesHash(const Value: TShaderCodeHash): Boolean;
var I: Integer;
begin
  if Hash = Value then Exit(True);
  for I := 0 to High(HashAliases) do
    if HashAliases[I] = Value then Exit(True);
  Result := False;
end;

procedure TShaderProgramCache.AddHashAlias(const Value: TShaderCodeHash);
var I: Integer;
begin
  if MatchesHash(Value) then Exit;
  I := Length(HashAliases);
  SetLength(HashAliases, I + 1);
  HashAliases[I] := Value;
end;

function TShaderProgramCache.WarmupKeyPrefix:String;
begin
  Result:='';
  if Resident and (ShaderProgram<>nil) and (ShaderProgram.WarmupSourceKey<>'') then
    if ResidentSourceKey<>'' then
      { Native depth lookup accepts an identical final source across provisional hashes. }
      Result:='depth|'+ShaderProgram.WarmupSourceKey+'|'
    else Result:=ShaderProgram.WarmupSourceKey+'|'+Hash.ToString+'|';
end;

destructor TShaderProgramCache.Destroy;
begin
  FreeAndNil(WarmLayouts);
  FreeAndNil(ShaderProgram);
  inherited;
end;

{$endif}
