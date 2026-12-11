{ Opt-in character instancing. CPU packets remain immutable and are retained
  through each render pass. Geometry, texture resources and shaders are shared;
  numerical appearance/pose data and object matrices are indexed by instance. }
unit CastleInstanceBatches;
{$I castleconf.inc}
interface
uses Classes, SysUtils, Generics.Collections, CastleVectors, CastleSceneInternalShape, CastleRenderOptions,
  CastleRenderInstance, CastleInstanceParameters, CastleRendererInternalShader,CastleInstanceMatrixCompute,
  CastleInstanceParameterCompute,CastleInstanceResidentParameters,CastleInstanceDeformation;
type
  ENativePoseUnavailable = class(EInstanceBatchUnsupported);
  TInstanceMaterialRows=record Rows:array[0..3]of TVector4 end;
  TInstanceDrawItem=record
    Shape:TGLShape;
    RenderOptions:TCastleRenderOptions;
    SceneTransform:TMatrix4;
    InstanceValues:ICastleRenderInstance;
    DepthRange:TDepthRange;
    ShadowVolumesReceiver,ShadowCatcher:Boolean;
  end;
  TInstanceBatches=class;
  TInstanceDrawBatch=class;
  TInstanceBindingMemo=class
    Owner:ICastleRenderInstance;
    Identity:IInterface;
    Bindings:TInstanceParameterBindings;
    TextureSources:array of TObject;
    BindingKey:String;
    ExpensiveDeformation,Accepted:Boolean;
    LastUsed:QWord;
  end;
  TInstancePreparedEntry=record
    Batch:TInstanceDrawBatch;
    StaticMatrix,Negative:Boolean;
  end;
  TInstancePreparedPlan=class
    Owner:ICastleRenderInstance;
    Signature:String;
    LastUsed:QWord;
    Entries:array of TInstancePreparedEntry;
  end;
  TInstanceDeformationMemo=record
    Key:TInstanceDeformationKey;
    VertexBase:Integer;
    Lease:IInterface;
    LastUsed:QWord;
  end;
  TInstanceDrawBatch=class
  private
    FOwner:TInstanceBatches;
    FCount:Integer;
    FDraws:TInstanceParameterVectors;
    FUploadedDraws:TInstanceParameterVectors;
    FUploadedDrawCount:Integer;
    FBindingDescriptors:TInstanceParameterVectors;
    FDescriptorBase:Integer;
    FTexture,FDrawBuffer:Cardinal;
    FTextureSources:array of TObject;
    FTextureValues:array of TObject;
    FSavedActive,FSavedData,FSavedDraws,FUnit:Integer;
    FBound:Boolean;
    FBoundPose:Boolean;
    FSavedPose:Integer;
    FPoseKeys:array of TInstanceDeformationKey;
    FPoseSource:TInstanceDeformationSource;
    FPoseMemo:array of TInstanceDeformationMemo;
    FPoseMemoStride:Integer;
    FPoseMemoFrame:QWord;
    FPoseLease,FCompletedLease:IInterface;
    FPoseFirst,FPoseVertexCount:Integer;
    FPoseReady,FPoseCapture,FNativePose:Boolean;
    FPoseFused,FPoseStorePending:Boolean;
    FPoseStorageBase,FPoseStorageCount,FPoseToken:Integer;
    FBindingOwner:ICastleInstanceParameters;
    FBindingsValid:Boolean;
    FExpensiveDeformation:Boolean;
    FMaterialOffsets:array[0..4]of Integer;
    FMaterialDefaults:array[0..4]of TVector4;
    FMaterialSource:TObject;
    FLastUsed:QWord;
    procedure ResetPass;
    procedure ReleaseBindings;
    function MemoIndex(const Index:Integer):Integer;
    procedure RememberDeformation(Index,Base:Integer;const Lease:IInterface);
  public
    Key,BindingKey:String;
    Bindings:TInstanceParameterBindings;
    DirectionalLights:TInstanceDirectionalLights;
    Items:array of TInstanceDrawItem;
    Rejected,Rendered,Submitted:Boolean;
    RigidColor:Boolean;
    destructor Destroy;override;
    procedure Bind(const ProgramObject:TX3DShaderProgram;const TextureUnit:Integer);
    procedure Unbind;
    procedure CopyItem(const Index:Integer;const Destination:TCollectedShape);
    procedure PlanDeformation(const CanCache:Boolean;
      VertexCount:Integer;SourceGeometryId,ProfileGeometryId:QWord;const Requested,NativePose:Boolean);
    procedure PrepareDeformation(const ProgramObject:TX3DShaderProgram);
    procedure CompleteDeformation(const Success:Boolean);
    class function DeformationSupported:Boolean;static;
    property Count:Integer read FCount;
    property DeformationReady:Boolean read FPoseReady;
    property DeformationFused:Boolean read FPoseFused;
    property ExpensiveDeformation:Boolean read FExpensiveDeformation;
  end;
  TInstanceBatches=class
  private
    type TProducerGroup=record
      Producer:ICastleInstanceGpuProducer;
      Inputs:array of IInterface;
      Bases:array of Integer;
    end;
    var FProducers:array of TProducerGroup;
    FGroups:{$ifdef FPC}specialize{$endif} TObjectList<TInstanceDrawBatch>;
    FFreeGroups:{$ifdef FPC}specialize{$endif} TObjectList<TInstanceDrawBatch>;
    FKeys:{$ifdef FPC}specialize{$endif} TDictionary<String,TInstanceDrawBatch>;
    FPlans:{$ifdef FPC}specialize{$endif} TObjectDictionary<String,TInstancePreparedPlan>;
    FBindingMemos:{$ifdef FPC}specialize{$endif} TObjectDictionary<String,TInstanceBindingMemo>;
    FUseBindingMemos:Boolean;
    FEnvironments:{$ifdef FPC}specialize{$endif} TDictionary<String,String>;
    FCollected:{$ifdef FPC}specialize{$endif} TDictionary<TCollectedShape,TInstanceDrawBatch>;
    FShapeUses:{$ifdef FPC}specialize{$endif} TDictionary<TGLShape,Integer>;
    FRenderShapes,FRenderPool:TCollectedShapeList;
    FRenderPoolUsed:Integer;
    FPackets:{$ifdef FPC}specialize{$endif} TDictionary<Pointer,Integer>;
    FMaterialReads:{$ifdef FPC}specialize{$endif} TDictionary<TObject,TInstanceMaterialRows>;
    FRetained:array of ICastleInstanceParameters;
    FData:TInstanceParameterVectors;
    FUsed,FRetainedCount:Integer;
    FTexture:Cardinal;
    FPrepared:Boolean;
    FMatrixCompute:TInstanceMatrixCompute;
    FMatrixView:TMatrix4;
    FParameterCompute:TInstanceParameterCompute;
    FResident:TInstanceResidentParameters;
    FTextureUsage:TInstanceTextureUsageCache;
    FUseParameterCompute:Boolean;
    FAtlasHeight:Integer;
    FRigidColorGroupCount:Integer;
    FMaxTextureUnits,FMaxDrawRows:Integer;
    FCacheFrame:QWord;
    FLastMaintenanceFrame:QWord;
    FHasMaintenanceFrame:Boolean;
    FFrameCacheAge:Boolean;
    FDisableShadowVolumeCastingLights:Boolean;
    FStorageBound:Boolean;
    FStorageErrorSerial:QWord;
    FSavedStorage,FSavedStorageGeneric:Integer;
    FSavedStorageStart,FSavedStorageSize:Int64;
    FCompleted:array of TInstanceDrawBatch;
    FCompletedCount:Integer;
    procedure BindDeformationStorage(Base,Count:Integer);
    procedure QueueDeformation(B:TInstanceDrawBatch);
    function Append(const Values:PVector4;const Count:Integer):Integer;
    function AcquireRenderShape(const Source:TCollectedShape):TCollectedShape;
    function AcquireDrawBatch:TInstanceDrawBatch;
    function BuildBindings(B:TInstanceDrawBatch;C:TCollectedShape;
      const L:TInstanceParameterLayout):Boolean;
    function PrepareBindings(B:TInstanceDrawBatch;C:TCollectedShape;
      const L:TInstanceParameterLayout):Boolean;
    procedure CacheMaterial(B:TInstanceDrawBatch;C:TCollectedShape;L:TInstanceParameterLayout);
    function PreparedPlan(C:TCollectedShape):TInstancePreparedPlan;
  public
    constructor Create;
    destructor Destroy;override;
    procedure Clear;
    { Also called for empty/ordinary passes. Persistent owners must expire
      even after the last instance disappears or instancing is disabled. }
    procedure MaintainFrame(const AdvancePass:Boolean=False);
    procedure GLContextClose;
    { A contiguous run of generated character draws owns temporary SSBO
      state. Close it before any ordinary/custom draw, and in the render
      finally. This keeps foreign state intact without querying it for
      every small garment/hair shape. }
    procedure EndDeformationRun(const Success:Boolean);
    procedure Build(const Shapes:TCollectedShapeList;const View:TMatrix4);
    procedure BuildRigidColors(const Shapes:TCollectedShapeList;const View:TMatrix4);
    procedure FinishRigidColors;
    procedure ExpandOrdinary(const Shapes:TCollectedShapeList);
    { Static packets borrow source scene shapes only until the current pass
      ends. Release binding/plan owners while keeping reusable GL buffers. }
    procedure ForgetPassBindings;
    function Group(const C:TCollectedShape):TInstanceDrawBatch;
    class function Supported:Boolean;static;
    property DisableShadowVolumeCastingLights:Boolean
      read FDisableShadowVolumeCastingLights write FDisableShadowVolumeCastingLights;
    property RenderShapes:TCollectedShapeList read FRenderShapes;
  end;
var
  UseCharacterInstancing:Boolean=True;
  SkipCharacterSingletonPreparation:Boolean=True;
  CharacterSingletonBypasses:QWord;
  UseCharacterResidentParameters:Boolean=True;
  UseCharacterPreparedBatches:Boolean=True;
  UseCharacterLightRows:Boolean=True;
  UseCharacterLightRowCache:Boolean=True;
  UseCharacterDrawUploadCache:Boolean=True;
  CharacterLightRowEvaluations,CharacterLightRowReuses:QWord;
  CharacterDrawUploads,CharacterDrawUploadReuses:QWord;
  { The ready-vertex path trades deformation ALU for storage bandwidth and
    synchronization. Plain skinning need not benefit; retain an all-shapes
    diagnostic switch while selecting body/cloth effects on the cold path. }
  UseCharacterDeformationCheapShapes:Boolean=False;
  CharacterPreparedBatchHits,CharacterPreparedBatchMisses:QWord;
  { Optional CPU wall diagnostics, gated by the existing renderer profiler. }
  InstanceDeformationPlanSeconds,InstanceDeformationSubmitSeconds:Double;
  InstanceDeformationCaptureSeconds,InstanceDeformationStoreSeconds:Double;
  InstanceDeformationCompleteSeconds:Double;
  { Disjoint wall scopes inside Build. GL limit/state operations may wait for
    earlier GPU work; these numbers must not be labelled pure CPU time. }
  InstanceBuildClearSeconds,InstanceBuildReserveSeconds,InstanceBuildLimitSeconds,
    InstanceBuildPlanSeconds,InstanceBuildProcessSeconds,InstanceBuildPruneSeconds,
    InstanceExpandSeconds:Double;
  InstanceExpandCalls:QWord;
  InstanceBindingBuildSeconds:Double;
  InstanceBindingBuildCalls,InstancePlanEvictions,InstanceGroupEvictions:QWord;
  InstanceBindingMemoHits,InstanceBindingMemoMisses:QWord;
  InstanceBindingNegativeHits,InstanceBindingRejectedCalls:QWord;
  InstanceBindingRejectedSeconds:Double;
  CharacterInstanceDraws,CharacterInstancedShapes,CharacterInstanceFallbacks:QWord;
  CharacterInstanceBuilds,CharacterInstanceCandidates,CharacterInstanceNoLayout,
    CharacterInstanceNoBindings,CharacterInstanceEligible:QWord;
implementation
uses Math, X3DNodes, X3DFields, CastleShapes, CastleImages, CastleScene,
  CastleGLUtils, CastleGLVersion, CastleRenderContext, CastleLog,CastleTimeUtils,
  CastleInternalResourceWarmup,
  {$ifdef OpenGLES}CastleGLES{$else}CastleGL{$endif};
const DrawRows=InstanceDrawBaseRows;
var UseNegativeBindingMemos:Boolean=True;
type TVectorBuffer=array[0..(MaxInt div SizeOf(TVector4))-1]of TVector4;
  PVectorBuffer=^TVectorBuffer;
  TParameterPatchBuffer=array[0..(MaxInt div SizeOf(TInstanceParameterPatch))-1]of TInstanceParameterPatch;
  PParameterPatchBuffer=^TParameterPatchBuffer;
  TDirectionalRowsMemo=record
    Light:TLightInstance;
    Rows:array[0..InstanceDirectionalLightRows-1]of TVector4;
  end;

procedure Upload(var Texture:Cardinal;const Rows:TInstanceParameterVectors;const Used:Integer;
  const AllocateOnly:Boolean=False);
{$ifndef OpenGLES}
var OldActive,OldBinding,OldUnpack,OldRow,OldSkipRows,OldSkipPixels,OldPbo,H:Integer;
begin
  H:=(Used+InstanceParameterTextureWidth-1)div InstanceParameterTextureWidth;
  if (H=0)or(not AllocateOnly and(Length(Rows)<H*InstanceParameterTextureWidth))then
    raise EInstanceBatchUnsupported.Create('Incomplete instance texture');
  glGetIntegerv(GL_ACTIVE_TEXTURE,@OldActive);
  glActiveTexture(GL_TEXTURE0);glGetIntegerv(GL_TEXTURE_BINDING_2D,@OldBinding);
  glGetIntegerv(GL_UNPACK_ALIGNMENT,@OldUnpack);
  glGetIntegerv(GL_UNPACK_ROW_LENGTH,@OldRow);
  glGetIntegerv(GL_UNPACK_SKIP_ROWS,@OldSkipRows);
  glGetIntegerv(GL_UNPACK_SKIP_PIXELS,@OldSkipPixels);
  glGetIntegerv(GL_PIXEL_UNPACK_BUFFER_BINDING,@OldPbo);
  try
    glBindBuffer(GL_PIXEL_UNPACK_BUFFER,0);
    glPixelStorei(GL_UNPACK_ALIGNMENT,4);glPixelStorei(GL_UNPACK_ROW_LENGTH,0);
    glPixelStorei(GL_UNPACK_SKIP_ROWS,0);glPixelStorei(GL_UNPACK_SKIP_PIXELS,0);
    if Texture=0 then glGenTextures(1,@Texture);
    glBindTexture(GL_TEXTURE_2D,Texture);
    glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MAG_FILTER,GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_WRAP_S,GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_WRAP_T,GL_CLAMP_TO_EDGE);
    { Orphan storage: submitted shadow/colour passes retain their own data. }
    if AllocateOnly then
      glTexImage2D(GL_TEXTURE_2D,0,GL_RGBA32F,InstanceParameterTextureWidth,H,0,GL_RGBA,GL_FLOAT,nil)
    else glTexImage2D(GL_TEXTURE_2D,0,GL_RGBA32F,InstanceParameterTextureWidth,H,
      0,GL_RGBA,GL_FLOAT,@Rows[0]);
  finally
    glBindBuffer(GL_PIXEL_UNPACK_BUFFER,OldPbo);
    glPixelStorei(GL_UNPACK_ALIGNMENT,OldUnpack);glPixelStorei(GL_UNPACK_ROW_LENGTH,OldRow);
    glPixelStorei(GL_UNPACK_SKIP_ROWS,OldSkipRows);glPixelStorei(GL_UNPACK_SKIP_PIXELS,OldSkipPixels);
    glBindTexture(GL_TEXTURE_2D,OldBinding);glActiveTexture(OldActive);
  end;
end;
{$else}begin raise EInstanceBatchUnsupported.Create('Instance backend unavailable') end;{$endif}

destructor TInstanceDrawBatch.Destroy;
begin
  {$ifndef OpenGLES}
  if FTexture<>0 then glDeleteTextures(1,@FTexture);
  if FDrawBuffer<>0 then glDeleteBuffers(1,@FDrawBuffer);
  {$endif}
  inherited;
end;
procedure TInstanceDrawBatch.ResetPass;
var I:Integer;
begin
  Unbind;
  if FPoseMemoFrame<>TFramesPerSecond.FrameId then begin
    FPoseMemoFrame:=TFramesPerSecond.FrameId;
    for I:=0 to High(FPoseMemo)do
      if FPoseMemo[I].LastUsed+2<FPoseMemoFrame then FPoseMemo[I].Lease:=nil;
  end;
  for I:=0 to FCount-1 do Items[I].InstanceValues:=nil;
  FCount:=0;Rendered:=False;Submitted:=False;Rejected:=not FBindingsValid;
  FDescriptorBase:=-1;
end;
procedure TInstanceDrawBatch.ReleaseBindings;
var I:Integer;
begin
  ResetPass;
  FBindingOwner:=nil;Bindings:=nil;BindingKey:='';Key:='';
  DirectionalLights:=nil;
  FBindingDescriptors:=nil;FDescriptorBase:=-1;
  FTextureSources:=nil;FTextureValues:=nil;FMaterialSource:=nil;
  FBindingsValid:=False;FExpensiveDeformation:=False;
  FPoseMemo:=nil;FPoseKeys:=nil;FPoseLease:=nil;FCompletedLease:=nil;
  FPoseSource:=nil;FPoseMemoStride:=0;FPoseMemoFrame:=0;FPoseFused:=False;
  FPoseReady:=False;FPoseCapture:=False;FPoseStorePending:=False;
  for I:=0 to High(Items)do begin
    Items[I].Shape:=nil;Items[I].RenderOptions:=nil;Items[I].InstanceValues:=nil;
  end;
  { Keep only owned draw-row storage and its GL objects. No borrowed source
    node, cache, layout or packet survives into the next static pass. }
end;
function TInstanceDrawBatch.MemoIndex(const Index:Integer):Integer;
begin
  Result:=-1;if FPoseMemoStride<=0 then Exit;
  { This batch has one fixed parameter layout. Equal-sized actor slots never
    overlap, so floor(base/stride) is unique even with other layouts between
    them. Reused addresses still require the FULL publication/source key. }
  Result:=Trunc(FDraws[Index].X)div FPoseMemoStride;
  if(Result<0)or(Result>=8192)then Result:=-1;
end;
procedure TInstanceDrawBatch.RememberDeformation(Index,Base:Integer;const Lease:IInterface);
var Slot:Integer;
begin
  Slot:=MemoIndex(Index);if Slot<0 then Exit;
  if Slot>=Length(FPoseMemo)then SetLength(FPoseMemo,Min(8192,Max(Slot+1,Max(16,Length(FPoseMemo)*2))));
  FPoseMemo[Slot].Key:=FPoseKeys[Index];FPoseMemo[Slot].VertexBase:=Base;
  FPoseMemo[Slot].Lease:=Lease;FPoseMemo[Slot].LastUsed:=TFramesPerSecond.FrameId;
end;
procedure TInstanceDrawBatch.CopyItem(const Index:Integer;const Destination:TCollectedShape);
begin
  Destination.InstanceTemplate:=nil;Destination.Shape:=Items[Index].Shape;
  Destination.RenderOptions:=Items[Index].RenderOptions;
  Destination.SceneTransform:=Items[Index].SceneTransform;
  Destination.SceneTransformDynamic:=True;Destination.InstanceValues:=Items[Index].InstanceValues;
  Destination.DepthRange:=Items[Index].DepthRange;
  Destination.ShadowVolumesReceiver:=Items[Index].ShadowVolumesReceiver;
  Destination.ShadowCatcher:=Items[Index].ShadowCatcher;
end;
procedure TInstanceDrawBatch.Bind(const ProgramObject:TX3DShaderProgram;const TextureUnit:Integer);
{$ifndef OpenGLES}
var Limit,OldWrite:Integer;NewTexture:Cardinal;NewDrawTexture:Boolean;
begin
  if not ProgramObject.InstanceBatchProgram then
    raise EInstanceBatchUnsupported.Create('Renderer selected a non-instance shader');
  if FOwner.FMaxTextureUnits=0 then
    glGetIntegerv(GL_MAX_COMBINED_TEXTURE_IMAGE_UNITS,@FOwner.FMaxTextureUnits);
  if FOwner.FMaxDrawRows=0 then
    glGetIntegerv(GL_MAX_TEXTURE_BUFFER_SIZE,@FOwner.FMaxDrawRows);
  if TextureUnit+2+Ord(ProgramObject.CachedDeformation)>FOwner.FMaxTextureUnits then
    raise EInstanceBatchUnsupported.Create('Instance texture unit limit');
  if(FCount<=0)or(FCount>FOwner.FMaxDrawRows)then
    raise EInstanceBatchUnsupported.Create('Instance draw buffer limit');
  if not FOwner.FPrepared then begin
    try
      if FOwner.FUseParameterCompute then begin
        Limit:=(FOwner.FUsed+1023)div 1024;
        if(FOwner.FTexture=0)or(FOwner.FAtlasHeight<Limit)then begin
          { Preserve resident actor rows when draw scratch or the population
            grows. glCopyImageSubData is ordered before later image writes. }
          NewTexture:=0;Upload(NewTexture,FOwner.FData,FOwner.FUsed,True);
          if FOwner.FTexture<>0 then begin
            glMemoryBarrier(GL_TEXTURE_UPDATE_BARRIER_BIT);
            glCopyImageSubData(FOwner.FTexture,GL_TEXTURE_2D,0,0,0,0,
              NewTexture,GL_TEXTURE_2D,0,0,0,0,1024,FOwner.FAtlasHeight,1);
            glDeleteTextures(1,@FOwner.FTexture);
          end;
          FOwner.FTexture:=NewTexture;FOwner.FAtlasHeight:=Limit;
        end;
        FOwner.FParameterCompute.Execute(FOwner.FTexture,FOwner.FUsed);
      end else begin
        Upload(FOwner.FTexture,FOwner.FData,FOwner.FUsed);
        FOwner.FAtlasHeight:=(FOwner.FUsed+1023)div 1024;
      end;
      for Limit:=0 to High(FOwner.FProducers)do
        FOwner.FProducers[Limit].Producer.UpdateAtlas(FOwner.FTexture,
          FOwner.FProducers[Limit].Inputs,FOwner.FProducers[Limit].Bases);
      FOwner.FMatrixCompute.Execute(FOwner.FTexture,FOwner.FMatrixView,FOwner.FUsed);
      FOwner.FResident.Commit;
      FOwner.FPrepared:=True;
    except
      on E:Exception do begin
        FOwner.FResident.Invalidate;
        for Limit:=0 to FOwner.FRetainedCount-1 do
          if FOwner.FRetained[Limit].ParameterLayout<>nil then
            FOwner.FRetained[Limit].ParameterLayout.RejectGpu;
        raise EInstanceBatchUnsupported.Create('GPU pose: '+E.Message);
      end;
    end;
  end;
  { Draw rows are buffer texels, not images. No pixel-unpack/PBO state,
    padded 1024-texel rows or per-frame texture parameters are involved.
    Orphaning preserves earlier submitted passes and retained publications. }
  { Compare final rows, including the deformation address written by
    PlanDeformation. The atlas contents can change without changing these
    addresses. Reusing identical buffer contents needs no upload or fence. }
  if not UseCharacterDrawUploadCache or(FDrawBuffer=0)or
    (FUploadedDrawCount<>FCount)or(Length(FUploadedDraws)<FCount)or
    not CompareMem(@FUploadedDraws[0],@FDraws[0],SizeInt(FCount)*SizeOf(TVector4))then begin
    FUploadedDrawCount:=0;
    glGetIntegerv(GL_COPY_WRITE_BUFFER_BINDING,@OldWrite);
    try
      if FDrawBuffer=0 then glGenBuffers(1,@FDrawBuffer);
      glBindBuffer(GL_COPY_WRITE_BUFFER,FDrawBuffer);
      glBufferData(GL_COPY_WRITE_BUFFER,Int64(FCount)*SizeOf(TVector4),@FDraws[0],GL_STREAM_DRAW);
    finally glBindBuffer(GL_COPY_WRITE_BUFFER,OldWrite) end;
    if UseCharacterDrawUploadCache then begin
      if Length(FUploadedDraws)<FCount then SetLength(FUploadedDraws,Max(16,FCount));
      Move(FDraws[0],FUploadedDraws[0],SizeInt(FCount)*SizeOf(TVector4));
      FUploadedDrawCount:=FCount;
    end;
    Inc(CharacterDrawUploads);
  end else Inc(CharacterDrawUploadReuses);
  glGetIntegerv(GL_ACTIVE_TEXTURE,@FSavedActive);FUnit:=TextureUnit;
  glActiveTexture(GL_TEXTURE0+FUnit);glGetIntegerv(GL_TEXTURE_BINDING_2D,@FSavedData);
  glActiveTexture(GL_TEXTURE0+FUnit+1);glGetIntegerv(GL_TEXTURE_BINDING_BUFFER,@FSavedDraws);
  FBound:=True;
  try
    NewDrawTexture:=FTexture=0;
    if NewDrawTexture then glGenTextures(1,@FTexture);
    glBindTexture(GL_TEXTURE_BUFFER,FTexture);
    if NewDrawTexture then glTexBuffer(GL_TEXTURE_BUFFER,GL_RGBA32F,FDrawBuffer);
    glActiveTexture(GL_TEXTURE0+FUnit);glBindTexture(GL_TEXTURE_2D,FOwner.FTexture);
    ProgramObject.Uniform('castle_InstanceData').SetValue(FUnit);
    ProgramObject.Uniform('castle_InstanceDraws').SetValue(Integer(FUnit+1));
    if ProgramObject.CachedDeformation then begin
      { Active sampler types must use distinct units even on the direct path. }
      ProgramObject.Uniform('castle_InstancePose').SetValue(Integer(FUnit+2));
      if not ProgramObject.CachedDeformationReady then
        if FPoseReady then ProgramObject.SetUniform('castle_DeformationMode',2)
        else ProgramObject.SetUniform('castle_DeformationMode',0);
      if FPoseReady then begin
        InstanceDeformationPool.MarkShaderRead;
        glActiveTexture(GL_TEXTURE0+FUnit+2);
        glGetIntegerv(GL_TEXTURE_BINDING_BUFFER,@FSavedPose);FBoundPose:=True;
        glBindTexture(GL_TEXTURE_BUFFER,InstanceDeformationPool.Texture);
      end;
    end;
    glActiveTexture(FSavedActive);
  except Unbind;raise end;
end;
{$else}begin raise EInstanceBatchUnsupported.Create('Instance backend unavailable') end;{$endif}
procedure TInstanceDrawBatch.Unbind;
begin
  if FPoseStorePending then CompleteDeformation(False);
  FPoseLease:=nil;FPoseReady:=False;FPoseCapture:=False;FPoseFused:=False;
  {$ifndef OpenGLES}
  if not FBound then Exit;
  if FBoundPose then begin
    glActiveTexture(GL_TEXTURE0+FUnit+2);glBindTexture(GL_TEXTURE_BUFFER,FSavedPose);
    FBoundPose:=False;
  end;
  glActiveTexture(GL_TEXTURE0+FUnit);glBindTexture(GL_TEXTURE_2D,FSavedData);
  glActiveTexture(GL_TEXTURE0+FUnit+1);glBindTexture(GL_TEXTURE_BUFFER,FSavedDraws);
  glActiveTexture(FSavedActive);FBound:=False;
  {$endif}
end;

class function TInstanceDrawBatch.DeformationSupported:Boolean;
begin Result:=UseCharacterDeformationCache and InstanceDeformationPool.Available end;
procedure TInstanceDrawBatch.PlanDeformation(const CanCache:Boolean;
  VertexCount:Integer;SourceGeometryId,ProfileGeometryId:QWord;const Requested,NativePose:Boolean);
{$ifndef OpenGLES}
var Pool:TInstanceDeformationPool;I,Base,Slot:Integer;Ready:Boolean;
  DeformKey:String;Address:Pointer;
  SourceId,Revision:QWord;AllReady:Boolean;Started:TTimerResult;
  procedure Bytes(const Value;Size:Integer);
  var N:Integer;
  begin N:=Length(DeformKey);SetLength(DeformKey,N+Size);Move(Value,DeformKey[N+1],Size) end;
  procedure Effects(Nodes:TX3DNodeList);
  var E:TEffectNode;K,N,CodeLength:Integer;Enabled:Boolean;CodeKey:String;
  begin
    N:=0;if Nodes<>nil then N:=Nodes.Count;Bytes(N,SizeOf(N));
    for K:=0 to N-1 do begin
      Address:=Pointer(Nodes[K]);Bytes(Address,SizeOf(Address));
      if Nodes[K] is TEffectNode then begin
        E:=TEffectNode(Nodes[K]);Enabled:=E.Enabled;Bytes(Enabled,SizeOf(Enabled));
        CodeKey:=E.InternalSharedCodeKey;CodeLength:=Length(CodeKey);
        Bytes(CodeLength,SizeOf(CodeLength));if CodeLength<>0 then Bytes(CodeKey[1],CodeLength);
      end;
    end;
  end;
begin
  if ProfileSharedEffects then Started:=Timer;
  try
  FNativePose:=NativePose;
  FPoseLease:=nil;FPoseReady:=False;FPoseCapture:=False;FPoseFused:=False;FPoseVertexCount:=VertexCount;
  if not CanCache then Exit;
  if not UseCharacterDeformationCache or(VertexCount<=0)or(FCount<=0)then Exit;
  Pool:=InstanceDeformationPool;if not Pool.Available then Exit;
  Pool.BeginFrame;
  if not Requested and Pool.Empty and(Length(FPoseMemo)=0)then Exit;
  { The captured output is object-space P/N/T. Pass lighting, view matrices
    and depth range must not split shadow and colour entries. Source effects
    belong to the immutable asset; enabled state and shared code identity may
    change, so include those in the exact key once per batch. }
  DeformKey:='instance-pnt-v2-rgba';Address:=Pointer(Items[0].Shape);Bytes(Address,SizeOf(Address));
  Bytes(SourceGeometryId,SizeOf(SourceGeometryId));Bytes(ProfileGeometryId,SizeOf(ProfileGeometryId));
  Bytes(VertexCount,SizeOf(VertexCount));
  if Items[0].Shape.State.Appearance<>nil then
    Effects(Items[0].Shape.State.Appearance.FdEffects.InternalItems)else Effects(nil);
  Effects(Items[0].Shape.State.Effects);
  SourceId:=Pool.Source(DeformKey,FPoseSource);
  FPoseMemoStride:=0;
  if(FBindingOwner<>nil)and(FBindingOwner.ParameterLayout<>nil)then
    FPoseMemoStride:=FBindingOwner.ParameterLayout.Stride;
  AllReady:=True;SetLength(FPoseKeys,FCount);
  for I:=0 to FCount-1 do begin
    Revision:=Items[I].InstanceValues.UniformRevision;if Revision=0 then Exit;
    FPoseKeys[I].SourceId:=SourceId;FPoseKeys[I].Revision:=Revision;
    Slot:=MemoIndex(I);Ready:=False;
    if(Slot>=0)and(Slot<Length(FPoseMemo))and(FPoseMemo[Slot].Lease<>nil)and
      (FPoseMemo[Slot].Key.SourceId=SourceId)and(FPoseMemo[Slot].Key.Revision=Revision)then begin
      Base:=FPoseMemo[Slot].VertexBase;Ready:=True;
      FPoseMemo[Slot].LastUsed:=TFramesPerSecond.FrameId;
    end else if Revision<=FPoseSource.MaxStoredRevision then Ready:=Pool.Find(FPoseKeys[I],Base);
    if Ready then FDraws[I].Z:=Base else AllReady:=False;
  end;
  if AllReady then begin FPoseReady:=True;Exit end;
  if not Requested or(VertexCount>High(Integer)div FCount)then Exit;
  if not Pool.Allocate(VertexCount*FCount,FPoseFirst,FPoseLease)then Exit;
  { Native readers also consume unreferenced vertices. Transform feedback
    produces a dense range, including vertices omitted by an indexed draw. }
  if not FNativePose then FPoseFused:=Pool.PlanStorage(FPoseFirst,VertexCount*FCount,
    FPoseStorageBase,FPoseStorageCount,FPoseToken);
  for I:=0 to FCount-1 do FDraws[I].Z:=FPoseFirst+I*VertexCount;
  FPoseCapture:=True;
  finally
    if ProfileSharedEffects then InstanceDeformationPlanSeconds:=
      InstanceDeformationPlanSeconds+TimerSeconds(Timer,Started);
  end;
end;
{$else}begin end;{$endif}

procedure TInstanceDrawBatch.PrepareDeformation(const ProgramObject:TX3DShaderProgram);
{$ifndef OpenGLES}
var Pool:TInstanceDeformationPool;I,Base:Integer;WasDiscard,CaptureValid:Boolean;
  OldFeedback,OldGeneric,Active:Integer;Feedback:Cardinal;
  OldStart,OldSize:Int64;Started,StageStarted:TTimerResult;
begin
  if ProfileSharedEffects then Started:=Timer;
  try
  if FNativePose and (not ProgramObject.CachedDeformation or not(FPoseReady or FPoseCapture)) then
    raise ENativePoseUnavailable.Create('Native pose range unavailable');
  if not ProgramObject.CachedDeformation then Exit;
  if FPoseReady then begin
    Inc(CharacterDeformationReuses,FCount);Exit;
  end;
  if not ProgramObject.CachedDeformationReady then
    ProgramObject.SetUniform('castle_DeformationMode',0);
  if not(FPoseReady or FPoseCapture)then Exit;
  Pool:=InstanceDeformationPool;
  if FPoseCapture then begin
    if ProfileSharedEffects then StageStarted:=Timer;
    if ProgramObject.CachedDeformationFused then begin
      if not FPoseFused then Exit;
      Pool.BeforeShaderWrite;
      FOwner.BindDeformationStorage(FPoseStorageBase,FPoseStorageCount);
      ProgramObject.SetUniform('castle_PoseWriteBase',FPoseStorageBase);
      ProgramObject.SetUniform('castle_PoseCaptureToken',FPoseToken);
      ProgramObject.SetUniform('castle_DeformationMode',3);
      FPoseStorePending:=True;
      if ProfileSharedEffects then InstanceDeformationCaptureSeconds:=
        InstanceDeformationCaptureSeconds+TimerSeconds(Timer,StageStarted);
      Exit;
    end;
    FOwner.EndDeformationRun(True);
    Pool.MakeVisible;
    glGetIntegerv(GL_TRANSFORM_FEEDBACK_ACTIVE,@Active);if Active<>0 then begin
      if FNativePose then raise ENativePoseUnavailable.Create('Native pose feedback is busy');
      Exit;
    end;
    Feedback:=Pool.FeedbackObject;
    if Feedback<>0 then glGetIntegerv(GL_TRANSFORM_FEEDBACK_BINDING,@OldFeedback)
    else begin
      glGetIntegeri_v(GL_TRANSFORM_FEEDBACK_BUFFER_BINDING,0,@OldFeedback);
      glGetInteger64i_v(GL_TRANSFORM_FEEDBACK_BUFFER_START,0,@OldStart);
      glGetInteger64i_v(GL_TRANSFORM_FEEDBACK_BUFFER_SIZE,0,@OldSize);
    end;
    glGetIntegerv(GL_TRANSFORM_FEEDBACK_BUFFER_BINDING,@OldGeneric);
    WasDiscard:=glIsEnabled(GL_RASTERIZER_DISCARD)<>GL_FALSE;
    if glGetError()<>GL_NO_ERROR then begin
      if FNativePose then raise ENativePoseUnavailable.Create('Native pose feedback unavailable');
      Exit;
    end;
    CaptureValid:=False;
    try
      if Feedback<>0 then glBindTransformFeedback(GL_TRANSFORM_FEEDBACK,Feedback);
      glBindBufferRange(GL_TRANSFORM_FEEDBACK_BUFFER,0,Pool.Buffer,
        Int64(FPoseFirst)*InstanceDeformationVertexBytes,
        Int64(FPoseVertexCount)*FCount*InstanceDeformationVertexBytes);
      ProgramObject.SetUniform('castle_DeformationMode',1);
      glEnable(GL_RASTERIZER_DISCARD);
      glBeginTransformFeedback(GL_POINTS);
      try glDrawArraysInstanced(GL_POINTS,0,FPoseVertexCount,FCount)
      finally glEndTransformFeedback end;
      { TF output is coherent with subsequent draws in the same context.
        Memory barriers are for incoherent image/SSBO stores, not these TF
        buffers (ARB_transform_feedback2, 2.Y.3). Parameter compute owns its
        separate image barriers before entering this renderer. }
      CaptureValid:=glGetError()=GL_NO_ERROR;
    finally
      ProgramObject.SetUniform('castle_DeformationMode',0);
      if not WasDiscard then glDisable(GL_RASTERIZER_DISCARD);
      if Feedback<>0 then glBindTransformFeedback(GL_TRANSFORM_FEEDBACK,OldFeedback)
      else if(OldFeedback<>0)and(OldSize>0)then
        glBindBufferRange(GL_TRANSFORM_FEEDBACK_BUFFER,0,OldFeedback,OldStart,OldSize)
      else glBindBufferBase(GL_TRANSFORM_FEEDBACK_BUFFER,0,OldFeedback);
      glBindBuffer(GL_TRANSFORM_FEEDBACK_BUFFER,OldGeneric);
    end;
    if not CaptureValid then begin
      if FNativePose then raise ENativePoseUnavailable.Create('Native pose feedback failed');
      Exit;
    end;
    if ProfileSharedEffects then begin
      InstanceDeformationCaptureSeconds:=InstanceDeformationCaptureSeconds+TimerSeconds(Timer,StageStarted);
      StageStarted:=Timer;
    end;
    for I:=0 to FCount-1 do begin
      Base:=FPoseFirst+I*FPoseVertexCount;
      Pool.Store(FPoseKeys[I],Base,FPoseLease,FPoseSource);
      RememberDeformation(I,Base,FPoseLease);
    end;
    if ProfileSharedEffects then
      InstanceDeformationStoreSeconds:=InstanceDeformationStoreSeconds+TimerSeconds(Timer,StageStarted);
    Inc(CharacterDeformationCaptures);Inc(CharacterDeformationVertices,QWord(FPoseVertexCount)*QWord(FCount));
  end;
  { Per-pass subset/order may differ from the capture batch. Each draw row
    carries its own object-space vertex base. Geometry/materials stay shared. }
  Pool.MarkShaderRead;
  glActiveTexture(GL_TEXTURE0+FUnit+2);
  glGetIntegerv(GL_TEXTURE_BINDING_BUFFER,@FSavedPose);FBoundPose:=True;
  glBindTexture(GL_TEXTURE_BUFFER,Pool.Texture);
  if not ProgramObject.CachedDeformationReady then
    ProgramObject.SetUniform('castle_DeformationMode',2);
  glActiveTexture(FSavedActive);
  finally
    if ProfileSharedEffects then InstanceDeformationSubmitSeconds:=
      InstanceDeformationSubmitSeconds+TimerSeconds(Timer,Started);
  end;
end;
{$else}begin end;{$endif}

procedure TInstanceDrawBatch.CompleteDeformation(const Success:Boolean);
{$ifndef OpenGLES}
var Pool:TInstanceDeformationPool;Started:TTimerResult;I,Base:Integer;Lease:IInterface;
begin
  if FNativePose and Success then begin
    Pool:=InstanceDeformationPool;
    for I:=0 to FCount-1 do
      if Pool.Borrow(FPoseKeys[I],Base,Lease) then
        Items[I].Shape.PublishInstancePose(Items[I].InstanceValues,Base,Lease);
  end;
  if not FPoseStorePending then Exit;
  if ProfileSharedEffects then Started:=Timer;
  try
    FPoseStorePending:=False;Pool:=InstanceDeformationPool;
    Pool.MarkShaderWrite(FPoseLease);
    { Every instanced draw submits its complete index/Counts stream. Partial
      spatial ranges are restricted to the non-instance renderer. On any
      interruption no incomplete publication is admitted to the cache. }
    if not Success then begin FOwner.EndDeformationRun(False);Exit end;
    FCompletedLease:=FPoseLease;FOwner.QueueDeformation(Self);
  finally
    if ProfileSharedEffects then InstanceDeformationCompleteSeconds:=
      InstanceDeformationCompleteSeconds+TimerSeconds(Timer,Started);
  end;
end;
{$else}begin end;{$endif}

procedure TInstanceBatches.BindDeformationStorage(Base,Count:Integer);
begin
  {$ifndef OpenGLES}
  if not FStorageBound then begin
    glGetIntegeri_v(GL_SHADER_STORAGE_BUFFER_BINDING,0,@FSavedStorage);
    glGetInteger64i_v(GL_SHADER_STORAGE_BUFFER_START,0,@FSavedStorageStart);
    glGetInteger64i_v(GL_SHADER_STORAGE_BUFFER_SIZE,0,@FSavedStorageSize);
    glGetIntegerv(GL_SHADER_STORAGE_BUFFER_BINDING,@FSavedStorageGeneric);
    FStorageErrorSerial:=InstanceDeformationPool.ErrorSerial;
    FStorageBound:=True;
  end;
  { Allocation, alignment and block-size limits were checked before drawing.
    Check errors once when closing this run, before publishing any entry. }
  glBindBufferRange(GL_SHADER_STORAGE_BUFFER,0,InstanceDeformationPool.Buffer,
    Int64(Base)*InstanceDeformationVertexBytes,Int64(Count)*InstanceDeformationVertexBytes);
  {$endif}
end;
procedure TInstanceBatches.QueueDeformation(B:TInstanceDrawBatch);
begin
  if FCompletedCount=Length(FCompleted)then
    SetLength(FCompleted,Max(16,FCompletedCount*2));
  FCompleted[FCompletedCount]:=B;Inc(FCompletedCount);
end;
procedure TInstanceBatches.EndDeformationRun(const Success:Boolean);
{$ifndef OpenGLES}
var I,J:Integer;B:TInstanceDrawBatch;Pool:TInstanceDeformationPool;
  Valid:Boolean;Started,StoreStarted:TTimerResult;
begin
  if not FStorageBound and(FCompletedCount=0)then Exit;
  if ProfileSharedEffects then Started:=Timer;
  try
    Pool:=InstanceDeformationPool;
    Valid:=Success and(FStorageErrorSerial=Pool.ErrorSerial)and(glGetError()=GL_NO_ERROR);
    if Valid then begin
      if ProfileSharedEffects then StoreStarted:=Timer;
      for I:=0 to FCompletedCount-1 do begin
        B:=FCompleted[I];
        for J:=0 to B.FCount-1 do begin
          Pool.Store(B.FPoseKeys[J],B.FPoseFirst+J*B.FPoseVertexCount,B.FCompletedLease,B.FPoseSource);
          B.RememberDeformation(J,B.FPoseFirst+J*B.FPoseVertexCount,B.FCompletedLease);
        end;
        Inc(CharacterDeformationCaptures);Inc(CharacterDeformationFusedCaptures);
        Inc(CharacterDeformationVertices,QWord(B.FPoseVertexCount)*QWord(B.FCount));
      end;
      if ProfileSharedEffects then InstanceDeformationStoreSeconds:=
        InstanceDeformationStoreSeconds+TimerSeconds(Timer,StoreStarted);
    end;
  finally
    for I:=0 to FCompletedCount-1 do begin
      FCompleted[I].FCompletedLease:=nil;FCompleted[I]:=nil;
    end;
    FCompletedCount:=0;
    if FStorageBound then begin
      if(FSavedStorage<>0)and(FSavedStorageSize>0)then
        glBindBufferRange(GL_SHADER_STORAGE_BUFFER,0,FSavedStorage,FSavedStorageStart,FSavedStorageSize)
      else glBindBufferBase(GL_SHADER_STORAGE_BUFFER,0,FSavedStorage);
      glBindBuffer(GL_SHADER_STORAGE_BUFFER,FSavedStorageGeneric);FStorageBound:=False;
    end;
    if ProfileSharedEffects then InstanceDeformationCompleteSeconds:=
      InstanceDeformationCompleteSeconds+TimerSeconds(Timer,Started);
  end;
end;
{$else}begin end;{$endif}

constructor TInstanceBatches.Create;
begin
  inherited;
  { Diagnostic comparison only; never change clocks while entries are alive. }
  FFrameCacheAge:=GetEnvironmentVariable('REZVIVO_INSTANCE_FRAME_CACHE')<>'0';
  FUseBindingMemos:=GetEnvironmentVariable('REZVIVO_INSTANCE_BINDING_MEMO')<>'0';
  FGroups:={$ifdef FPC}specialize{$endif} TObjectList<TInstanceDrawBatch>.Create(True);
  FFreeGroups:={$ifdef FPC}specialize{$endif} TObjectList<TInstanceDrawBatch>.Create(True);
  FKeys:={$ifdef FPC}specialize{$endif} TDictionary<String,TInstanceDrawBatch>.Create;
  FPlans:={$ifdef FPC}specialize{$endif} TObjectDictionary<String,TInstancePreparedPlan>.Create([doOwnsValues]);
  FBindingMemos:={$ifdef FPC}specialize{$endif} TObjectDictionary<String,TInstanceBindingMemo>.Create([doOwnsValues]);
  FEnvironments:={$ifdef FPC}specialize{$endif} TDictionary<String,String>.Create;
  FCollected:={$ifdef FPC}specialize{$endif} TDictionary<TCollectedShape,TInstanceDrawBatch>.Create;
  FShapeUses:={$ifdef FPC}specialize{$endif} TDictionary<TGLShape,Integer>.Create;
  FPackets:={$ifdef FPC}specialize{$endif} TDictionary<Pointer,Integer>.Create;
  FMaterialReads:={$ifdef FPC}specialize{$endif} TDictionary<TObject,TInstanceMaterialRows>.Create;
  FRenderShapes:=TCollectedShapeList.Create(False);
  FRenderPool:=TCollectedShapeList.Create(True);
  FMatrixCompute:=TInstanceMatrixCompute.Create;
  FParameterCompute:=TInstanceParameterCompute.Create;
  FResident:=TInstanceResidentParameters.Create;
  FTextureUsage:=TInstanceTextureUsageCache.Create;
end;
destructor TInstanceBatches.Destroy;
begin
  GLContextClose;FPlans.Free;FBindingMemos.Free;FEnvironments.Free;FGroups.Free;FFreeGroups.Free;FKeys.Free;FCollected.Free;FPackets.Free;FMaterialReads.Free;
  FShapeUses.Free;
  FRenderShapes.Free;FRenderPool.Free;FMatrixCompute.Free;FParameterCompute.Free;FResident.Free;
  FTextureUsage.Free;inherited;
end;
procedure TInstanceBatches.Clear;
var I:Integer;
begin
  EndDeformationRun(False);
  for I:=0 to FRetainedCount-1 do FRetained[I]:=nil;
  FRetainedCount:=0;FUsed:=0;FPrepared:=False;
  FPackets.Clear;FCollected.Clear;
  FEnvironments.Clear;
  FMaterialReads.Clear;
  FRenderShapes.ClearKeepCapacity;
  for I:=0 to FRenderPoolUsed-1 do begin
    FRenderPool[I].InstanceValues:=nil;FRenderPool[I].InstanceTemplate:=nil;
    FRenderPool[I].Shape:=nil;FRenderPool[I].RenderOptions:=nil;
  end;
  FRenderPoolUsed:=0;
  FProducers:=nil;
  if FMatrixCompute<>nil then FMatrixCompute.Clear;
  if FParameterCompute<>nil then FParameterCompute.Clear;
  { Binding analysis belongs to the sealed asset, not to each animation frame.
    Each cached group retains its owning packet, keeping source/layout pointers
    alive. Collected shapes and per-pass draw state are never retained. }
  for I:=0 to FGroups.Count-1 do FGroups[I].ResetPass;
end;
function TInstanceBatches.AcquireRenderShape(const Source:TCollectedShape):TCollectedShape;
begin
  if FRenderPoolUsed=FRenderPool.Count then FRenderPool.Add(TCollectedShape.Create);
  Result:=FRenderPool[FRenderPoolUsed];Inc(FRenderPoolUsed);
  Result.Assign(Source);Result.InstanceTemplate:=nil;
end;
function TInstanceBatches.AcquireDrawBatch:TInstanceDrawBatch;
begin
  if FFreeGroups.Count>0 then
    Result:=FFreeGroups.Extract(FFreeGroups[FFreeGroups.Count-1])
  else Result:=TInstanceDrawBatch.Create;
  Result.FOwner:=Self;
end;
procedure TInstanceBatches.ExpandOrdinary(const Shapes:TCollectedShapeList);
var C,D:TCollectedShape;I:Integer;Started:TTimerResult;
begin
  if ProfileSharedEffects then begin Started:=Timer;Inc(InstanceExpandCalls) end;
  try
  Clear;
  for C in Shapes do
    if C.InstanceTemplate=nil then FRenderShapes.Add(C)
    else for I:=0 to C.InstanceTemplate.Count-1 do begin
      D:=AcquireRenderShape(C);D.Shape:=C.InstanceTemplate[I];FRenderShapes.Add(D);
    end;
  finally
    if ProfileSharedEffects then InstanceExpandSeconds:=
      InstanceExpandSeconds+TimerSeconds(Timer,Started);
  end;
end;
procedure TInstanceBatches.GLContextClose;
begin
  Clear;
  if FMatrixCompute<>nil then FMatrixCompute.GLContextClose;
  if FParameterCompute<>nil then FParameterCompute.GLContextClose;
  if FResident<>nil then FResident.Clear;
  if FTextureUsage<>nil then FTextureUsage.Clear;
  FPlans.Clear;
  FBindingMemos.Clear;
  FKeys.Clear;FGroups.Clear;
  FRigidColorGroupCount:=0;
  FFreeGroups.Clear;
  {$ifndef OpenGLES}if FTexture<>0 then glDeleteTextures(1,@FTexture);{$endif}
  FTexture:=0;FAtlasHeight:=0;FMaxTextureUnits:=0;FMaxDrawRows:=0;
  FHasMaintenanceFrame:=False;
end;
procedure TInstanceBatches.ForgetPassBindings;
var B:TInstanceDrawBatch;
begin
  Clear;
  FPlans.Clear;
  FBindingMemos.Clear;
  FResident.Clear;
  FTextureUsage.Clear;
  FKeys.Clear;
  while FGroups.Count>0 do begin
    B:=FGroups.Extract(FGroups[FGroups.Count-1]);
    B.ReleaseBindings;FFreeGroups.Add(B);
  end;
end;
procedure TInstanceBatches.MaintainFrame(const AdvancePass:Boolean);
var Keys:array of String;I:Integer;Started:TTimerResult;
  PlanPair:{$ifdef FPC}specialize{$endif} TPair<String,TInstancePreparedPlan>;
  MemoPair:{$ifdef FPC}specialize{$endif} TPair<String,TInstanceBindingMemo>;
begin
  if FFrameCacheAge then FCacheFrame:=TFramesPerSecond.FrameId
  else begin
    { Diagnostic legacy clock ages once per Build/empty pass, not again at
      the common renderer entry. Production always uses actual frame IDs. }
    if not AdvancePass then Exit;
    Inc(FCacheFrame);
  end;
  if FHasMaintenanceFrame and(FLastMaintenanceFrame=FCacheFrame)then Exit;
  FLastMaintenanceFrame:=FCacheFrame;FHasMaintenanceFrame:=True;
  if ProfileSharedEffects then Started:=Timer;
  Keys:=nil;
  for PlanPair in FPlans do if PlanPair.Value.LastUsed+2<FCacheFrame then begin
    I:=Length(Keys);SetLength(Keys,I+1);Keys[I]:=PlanPair.Key;
  end;
  for I:=0 to High(Keys)do begin FPlans.Remove(Keys[I]);Inc(InstancePlanEvictions) end;
  Keys:=nil;
  for MemoPair in FBindingMemos do if MemoPair.Value.LastUsed+2<FCacheFrame then begin
    I:=Length(Keys);SetLength(Keys,I+1);Keys[I]:=MemoPair.Key;
  end;
  for I:=0 to High(Keys)do FBindingMemos.Remove(Keys[I]);
  for I:=FGroups.Count-1 downto 0 do
    if FGroups[I].FLastUsed+2<FCacheFrame then begin
      FKeys.Remove(FGroups[I].Key);FGroups.Delete(I);Inc(InstanceGroupEvictions);
    end;
  if FGroups.Count=0 then begin FResident.Clear;FTextureUsage.Clear end;
  if ProfileSharedEffects then InstanceBuildPruneSeconds:=
    InstanceBuildPruneSeconds+TimerSeconds(Timer,Started);
end;
class function TInstanceBatches.Supported:Boolean;
begin
  Result:=False;
  {$ifndef OpenGLES}
  Result:=UseCharacterInstancing and(GLVersion<>nil)and GLVersion.AtLeast(3,1)and
    (GLFeatures<>nil)and not GLFeatures.EnableFixedFunction and
    Assigned(glDrawElementsInstanced)and Assigned(glDrawArraysInstanced)and Assigned(glTexBuffer);
  {$endif}
end;
function TInstanceBatches.Append(const Values:PVector4;const Count:Integer):Integer;
var Need:Integer;
begin
  Result:=FUsed;Need:=FUsed+Count;
  if (Count<0)or(Need<FUsed)or(Need>16777216)then
    raise EInstanceBatchUnsupported.Create('Instance texture address limit');
  if FUseParameterCompute then begin
    if Values<>nil then FParameterCompute.CopyCpu(Values,Count,FUsed);
    FUsed:=Need;Exit;
  end;
  if Need>Length(FData)then SetLength(FData,
    ((Max(Need,Length(FData)*2)+1023)div 1024)*1024);
  if (Values<>nil)and(Count>0)then Move(Values^,FData[FUsed],Count*SizeOf(TVector4));
  FUsed:=Need;
end;

function SceneLightActive(C:TCollectedShape;const Light:TLightInstance;
  DisableShadowVolumes:Boolean):Boolean;forward;

function TInstanceBatches.BuildBindings(B:TInstanceDrawBatch;C:TCollectedShape;
  const L:TInstanceParameterLayout):Boolean;
  function NearestUv(Texture:TPixelTextureNode;out RepeatS,RepeatT:Boolean):Boolean;
  var Properties:TTexturePropertiesNode;MinFilter:TAutoMinificationFilter;
    MagFilter:TAutoMagnificationFilter;
  begin
    Properties:=Texture.TextureProperties;RepeatS:=Texture.RepeatS;RepeatT:=Texture.RepeatT;
    if Properties<>nil then begin
      MinFilter:=Properties.MinificationFilter;MagFilter:=Properties.MagnificationFilter;
      { These helpers intentionally support only clamp/repeat, no border,
        mirrored wrap, anisotropy, mip derivatives or GUI-specific policies. }
      if Properties.GuiTexture or(Properties.AnisotropicDegree>1)then Exit(False);
      case Properties.BoundaryModeS of
        bmRepeat:RepeatS:=True;
        bmClamp,bmClampToEdge,bmClampToBoundaryUnsupported:RepeatS:=False;
        else Exit(False);
      end;
      case Properties.BoundaryModeT of
        bmRepeat:RepeatT:=True;
        bmClamp,bmClampToEdge,bmClampToBoundaryUnsupported:RepeatT:=False;
        else Exit(False);
      end;
    end else begin MinFilter:=minDefault;MagFilter:=magDefault end;
    if MinFilter=minDefault then MinFilter:=C.RenderOptions.MinificationFilter;
    if MinFilter=minDefault then MinFilter:=TCastleRenderOptions.DefaultMinificationFilter;
    if MinFilter=minFastest then MinFilter:=minNearest;
    if MagFilter=magDefault then MagFilter:=C.RenderOptions.MagnificationFilter;
    if MagFilter=magDefault then MagFilter:=TCastleRenderOptions.DefaultMagnificationFilter;
    if MagFilter=magFastest then MagFilter:=magNearest;
    Result:=(MinFilter=minNearest)and(MagFilter=magNearest);
  end;
  function Add(Source:TObject;const Name:String;UsesUv:Boolean):Boolean;
  var I,N:Integer;E:TInstanceParameterEntry;
  begin
    I:=L.Find(Source);if I<0 then Exit(False);E:=L.Entries[I];
    if UsesUv then begin
      if not(Source is TPixelTextureNode)then Exit(False);
      if not NearestUv(TPixelTextureNode(Source),E.RepeatS,E.RepeatT)then Exit(False);
    end;
    for N:=0 to High(B.Bindings)do if B.Bindings[N].Name=Name then
      Exit((B.Bindings[N].Entry.Source=Source)and
        (B.Bindings[N].Entry.RepeatS=E.RepeatS)and(B.Bindings[N].Entry.RepeatT=E.RepeatT));
    N:=Length(B.Bindings);SetLength(B.Bindings,N+1);
    B.Bindings[N].Name:=Name;B.Bindings[N].Entry:=E;
    Result:=True;
  end;
  procedure TextureResource(Node:TX3DNode);
  var J:Integer;
  begin
    if Node=nil then Exit;
    J:=Length(B.FTextureSources);SetLength(B.FTextureSources,J+1);SetLength(B.FTextureValues,J+1);
    B.FTextureSources[J]:=Node;B.FTextureValues[J]:=ResolveInstanceValue(C.InstanceValues,Node);
  end;
  function Effect(Node:TX3DNode):Boolean;
  var E:TEffectNode;F:TX3DField;N:TX3DNode;I,J,K:Integer;UsesUv,PartUv:Boolean;
  begin
    Result:=True;if not(Node is TEffectNode)then Exit;
    E:=TEffectNode(Node);if not E.Enabled then Exit;
    if(E.X3DName='RiderCpuPoseCorrectives')or(E.X3DName='RiderProceduralFabric')or
      (E.X3DName='AvatarFreeCloth')or(E.X3DName='AvatarSolvedCloth')or(E.X3DName='AvatarGarmentDrape')or
      ((E.X3DName='AvatarDenim')and E.InternalCacheVertexAnimation)then
      B.FExpensiveDeformation:=True;
    if E.InterfaceDeclarations=nil then Exit;
    for I:=0 to E.InterfaceDeclarations.Count-1 do begin
      F:=E.InterfaceDeclarations[I].Field;
      if (F=nil) or F.InternalRenderPassUniform then Continue;
      if F is TSFNode then begin
        N:=TSFNode(F).Value;
        if(N is TPixelTextureNode)and(TPixelTextureNode(N).FdImage.Value is TRGBAlphaFloatImage)then begin
          UsesUv:=False;
          for K:=0 to E.FdParts.Count-1 do if E.FdParts[K] is TEffectPartNode then begin
            if not FTextureUsage.Check(E.FdParts[K],TEffectPartNode(E.FdParts[K]).Contents,
              F.X3DName,PartUv)then Exit(False);
            UsesUv:=UsesUv or PartUv;
          end;
          if not Add(N,F.X3DName,UsesUv)then Exit(False);
        end else TextureResource(N);
      end else if not Add(F,F.X3DName,False)then Exit(False);
    end;
  end;
var I:Integer;Skin:TSkinNode;Light:TLightInstance;Env:TEnvironmentLightNode;
  Started:TTimerResult;
begin
  Result:=False;
  if ProfileSharedEffects then begin Started:=Timer;Inc(InstanceBindingBuildCalls) end;
  try
  B.FExpensiveDeformation:=False;
  B.BindingKey:='';
  if C.Shape.State.Appearance<>nil then
    for I:=0 to C.Shape.State.Appearance.FdEffects.Count-1 do
      if not Effect(C.Shape.State.Appearance.FdEffects[I])then Exit(False);
  if C.Shape.State.Effects<>nil then for I:=0 to C.Shape.State.Effects.Count-1 do
    if not Effect(C.Shape.State.Effects[I])then Exit(False);
  if C.Shape.State.Lights<>nil then for Light in C.Shape.State.Lights do
    if SceneLightActive(C,Light,FDisableShadowVolumeCastingLights)then begin
      for I:=0 to Light.Node.FdEffects.Count-1 do
        if not Effect(Light.Node.FdEffects[I])then Exit(False);
      if Light.Node is TEnvironmentLightNode then begin
        Env:=TEnvironmentLightNode(Light.Node);
        TextureResource(Env.FdDiffuseTexture.Value);
        TextureResource(Env.FdSpecularTexture.Value);
      end;
    end;
  Skin:=C.Shape.State.Skin;
  if Skin<>nil then begin
    if Skin.InternalJointTexture<>nil then begin
      if not Add(Skin.InternalJointTexture,'castle_JointTexture',False)then Exit(False);
    end;
    if Skin.InternalJointMatrix<>nil then
      if not Add(Skin.InternalJointMatrix,'castle_JointMatrix',False)then Exit(False);
  end;
  CanonicalizeInstanceBindings(B.Bindings);
  B.BindingKey:=InstanceBindingSchemaKey(B.Bindings);
  Result:=True;
  finally
    if ProfileSharedEffects then begin
      InstanceBindingBuildSeconds:=InstanceBindingBuildSeconds+TimerSeconds(Timer,Started);
      if not Result then begin
        Inc(InstanceBindingRejectedCalls);
        InstanceBindingRejectedSeconds:=InstanceBindingRejectedSeconds+TimerSeconds(Timer,Started);
      end;
    end;
  end;
end;

{ Bindings describe the source interface, not a particular draw's pose or
  numerical lighting. Keep the draw GroupKey exact and independent of this
  memo. Only sealed packets provide a resource lifetime/revision contract. }
function InstanceBindingMemoKey(C:TCollectedShape;L:TInstanceParameterLayout;
  DisableShadowVolumes:Boolean;out Key:String;out Identity:IInterface;
  out SafeNegative:Boolean):Boolean;
var R:ICastleInstanceResidentIdentity;Scene:TCastleScene;
  Revision:QWord;Used:Integer;Light:TLightInstance;Skin:TSkinNode;
  Env:TEnvironmentLightNode;
  procedure Bytes(const Value;Count:Integer);
  begin
    if Used+Count>Length(Key)then SetLength(Key,Max(Used+Count,Length(Key)*2));
    Move(Value,Key[Used+1],Count);Inc(Used,Count);
  end;
  procedure Address(Value:Pointer);
  begin Bytes(Value,SizeOf(Value)) end;
  procedure Number(Value:Integer);
  begin Bytes(Value,SizeOf(Value)) end;
  procedure Text(const Value:String);
  begin Number(Length(Value));if Value<>'' then Bytes(Value[1],Length(Value))end;
  function NodeStamp(Node:TX3DNode):Boolean;
  var OtherScene:TCastleScene;Stamp:QWord;
  begin
    Address(Pointer(Node));Result:=True;
    if Node<>nil then Number(Ord(Node.Scene<>nil));
    if Node is TEffectPartNode then begin
      Stamp:=TEffectPartNode(Node).InternalCodeRevision;Bytes(Stamp,SizeOf(Stamp));
    end;
    if(Node<>nil)and(Node.Scene=nil)and
      not((Node is TEffectNode)or(Node is TEffectPartNode)or(Node is TPixelTextureNode)or
        (Node is TTexturePropertiesNode)or(Node is TSkinNode))then SafeNegative:=False;
    if(Node<>nil)and(Node.Scene<>nil)and(Node.Scene<>Scene)then begin
      if not(Node.Scene is TCastleScene)then Exit(False);
      OtherScene:=TCastleScene(Node.Scene);Address(Pointer(OtherScene));
      Stamp:=OtherScene.InternalResourceRevision;Bytes(Stamp,SizeOf(Stamp));
    end else Address(nil);
  end;
  function Effects(Nodes:TX3DNodeList):Boolean;
  var J,K:Integer;Node,N:TX3DNode;E:TEffectNode;Field:TX3DField;
    Tex:TPixelTextureNode;Props:TTexturePropertiesNode;Anisotropy:Single;
  begin
    Result:=True;
    if Nodes=nil then begin Number(0);Exit end;
    Number(Nodes.Count);
    for J:=0 to Nodes.Count-1 do begin
      Node:=Nodes[J];if not NodeStamp(Node)then Exit(False);
      if not(Node is TEffectNode)then Continue;
      E:=TEffectNode(Node);Number(Ord(E.Enabled));
      Text(E.X3DName);
      Number(Ord(E.InternalCacheVertexAnimation));
      if not E.Enabled then Continue;
      Number(E.FdParts.Count);
      for K:=0 to E.FdParts.Count-1 do
        if not NodeStamp(E.FdParts[K])then Exit(False);
      { Imported effect parts/textures may belong to another scene. Track
        its revision too, rather than assuming the shape's stamp covers it. }
      if E.InterfaceDeclarations<>nil then begin
        Number(E.InterfaceDeclarations.Count);
        for K:=0 to E.InterfaceDeclarations.Count-1 do begin
          Field:=E.InterfaceDeclarations[K].Field;
          Address(Pointer(Field));if Field<>nil then Text(Field.X3DName);
          if not(Field is TSFNode)then Continue;
          N:=TSFNode(Field).Value;if not NodeStamp(N)then Exit(False);
          if N is TPixelTextureNode then begin
            Tex:=TPixelTextureNode(N);Props:=Tex.TextureProperties;
            if not NodeStamp(Props)then Exit(False);
            Number(Ord(Tex.FdImage.Value is TRGBAlphaFloatImage));
            Number(Ord(Tex.RepeatS));Number(Ord(Tex.RepeatT));
            if Props<>nil then begin
              Number(Ord(Props.GuiTexture));Anisotropy:=Props.AnisotropicDegree;Bytes(Anisotropy,SizeOf(Anisotropy));
              Number(Ord(Props.BoundaryModeS));Number(Ord(Props.BoundaryModeT));
              Number(Ord(Props.MinificationFilter));Number(Ord(Props.MagnificationFilter));
            end;
          end;
        end;
      end else Number(0);
    end;
  end;
begin
  Result:=False;Identity:=nil;Key:='';SafeNegative:=True;
  if not(C.Shape.ParentScene is TCastleScene)or
    not Supports(C.InstanceValues,ICastleInstanceResidentIdentity,R)then Exit;
  Revision:=R.ResourceRevision;if Revision=0 then Exit;
  Identity:=R.ResidentIdentity;if Identity=nil then Exit;
  Scene:=TCastleScene(C.Shape.ParentScene);
  SetLength(Key,512);Used:=0;
  Address(Pointer(Identity));Bytes(Revision,SizeOf(Revision));
  Address(Pointer(C.Shape));Address(Pointer(L));Number(L.Count);Number(L.Stride);
  Address(Pointer(Scene));Revision:=Scene.InternalResourceRevision;Bytes(Revision,SizeOf(Revision));
  Number(Ord(C.RenderOptions.MinificationFilter));Number(Ord(C.RenderOptions.MagnificationFilter));
  Number(Ord(TCastleRenderOptions.DefaultMinificationFilter));
  Number(Ord(TCastleRenderOptions.DefaultMagnificationFilter));
  Number(Ord(C.RenderOptions.ReceiveSceneLights));Number(Ord(DisableShadowVolumes));
  if not Effects(C.Shape.State.Appearance.FdEffects.InternalItems)then Exit;
  if not Effects(C.Shape.State.Effects)then Exit;
  if C.RenderOptions.ReceiveSceneLights and(C.Shape.State.Lights<>nil)then begin
    Number(C.Shape.State.Lights.Count);
    for Light in C.Shape.State.Lights do begin
      Number(Ord(SceneLightActive(C,Light,DisableShadowVolumes)));
      if SceneLightActive(C,Light,DisableShadowVolumes)then begin
        if not NodeStamp(Light.Node)then Exit;
        if not Effects(Light.Node.FdEffects.InternalItems)then Exit;
        { A scene-less inherited environment light has no resource revision.
          Its texture sources still belong to the immutable binding interface. }
        if Light.Node is TEnvironmentLightNode then begin
          Env:=TEnvironmentLightNode(Light.Node);
          if not NodeStamp(Env.FdDiffuseTexture.Value)then Exit;
          if not NodeStamp(Env.FdSpecularTexture.Value)then Exit;
        end;
      end;
    end;
  end else Number(0);
  Skin:=C.Shape.State.Skin;Address(Pointer(Skin));
  if Skin<>nil then begin
    if not NodeStamp(Skin)then Exit;
    Address(Pointer(Skin.InternalJointTexture));Address(Pointer(Skin.InternalJointMatrix));
  end;
  SetLength(Key,Used);Result:=True;
end;

function TInstanceBatches.PrepareBindings(B:TInstanceDrawBatch;C:TCollectedShape;
  const L:TInstanceParameterLayout):Boolean;
var Key:String;Identity:IInterface;Memo:TInstanceBindingMemo;SafeNegative:Boolean;
begin
  if not FUseBindingMemos or
    not InstanceBindingMemoKey(C,L,FDisableShadowVolumeCastingLights,Key,Identity,SafeNegative)then
    Exit(BuildBindings(B,C,L));
  if FBindingMemos.TryGetValue(Key,Memo)then begin
    Inc(InstanceBindingMemoHits);Memo.LastUsed:=FCacheFrame;
    if not Memo.Accepted then begin
      if not SafeNegative or not UseNegativeBindingMemos then Exit(BuildBindings(B,C,L));
      Inc(InstanceBindingNegativeHits);Exit(False);
    end;
    B.Bindings:=Copy(Memo.Bindings);B.BindingKey:=Memo.BindingKey;
    B.FExpensiveDeformation:=Memo.ExpensiveDeformation;
    B.FTextureSources:=Copy(Memo.TextureSources);
    SetLength(B.FTextureValues,Length(B.FTextureSources));
    Exit(True);
  end;
  Inc(InstanceBindingMemoMisses);
  Result:=BuildBindings(B,C,L);
  if not Result and(not SafeNegative or not UseNegativeBindingMemos)then Exit;
  Memo:=TInstanceBindingMemo.Create;
  try
    Memo.Owner:=C.InstanceValues;Memo.Identity:=Identity;Memo.LastUsed:=FCacheFrame;
    Memo.Accepted:=Result;
    if Result then begin
      Memo.Bindings:=Copy(B.Bindings);Memo.BindingKey:=B.BindingKey;
      Memo.ExpensiveDeformation:=B.FExpensiveDeformation;
      Memo.TextureSources:=Copy(B.FTextureSources);
    end;
    FBindingMemos.Add(Key,Memo);Memo:=nil;
  finally Memo.Free end;
end;

procedure TInstanceBatches.CacheMaterial(B:TInstanceDrawBatch;C:TCollectedShape;L:TInstanceParameterLayout);
var M:TPhysicalMaterialNode;Fields:array[0..4]of TX3DField;I,J:Integer;
begin
  M:=TPhysicalMaterialNode(C.Shape.State.Appearance.Material);
  B.FMaterialSource:=M;
  Fields[0]:=M.FdBaseColor;Fields[1]:=M.FdTransparency;Fields[2]:=M.FdEmissiveColor;
  Fields[3]:=M.FdMetallic;Fields[4]:=M.FdRoughness;
  B.FMaterialDefaults[0]:=Vector4(M.FdBaseColor.Value,0);
  B.FMaterialDefaults[1]:=Vector4(M.FdTransparency.Value,0,0,0);
  B.FMaterialDefaults[2]:=Vector4(M.FdEmissiveColor.Value,0);
  B.FMaterialDefaults[3]:=Vector4(M.FdMetallic.Value,0,0,0);
  B.FMaterialDefaults[4]:=Vector4(M.FdRoughness.Value,0,0,0);
  for I:=0 to 4 do begin
    J:=L.Find(Fields[I]);B.FMaterialOffsets[I]:=-1;
    if J>=0 then B.FMaterialOffsets[I]:=L.Entries[J].Vec4Offset;
  end;
end;

function SceneLightActive(C:TCollectedShape;const Light:TLightInstance;
  DisableShadowVolumes:Boolean):Boolean;
begin
  Result:=C.RenderOptions.ReceiveSceneLights and(Light.Node<>nil)and
    Light.Node.FdOn.Value;
  if Result and DisableShadowVolumes and Light.Node.FdShadowVolumes.Value then Result:=False;
end;
procedure PrepareDirectionalLights(B:TInstanceDrawBatch;C:TCollectedShape;
  DisableShadowVolumes:Boolean);
var Light:TLightInstance;N:Integer;
begin
  B.DirectionalLights:=nil;
  if not UseCharacterLightRows or(C.Shape.State.Lights=nil)then Exit;
  for Light in C.Shape.State.Lights do
    if SceneLightActive(C,Light,DisableShadowVolumes)and(Light.Node is TDirectionalLightNode)then begin
      N:=Length(B.DirectionalLights);SetLength(B.DirectionalLights,N+1);
      B.DirectionalLights[N]:=Light;
    end;
end;
function GroupKey(C:TCollectedShape;L:TInstanceParameterLayout;DisableShadowVolumes:Boolean;
  out M:TMatrix4;const StaticLocal:PMatrix4=nil):String;
var I,J,Used:Integer;Light:TLightInstance;ScopedDirectional:Boolean;
  StaticPacket:ICastleStaticRenderInstance;
  Color,Direction:TVector3;Intensity:Single;Negative:Boolean;
  procedure Bytes(const Value;Size:Integer);
  begin
    if Used+Size>Length(Result)then SetLength(Result,Max(Used+Size,Length(Result)*2));
    Move(Value,Result[Used+1],Size);Inc(Used,Size);
  end;
  procedure Address(Value:Pointer);
  begin Bytes(Value,SizeOf(Value)) end;
  procedure Scalar(Value:Single);
  begin Bytes(Value,SizeOf(Value)) end;
  procedure Number(Value:Integer);
  begin Bytes(Value,SizeOf(Value)) end;
  procedure Effects(Nodes:TX3DNodeList);
  var K:Integer;E:TX3DNode;
  begin
    if Nodes=nil then begin Number(0);Exit end;
    Number(Nodes.Count);
    for K:=0 to Nodes.Count-1 do begin
      E:=Nodes[K];Address(Pointer(E));
      if E is TEffectNode then Number(Ord(TEffectNode(E).Enabled));
    end;
  end;
begin
  { Exact binary key: no formatted pointer/float strings and no hash-only
    equality. Dynamic numeric lights still distinguish incompatible draws. }
  SetLength(Result,256);Used:=0;
  if StaticLocal<>nil then begin
    M:=C.SceneTransform;
    Negative:=(C.SceneTransform.Determinant*StaticLocal^.Determinant)<0;
  end else begin
    M:=C.SceneTransform*ResolveInstanceTransform(C.InstanceValues,C.Shape,C.Shape.State.Transformation.Transform);
    Negative:=M.Determinant<0;
  end;
  if Supports(C.InstanceValues,ICastleStaticRenderInstance,StaticPacket)then
    Address(Pointer(StaticPacket.CanonicalShape))
  else Address(Pointer(C.Shape));
  Address(Pointer(ResolveInstanceValue(C.InstanceValues,C.Shape.Geometry)));
  Address(Pointer(C.RenderOptions));Address(Pointer(L));
  Number(Ord(C.DepthRange));Number(Ord(Negative));
  Number(Ord(C.RenderOptions.MinificationFilter));Number(Ord(C.RenderOptions.MagnificationFilter));
  Number(Ord(TCastleRenderOptions.DefaultMinificationFilter));
  Number(Ord(TCastleRenderOptions.DefaultMagnificationFilter));
  Number(Ord(C.RenderOptions.ReceiveSceneLights));Number(Ord(DisableShadowVolumes));
  Number(Ord(UseCharacterLightRows));
  Effects(C.Shape.State.Appearance.FdEffects.InternalItems);
  Effects(C.Shape.State.Effects);
  { Scoped directional lights rotate with the scene. Translation is irrelevant. }
  ScopedDirectional:=False;
  if C.RenderOptions.ReceiveSceneLights and(C.Shape.State.Lights<>nil)then
    for Light in C.Shape.State.Lights do
      if SceneLightActive(C,Light,DisableShadowVolumes)then begin
        Address(Pointer(Light.Node));Effects(Light.Node.FdEffects.InternalItems);
        if UseCharacterLightRows and(Light.Node is TDirectionalLightNode)then begin
          { Numbers live in draw rows. Keep source scope and code-affecting
            ambient state exact, even if an author mutates the light graph. }
          Bytes(Light.Transform,SizeOf(Light.Transform));
          Number(Ord(Light.WorldCoordinates));
          Scalar(Light.Node.FdAmbientIntensity.Value);
          Continue;
        end;
        { Built-in light uniforms are shared by this draw. Per-actor numeric
          light effects are atlas bindings; built-in colors/directions must
          match exactly until they too have per-instance rows. }
        Color:=TSFColor(ResolveInstanceValue(C.InstanceValues,Light.Node.FdColor)).Value;
        Intensity:=TSFFloat(ResolveInstanceValue(C.InstanceValues,Light.Node.FdIntensity)).Value;
        for I:=0 to 2 do Scalar(Color.Data[I]);
        Scalar(Intensity);Scalar(Light.Node.FdAmbientIntensity.Value);
        if Light.Node is TDirectionalLightNode then begin
          ScopedDirectional:=True;
          Direction:=TSFVec3f(ResolveInstanceValue(C.InstanceValues,TDirectionalLightNode(Light.Node).FdDirection)).Value;
          for I:=0 to 2 do Scalar(Direction.Data[I]);
        end;
      end;
  if ScopedDirectional then
    for I:=0 to 2 do for J:=0 to 2 do Scalar(C.SceneTransform.Data[I,J]);
  SetLength(Result,Used);
end;
function TInstanceBatches.PreparedPlan(C:TCollectedShape):TInstancePreparedPlan;
var R:ICastleInstanceResidentIdentity;P:ICastleInstanceParameters;
  EnvKey,Environment,Signature,Key:String;Revision:QWord;Address:Pointer;
  Scratch:TCollectedShape;M:TMatrix4;I,J:Integer;Light:TLightInstance;
  Seen:TFPList;Color,Direction:TVector3;Intensity:Single;Scoped:Boolean;
  procedure Bytes(var Target:String;const Value;Count:Integer);
  var At:Integer;
  begin At:=Length(Target);SetLength(Target,At+Count);Move(Value,Target[At+1],Count) end;
begin
  Result:=nil;
  if not UseCharacterPreparedBatches or(C.InstanceTemplate=nil)or
    not Supports(C.InstanceValues,ICastleInstanceResidentIdentity,R)or
    not Supports(C.InstanceValues,ICastleInstanceParameters,P)then Exit;
  Revision:=R.ResourceRevision;if Revision=0 then Exit;
  Address:=Pointer(C.InstanceTemplate);EnvKey:='';Bytes(EnvKey,Address,SizeOf(Address));
  Address:=Pointer(C.RenderOptions);Bytes(EnvKey,Address,SizeOf(Address));
  Bytes(EnvKey,C.DepthRange,SizeOf(C.DepthRange));
  if not FEnvironments.TryGetValue(EnvKey,Environment)then begin
    { The sealed graph is common to all actors. Check mutable engine state
      once per selected template/pass, not once per actor and shape. }
    Scratch:=TCollectedShape.Create;
    try
      Scratch.Assign(C);Scratch.InstanceTemplate:=nil;Scratch.InstanceValues:=nil;
      Scratch.SceneTransform:=TMatrix4.Identity;Environment:='';
      for I:=0 to C.InstanceTemplate.Count-1 do begin
        Scratch.Shape:=C.InstanceTemplate[I];
        if(Scratch.Shape.State.Appearance=nil)or
          not(Scratch.Shape.State.Appearance.Material is TPhysicalMaterialNode)then Exit;
        Environment:=Environment+GroupKey(Scratch,P.ParameterLayout,
          FDisableShadowVolumeCastingLights,M);
      end;
      FEnvironments.Add(EnvKey,Environment);
    finally Scratch.Free end;
  end;
  Signature:=Environment;Scoped:=False;Seen:=TFPList.Create;
  try
    { Numerical scoped light uniforms are truly per actor. Their exact values
      belong to this guard, whereas per-vertex/material numbers stay in rows. }
    if C.RenderOptions.ReceiveSceneLights then
      for I:=0 to C.InstanceTemplate.Count-1 do
        if C.InstanceTemplate[I].State.Lights<>nil then
          for Light in C.InstanceTemplate[I].State.Lights do
            if SceneLightActive(C,Light,FDisableShadowVolumeCastingLights)and
              not(UseCharacterLightRows and(Light.Node is TDirectionalLightNode))and
              (Seen.IndexOf(Light.Node)<0)then begin
              Seen.Add(Light.Node);
              Color:=TSFColor(ResolveInstanceValue(C.InstanceValues,Light.Node.FdColor)).Value;
              Intensity:=TSFFloat(ResolveInstanceValue(C.InstanceValues,Light.Node.FdIntensity)).Value;
              Bytes(Signature,Color,SizeOf(Color));Bytes(Signature,Intensity,SizeOf(Intensity));
              if Light.Node is TDirectionalLightNode then begin
                Scoped:=True;
                Direction:=TSFVec3f(ResolveInstanceValue(C.InstanceValues,
                  TDirectionalLightNode(Light.Node).FdDirection)).Value;
                Bytes(Signature,Direction,SizeOf(Direction));
              end;
            end;
    if Scoped then for I:=0 to 2 do for J:=0 to 2 do
      Bytes(Signature,C.SceneTransform.Data[I,J],SizeOf(Single));
  finally Seen.Free end;
  Key:=EnvKey;Bytes(Key,Revision,SizeOf(Revision));
  if not FPlans.TryGetValue(Key,Result)then begin
    Result:=TInstancePreparedPlan.Create;FPlans.Add(Key,Result);
  end;
  if(Result.Signature<>Signature)or(Length(Result.Entries)<>C.InstanceTemplate.Count)then begin
    Result.Entries:=nil;SetLength(Result.Entries,C.InstanceTemplate.Count);
    Result.Signature:=Signature;Result.Owner:=C.InstanceValues;
  end;
  Result.LastUsed:=FCacheFrame;
end;

function TInstanceBatches.Group(const C:TCollectedShape):TInstanceDrawBatch;
var G:ICastleInstanceGpuParameters;
begin
  Result:=nil;
  if FCollected.TryGetValue(C,Result)then begin
    { Ordinary nearby CPU singletons retain their normal shader policy.
      Explicit offscreen preparation must draw the valid instance family:
      its one-actor/one-shape slice deliberately has no compute producer yet.
      Falling back here would report successful warmup of the wrong program. }
    if Result.Rejected or((Result.Count<2)and not ResourceWarmupActive and
      (not Supports(C.InstanceValues,ICastleInstanceGpuParameters,G)or
       ((G.GpuProducer=nil)and
        (not G.GpuBootstrapRequested or(C.Shape.State.Skin=nil)or
         (C.Shape.State.Skin.FdJoints.Count<=1)))))then Result:=nil;
  end;
end;

procedure TInstanceBatches.BuildRigidColors(const Shapes:TCollectedShapeList; const View:TMatrix4);
type
  TKey = packed record
    Geometry,VertexStreams,Appearance,Scene,Options,Fog: Pointer;
    Winding,Depth,Volume: Byte;
  end;
var
  C:TCollectedShape; B:TInstanceDrawBatch; S:TGLShape; Material:TPhysicalMaterialNode;
  M,MV:TMatrix4; Normal:TMatrix3; Base,I,J,N,Size,DescriptorBase:Integer;
  Header:TKey; Key,Name:String; Color:TVector4; Rows:array[0..15] of TVector4;
  Descriptors:TInstanceParameterVectors; Node:TX3DNode; Field:TX3DField;
  Found,Compatible:Boolean;
begin
  { This batcher is exclusively owned by the static color pass. Nothing below
    constructs a per-car material layout, pose cache, or shader descriptor. }
  FinishRigidColors;
  FMatrixView:=View; FUseParameterCompute:=False; DescriptorBase:=-1;
  for C in Shapes do begin
    S:=C.Shape; Name:=S.State.Appearance.MetadataString['castle.staticInstanceField'];
    M:=C.SceneTransform*S.State.Transform;
    Header.Geometry:=Pointer(S.Geometry); Header.VertexStreams:=Pointer(S.Cache);
    Header.Appearance:=Pointer(S.State.Appearance);
    Header.Scene:=Pointer(S.ParentScene); Header.Options:=Pointer(C.RenderOptions); Header.Fog:=Pointer(S.Fog);
    Header.Winding:=Ord(M.Determinant<0); Header.Depth:=Ord(C.DepthRange); Header.Volume:=Ord(C.ShadowVolumesReceiver);
    Found:=False; Compatible:=S.State.Effects<>nil;
    if Compatible then begin
      SetLength(Key,SizeOf(Header)+S.State.Effects.Count*SizeOf(Pointer));
      Move(Header,Key[1],SizeOf(Header)); Size:=SizeOf(Header);
      for I:=0 to S.State.Effects.Count-1 do begin
        Node:=S.State.Effects[I];
        if (Node is TEffectNode) and TEffectNode(Node).Enabled then begin
          Field:=TEffectNode(Node).Field(Name);
          if Field<>nil then begin
            if Found or not (Field is TSFVec4f) or (TEffectNode(Node).FdParts.Count<>0) or
               (TEffectNode(Node).InterfaceDeclarations=nil) or
               (TEffectNode(Node).InterfaceDeclarations.Count<>1) or
               (TEffectNode(Node).MetadataString['castle.staticInstanceField']<>Name) then begin
              Compatible:=False; Break;
            end;
            Color:=TSFVec4f(Field).Value; Found:=True; Node:=nil;
          end;
        end;
        { Every other inherited effect must be the identical live node. }
        Move(Node,Key[Size+1],SizeOf(Pointer)); Inc(Size,SizeOf(Pointer));
      end;
    end;
    if not Compatible or not Found then begin FRenderShapes.Add(C); Continue end;
    if not FKeys.TryGetValue(Key,B) then begin
      if FRigidColorGroupCount=FGroups.Count then FGroups.Add(TInstanceDrawBatch.Create);
      B:=FGroups[FRigidColorGroupCount]; Inc(FRigidColorGroupCount);
      B.FOwner:=Self; B.RigidColor:=True; B.Rejected:=False; B.FBindingsValid:=True;
      if (Length(B.Bindings)<>1) or (B.Bindings[0].Name<>Name) then begin
        SetLength(B.Bindings,1); B.Bindings[0].Name:=Name;
        B.Bindings[0].Entry:=Default(TInstanceParameterEntry);
        B.Bindings[0].Entry.Kind:=ipVec4; B.Bindings[0].Entry.ElementCount:=1;
        B.BindingKey:=InstanceBindingSchemaKey(B.Bindings);
      end;
      if DescriptorBase<0 then begin
        InstanceBindingDescriptors(B.Bindings,Descriptors);
        DescriptorBase:=Append(@Descriptors[0],Length(Descriptors));
      end;
      FKeys.Add(Key,B); FCollected.Add(C,B); FRenderShapes.Add(C);
    end;
    Material:=TPhysicalMaterialNode(S.State.Appearance.Material);
    MV:=View*M; Normal:=ModelViewToNormalMatrix(MV);
    Move(M,Rows[0],SizeOf(M)); Move(MV,Rows[4],SizeOf(MV));
    for J:=0 to 2 do Rows[8+J]:=Vector4(Normal.Data[J,0],Normal.Data[J,1],Normal.Data[J,2],0);
    Rows[11]:=Vector4(Material.FdBaseColor.Value,1-Material.FdTransparency.Value);
    Rows[12]:=Vector4(Material.FdEmissiveColor.Value,0);
    Rows[13]:=Vector4(Material.FdMetallic.Value,0,0,0);
    Rows[14]:=Vector4(Material.FdRoughness.Value,0,0,0);
    Rows[15]:=Color; Base:=Append(@Rows[0],Length(Rows));
    N:=B.FCount;
    if N=Length(B.Items) then begin
      SetLength(B.Items,Max(8,2*N)); SetLength(B.FDraws,Length(B.Items));
    end;
    B.Items[N].Shape:=S; B.Items[N].RenderOptions:=C.RenderOptions;
    B.Items[N].SceneTransform:=C.SceneTransform; B.Items[N].DepthRange:=C.DepthRange;
    B.Items[N].ShadowVolumesReceiver:=C.ShadowVolumesReceiver; B.Items[N].ShadowCatcher:=C.ShadowCatcher;
    B.FDraws[N]:=Vector4(Base+15,Base,0,DescriptorBase); Inc(B.FCount);
  end;
end;

procedure TInstanceBatches.FinishRigidColors;
var I,J:Integer; B:TInstanceDrawBatch;
begin
  for I:=0 to FRigidColorGroupCount-1 do begin
    B:=FGroups[I];
    for J:=0 to B.Count-1 do begin
      B.Items[J].Shape:=nil; B.Items[J].RenderOptions:=nil;
    end;
    B.ResetPass;
  end;
  FRigidColorGroupCount:=0; FPrepared:=False; FUsed:=0;
  FKeys.Clear; FCollected.Clear; FRenderShapes.ClearKeepCapacity;
end;

procedure TInstanceBatches.Build(const Shapes:TCollectedShapeList;const View:TMatrix4);
var Source,Scratch:TCollectedShape;ShapeIndex,I,Limit:Integer;
  Stage:TTimerResult;
  ReserveParameters:ICastleInstanceParameters;
  Plan:TInstancePreparedPlan;PreparedEntry:^TInstancePreparedEntry;
  CachedPacket:ICastleRenderInstance;CachedParameters:ICastleInstanceParameters;
  CachedStatic:ICastleInstanceStaticTransforms;UseMatrixCompute:Boolean;
  CachedSparse:ICastleInstanceSparseParameters;CachedTemplate:ICastleInstanceParameters;
  CachedPatches:PInstanceParameterPatch;CachedPatchCount:Integer;
  CachedLayout:TInstanceParameterLayout;CachedValues:PVector4;CachedBase:Integer;
  LastModel,LastModelView:TMatrix4;LastNormal:TMatrix3;HasMatrix:Boolean;
  CountUnique,CanBypass,AllUnique:Boolean;
  StaticPacket:ICastleStaticRenderInstance;
  Rows:TInstanceParameterVectors;
  LightMemo:array of TDirectionalRowsMemo;
  LightMemoCount:Integer;
  LightScene,LightSceneToEye:TMatrix4;HasLightScene:Boolean;
  procedure CountShape(const Shape:TGLShape);
  var UsesCount:Integer;
  begin
    if not FShapeUses.TryGetValue(Shape,UsesCount) then FShapeUses.Add(Shape,1)
    else if UsesCount=1 then FShapeUses[Shape]:=2;
  end;
  function CanUseOrdinary(const C:TCollectedShape):Boolean;
  var G:ICastleInstanceGpuParameters;
  begin
    Result:=CountUnique and (C.InstanceValues<>nil);
    if Result and Supports(C.InstanceValues,ICastleInstanceGpuParameters,G) then
      Result:=(G.GpuProducer=nil) and not G.GpuBootstrapRequested;
  end;
  function Process(C:TCollectedShape):Boolean;
var P:ICastleInstanceParameters;L:TInstanceParameterLayout;
  B,Template:TInstanceDrawBatch;Representative:TCollectedShape;Key:String;Base,DrawBase,I,J,Limit,KeyBytes:Integer;
  M,MV,StaticLocal,LightToEye:TMatrix4;N:TMatrix3;Alpha:TVector4;
  LightDirection,LightColor:TVector3;LightIntensity:Single;RowCount,LightOffset,LightSlot:Integer;
  MaterialData:TInstanceMaterialRows;
  GpuMatrix:Boolean;
  Bad,NeedGpu,Resident,FastPlan,Negative:Boolean;K:Pointer;
  Resource:TObject;
  Light:TLightInstance;G:ICastleInstanceGpuParameters;Producer:ICastleInstanceGpuProducer;PG,InputIndex:Integer;
  function MaterialValue(Index:Integer):TVector4;
  var Offset,K:Integer;Patch:TInstanceParameterPatch;
  begin
    Offset:=B.FMaterialOffsets[Index];
    if Offset<0 then Result:=B.FMaterialDefaults[Index]
    else begin
      if CachedSparse<>nil then for K:=0 to CachedPatchCount-1 do begin
        Patch:=PParameterPatchBuffer(CachedPatches)^[K];
        if(Offset>=Patch.Offset)and(Offset-Patch.Offset<Patch.Count)then
          Exit(PVectorBuffer(Patch.Values)^[Offset-Patch.Offset]);
      end;
      Result:=PVectorBuffer(CachedValues)^[Offset];
    end;
  end;
begin
      if C.InstanceValues<>nil then Inc(CharacterInstanceCandidates);
      if(C.InstanceValues=nil)or C.UseBlending or(C.RenderOptions.WireframeEffect<>weNormal)or
        (C.RenderOptions.Mode<>rmFull)or not C.RenderOptions.Lighting or
        (C.Shape.State.Appearance=nil)or
        not(C.Shape.State.Appearance.Material is TPhysicalMaterialNode)or
        ((C.Shape.State.ClipPlanes<>nil)and(C.Shape.State.ClipPlanes.Count<>0))then Exit(False);
      if CachedPacket<>C.InstanceValues then begin
        CachedPacket:=C.InstanceValues;CachedParameters:=nil;CachedLayout:=nil;
        FMaterialReads.Clear;
        LightMemoCount:=0;HasLightScene:=False;
        CachedSparse:=nil;CachedTemplate:=nil;CachedPatches:=nil;CachedPatchCount:=0;
        CachedStatic:=nil;
        if UseMatrixCompute then Supports(C.InstanceValues,ICastleInstanceStaticTransforms,CachedStatic);
        CachedValues:=nil;CachedBase:=-1;
        if Supports(C.InstanceValues,ICastleInstanceParameters,CachedParameters)then begin
          CachedLayout:=CachedParameters.ParameterLayout;
          if CachedLayout<>nil then begin
            if FUseParameterCompute and Supports(C.InstanceValues,ICastleInstanceSparseParameters,CachedSparse)then
              CachedTemplate:=CachedSparse.ParameterTemplate;
            if CachedTemplate=nil then CachedSparse:=nil;
            if CachedSparse<>nil then begin
              if CachedTemplate.ParameterLayout<>CachedLayout then
                raise EInstanceBatchUnsupported.Create('Sparse material layout mismatch');
              CachedValues:=CachedTemplate.ParameterValues;
              CachedPatches:=CachedSparse.ParameterPatches(CachedPatchCount);
              if(CachedPatchCount<0)or(CachedPatchCount>CachedLayout.Stride)or
                ((CachedPatchCount>0)and(CachedPatches=nil))then
                raise EInstanceBatchUnsupported.Create('Invalid sparse material patches');
            end else CachedValues:=CachedParameters.ParameterValues;
          end;
        end;
      end;
      P:=CachedParameters;L:=CachedLayout;
      if(L=nil)or L.GpuRejected or(CachedValues=nil)then begin
        Inc(CharacterInstanceNoLayout);Exit(False);
      end;
      Bad:=False;
      if C.RenderOptions.ReceiveSceneLights and(C.Shape.State.Lights<>nil)then
        for Light in C.Shape.State.Lights do
          if SceneLightActive(C,Light,FDisableShadowVolumeCastingLights)then
            if not((Light.Node is TDirectionalLightNode)or(Light.Node is TEnvironmentLightNode))then
            begin Bad:=True;Break end;
      if Bad then Exit(False);
      Inc(CharacterInstanceEligible);
      GpuMatrix:=(CachedStatic<>nil)and CachedStatic.StaticShapeTransform(C.Shape,StaticLocal);
      FastPlan:=False;
      if PreparedEntry<>nil then begin
        if GpuMatrix then M:=C.SceneTransform
        else M:=C.SceneTransform*ResolveInstanceTransform(C.InstanceValues,C.Shape,C.Shape.State.Transformation.Transform);
        if GpuMatrix then Negative:=(M.Determinant*StaticLocal.Determinant)<0
        else Negative:=M.Determinant<0;
        B:=PreparedEntry^.Batch;
        FastPlan:=(B<>nil)and(PreparedEntry^.StaticMatrix=GpuMatrix)and(PreparedEntry^.Negative=Negative);
      end;
      if FastPlan then Inc(CharacterPreparedBatchHits)
      else begin
      Inc(CharacterPreparedBatchMisses);
      if GpuMatrix then Key:=#0+GroupKey(C,L,FDisableShadowVolumeCastingLights,M,@StaticLocal)
      else Key:=#0+GroupKey(C,L,FDisableShadowVolumeCastingLights,M);
      if not FKeys.TryGetValue(Key,B)then begin
        B:=AcquireDrawBatch;B.Key:=Key;
        FGroups.Add(B);FKeys.Add(Key,B);
        B.FBindingOwner:=P;
        B.FBindingsValid:=PrepareBindings(B,C,L);
        if B.FBindingsValid then CacheMaterial(B,C,L);
        if B.FBindingsValid then PrepareDirectionalLights(B,C,FDisableShadowVolumeCastingLights);
        B.Rejected:=not B.FBindingsValid;
        if B.Rejected then Inc(CharacterInstanceNoBindings);
      end;
      B.FLastUsed:=FCacheFrame;
      if B.Rejected then Exit(False);
      if B.FCount=0 then begin
        B.FBindingOwner:=P;
        for I:=0 to High(B.FTextureSources)do
          B.FTextureValues[I]:=ResolveInstanceValue(C.InstanceValues,B.FTextureSources[I]);
      end;
      Bad:=False;
      for I:=0 to High(B.FTextureSources)do
        if ResolveInstanceValue(C.InstanceValues,B.FTextureSources[I])<>B.FTextureValues[I]then begin Bad:=True;Break end;
      { Different non-numerical resources need independent draws. Keep the
        compatible geometry/binding analysis, but split by exact resolved
        resource identity instead of rejecting all actors in the base group.
        In particular footwear atlases can differ on the same shared mesh. }
      if Bad then begin
        Template:=B;Key[1]:=#1;KeyBytes:=Length(Key);
        SetLength(Key,KeyBytes+Length(Template.FTextureSources)*SizeOf(Resource));
        for I:=0 to High(Template.FTextureSources)do begin
          Resource:=ResolveInstanceValue(C.InstanceValues,Template.FTextureSources[I]);
          Move(Resource,Key[KeyBytes+1],SizeOf(Resource));Inc(KeyBytes,SizeOf(Resource));
        end;
        if not FKeys.TryGetValue(Key,B)then begin
          B:=AcquireDrawBatch;B.Key:=Key;
          FGroups.Add(B);FKeys.Add(Key,B);
          B.FBindingOwner:=P;B.FBindingsValid:=Template.FBindingsValid;
          B.FExpensiveDeformation:=Template.FExpensiveDeformation;
          B.BindingKey:=Template.BindingKey;B.Bindings:=Copy(Template.Bindings);
          B.DirectionalLights:=Copy(Template.DirectionalLights);
          B.FMaterialOffsets:=Template.FMaterialOffsets;B.FMaterialDefaults:=Template.FMaterialDefaults;
          B.FMaterialSource:=Template.FMaterialSource;
          B.FTextureSources:=Copy(Template.FTextureSources);
          SetLength(B.FTextureValues,Length(B.FTextureSources));
        end;
        B.FLastUsed:=FCacheFrame;
        if B.Rejected then Exit(False);
        if B.FCount=0 then begin
          B.FBindingOwner:=P;
          for I:=0 to High(B.FTextureSources)do
            B.FTextureValues[I]:=ResolveInstanceValue(C.InstanceValues,B.FTextureSources[I]);
        end;
      end;
      if PreparedEntry<>nil then begin
        PreparedEntry^.Batch:=B;PreparedEntry^.StaticMatrix:=GpuMatrix;
        PreparedEntry^.Negative:=Negative;
      end;
      end;
      B.FLastUsed:=FCacheFrame;
      if B.Rejected then Exit(False);
      { Every pass has a new atlas allocation. The descriptor contents are
        immutable per binding group, but their atlas address is not. This
        path also covers prepared-plan/memo hits and texture-split batches. }
      if B.FCount=0 then begin
        if(Length(B.FBindingDescriptors)=0)and(Length(B.Bindings)>0)then
          InstanceBindingDescriptors(B.Bindings,B.FBindingDescriptors);
        if Length(B.FBindingDescriptors)>0 then
          B.FDescriptorBase:=Append(@B.FBindingDescriptors[0],Length(B.FBindingDescriptors))
        else B.FDescriptorBase:=0;
      end;
      K:=Pointer(P);Base:=CachedBase;
      if(Base<0)and not FPackets.TryGetValue(K,Base)then begin
        NeedGpu:=True;
        Resident:=FUseParameterCompute and UseCharacterResidentParameters and
          FResident.Prepare(P,C.InstanceValues,CachedSparse,FParameterCompute,Base,NeedGpu);
        if Resident then begin end
        else if CachedSparse<>nil then begin
          Base:=Append(nil,L.Stride);FParameterCompute.Initialize(P,CachedSparse,Base);
        end else Base:=Append(CachedValues,L.Stride);
        FPackets.Add(K,Base);
        if FRetainedCount=Length(FRetained)then SetLength(FRetained,Max(16,FRetainedCount*2));
        FRetained[FRetainedCount]:=P;Inc(FRetainedCount);
        if NeedGpu and Supports(P,ICastleInstanceGpuParameters,G)and(G.GpuProducer<>nil)then begin
          Producer:=G.GpuProducer;PG:=0;
          while(PG<Length(FProducers))and(FProducers[PG].Producer<>Producer)do Inc(PG);
          if PG=Length(FProducers)then begin
            SetLength(FProducers,PG+1);FProducers[PG].Producer:=Producer;
          end;
          InputIndex:=Length(FProducers[PG].Inputs);
          SetLength(FProducers[PG].Inputs,InputIndex+1);SetLength(FProducers[PG].Bases,InputIndex+1);
          FProducers[PG].Inputs[InputIndex]:=G.GpuInput;FProducers[PG].Bases[InputIndex]:=Base;
        end;
      end;
      CachedBase:=Base;
      RowCount:=DrawRows+Length(B.DirectionalLights)*InstanceDirectionalLightRows;
      if Length(Rows)<RowCount then SetLength(Rows,RowCount);
      if GpuMatrix then FillChar(Rows[0],11*SizeOf(TVector4),0)
      else begin
        if not HasMatrix or not CompareMem(@LastModel,@M,SizeOf(M))then begin
          LastModel:=M;LastModelView:=View*M;LastNormal:=ModelViewToNormalMatrix(LastModelView);
          HasMatrix:=True;
        end;
        MV:=LastModelView;N:=LastNormal;
        Move(M,Rows[0],SizeOf(M));Move(MV,Rows[4],SizeOf(MV));
        for I:=0 to 2 do begin
          Rows[8+I]:=Vector4(0,0,0,0);
          for J:=0 to 2 do Rows[8+I].Data[J]:=N.Data[I,J];
        end;
      end;
      if not FMaterialReads.TryGetValue(B.FMaterialSource,MaterialData)then begin
        MaterialData.Rows[0]:=MaterialValue(0);Alpha:=MaterialValue(1);MaterialData.Rows[0].W:=1-Alpha.X;
        MaterialData.Rows[1]:=MaterialValue(2);MaterialData.Rows[2]:=MaterialValue(3);
        MaterialData.Rows[3]:=MaterialValue(4);FMaterialReads.Add(B.FMaterialSource,MaterialData);
      end;
      Move(MaterialData.Rows[0],Rows[11],SizeOf(MaterialData.Rows));
      if Length(B.DirectionalLights)>0 then begin
        { A packet is immutable within this pass. Body, clothes and hair use
          the same scoped light values; do not resolve and transform them
          again for every part. Never share across actor/scene or view changes. }
        if not HasLightScene or not CompareMem(@LightScene,@C.SceneTransform,SizeOf(LightScene))then begin
          LightMemoCount:=0;LightScene:=C.SceneTransform;
          LightSceneToEye:=View*C.SceneTransform;HasLightScene:=True;
        end;
        for I:=0 to High(B.DirectionalLights)do begin
          Light:=B.DirectionalLights[I];LightSlot:=0;
          while LightSlot<LightMemoCount do begin
            if(LightMemo[LightSlot].Light.Node=Light.Node)and
              (LightMemo[LightSlot].Light.WorldCoordinates=Light.WorldCoordinates)and
              CompareMem(@LightMemo[LightSlot].Light.Transform,@Light.Transform,SizeOf(Light.Transform))then Break;
            Inc(LightSlot);
          end;
          if LightSlot=LightMemoCount then begin
            if LightSlot=Length(LightMemo)then SetLength(LightMemo,Max(4,LightSlot*2));
            LightMemo[LightSlot].Light:=Light;
            { Preserve exactly TLightShader.SetDynamicUniforms operation order:
              normalize after light scope, but not after the eye transform. }
            LightDirection:=TSFVec3f(ResolveInstanceValue(C.InstanceValues,
              TDirectionalLightNode(Light.Node).FdDirection)).Value;
            LightDirection:=Light.Transform.MultDirection(LightDirection);
            if LightDirection.LengthSqr>0 then LightDirection:=LightDirection.Normalize;
            LightColor:=TSFColor(ResolveInstanceValue(C.InstanceValues,Light.Node.FdColor)).Value;
            LightIntensity:=TSFFloat(ResolveInstanceValue(C.InstanceValues,Light.Node.FdIntensity)).Value;
            if Light.WorldCoordinates then LightToEye:=View else LightToEye:=LightSceneToEye;
            LightMemo[LightSlot].Rows[0]:=LightToEye*Vector4(-LightDirection,0);
            LightMemo[LightSlot].Rows[1]:=Vector4(LightColor*LightIntensity,0);
            LightMemo[LightSlot].Rows[2]:=Vector4(LightColor*Light.Node.FdAmbientIntensity.Value,0);
            if UseCharacterLightRowCache then Inc(LightMemoCount);
            Inc(CharacterLightRowEvaluations);
          end else Inc(CharacterLightRowReuses);
          LightOffset:=DrawRows+I*InstanceDirectionalLightRows;
          Move(LightMemo[LightSlot].Rows[0],Rows[LightOffset],SizeOf(LightMemo[LightSlot].Rows));
        end;
      end;
      if FUseParameterCompute then begin
        DrawBase:=Append(nil,RowCount);
        FParameterCompute.CopyCpu(@Rows[11],RowCount-11,DrawBase+11);
        if not GpuMatrix then FParameterCompute.CopyCpu(@Rows[0],11,DrawBase);
      end else DrawBase:=Append(@Rows[0],RowCount);
      if GpuMatrix then FMatrixCompute.Add(C.SceneTransform,StaticLocal,DrawBase);
      if B.FCount=Length(B.Items)then SetLength(B.Items,Max(16,B.FCount*2));
      { Most new orientation/light groups contain only one draw. The draw
        texture buffer is uploaded by FCount; it has no atlas row width. }
      if B.FCount=Length(B.FDraws)then SetLength(B.FDraws,Max(16,Length(B.FDraws)*2));
      if B.FCount=0 then begin
        Representative:=AcquireRenderShape(C);FRenderShapes.Add(Representative);
        FCollected.Add(Representative,B);
      end;
      B.Items[B.FCount].Shape:=C.Shape;B.Items[B.FCount].RenderOptions:=C.RenderOptions;
      B.Items[B.FCount].SceneTransform:=C.SceneTransform;
      B.Items[B.FCount].InstanceValues:=C.InstanceValues;
      B.Items[B.FCount].DepthRange:=C.DepthRange;
      B.Items[B.FCount].ShadowVolumesReceiver:=C.ShadowVolumesReceiver;
      B.Items[B.FCount].ShadowCatcher:=C.ShadowCatcher;
      B.FDraws[B.FCount]:=Vector4(Base,DrawBase,0,B.FDescriptorBase);Inc(B.FCount);
      Result:=True;
  end;
  procedure AddFallback(C:TCollectedShape);
  begin
    if C=Scratch then FRenderShapes.Add(AcquireRenderShape(C))
    else FRenderShapes.Add(C);
  end;
begin
  if ProfileSharedEffects then Stage:=Timer;
  Clear;
  if ProfileSharedEffects then InstanceBuildClearSeconds:=
    InstanceBuildClearSeconds+TimerSeconds(Timer,Stage);
  if not Supported then begin ExpandOrdinary(Shapes);Exit end;
  { One viewport can build world, trees and actors for several shadow zones
    before the color pass. Age persistent bindings by frames, not by these
    unrelated builds, or each shadow pass re-parses the same actor shaders. }
  MaintainFrame(True);
  Inc(CharacterInstanceBuilds);
  if ProfileSharedEffects then Stage:=Timer;
  { GroupKey always contains the original shape for character packets.
    A shape used only once by a CPU actor already takes the ordinary draw
    path in Group. Avoid packing matrices and material rows that it discards.
    Static packets can substitute a canonical shape; retain their full key. }
  CountUnique:=SkipCharacterSingletonPreparation and ExportInstancePoseRanges and
    not ResourceWarmupActive;
  if CountUnique then begin
    FShapeUses.Clear;
    for Source in Shapes do begin
      if Source.InstanceValues=nil then Continue;
      if Supports(Source.InstanceValues,ICastleStaticRenderInstance,StaticPacket) then begin
        CountUnique:=False;Break;
      end;
      if Source.InstanceTemplate=nil then CountShape(Source.Shape)
      else for ShapeIndex:=0 to Source.InstanceTemplate.Count-1 do
        CountShape(Source.InstanceTemplate[ShapeIndex]);
    end;
  end;
  FMatrixView:=View;UseMatrixCompute:=TInstanceMatrixCompute.Supported;
  FUseParameterCompute:=TInstanceParameterCompute.Supported;
  if FUseParameterCompute then FParameterCompute.BeginPass;
  FResident.BeginPass;
  if FUseParameterCompute and UseCharacterResidentParameters then begin
    { Reserve all stable addresses before appending per-pass draw matrices.
      Reserving never uploads data or advances an animation producer. }
    for Source in Shapes do
      if(Source.InstanceValues<>nil)and
        Supports(Source.InstanceValues,ICastleInstanceParameters,ReserveParameters)then
        FResident.Reserve(ReserveParameters,Source.InstanceValues);
    FUsed:=FResident.Rows;
  end;
  if ProfileSharedEffects then begin
    InstanceBuildReserveSeconds:=InstanceBuildReserveSeconds+TimerSeconds(Timer,Stage);
    Stage:=Timer;
  end;
  {$ifndef OpenGLES}glGetIntegerv(GL_MAX_TEXTURE_SIZE,@Limit);{$else}Limit:=0;{$endif}
  if ProfileSharedEffects then InstanceBuildLimitSeconds:=
    InstanceBuildLimitSeconds+TimerSeconds(Timer,Stage);
  CachedPacket:=nil;CachedParameters:=nil;CachedLayout:=nil;CachedValues:=nil;CachedBase:=-1;
  HasMatrix:=False;
  LightMemoCount:=0;HasLightScene:=False;
  PreparedEntry:=nil;
  Scratch:=TCollectedShape.Create;
  try
    try
      for Source in Shapes do
        if Source.InstanceTemplate=nil then begin
          if ProfileSharedEffects then Stage:=Timer;
          if CanUseOrdinary(Source) and (FShapeUses[Source.Shape]=1) then begin
            AddFallback(Source);Inc(CharacterSingletonBypasses);
          end else if not Process(Source)then AddFallback(Source);
          if ProfileSharedEffects then InstanceBuildProcessSeconds:=
            InstanceBuildProcessSeconds+TimerSeconds(Timer,Stage);
        end else begin
          if ProfileSharedEffects then Stage:=Timer;
          CanBypass:=CanUseOrdinary(Source);
          AllUnique:=CanBypass;
          if AllUnique then for ShapeIndex:=0 to Source.InstanceTemplate.Count-1 do
            if FShapeUses[Source.InstanceTemplate[ShapeIndex]]<>1 then begin
              AllUnique:=False;Break;
            end;
          if AllUnique then Plan:=nil else Plan:=PreparedPlan(Source);
          if ProfileSharedEffects then begin
            InstanceBuildPlanSeconds:=InstanceBuildPlanSeconds+TimerSeconds(Timer,Stage);
            Stage:=Timer;
          end;
          Scratch.Assign(Source);Scratch.InstanceTemplate:=nil;
          for ShapeIndex:=0 to Source.InstanceTemplate.Count-1 do begin
            Scratch.Shape:=Source.InstanceTemplate[ShapeIndex];
            PreparedEntry:=nil;if Plan<>nil then PreparedEntry:=@Plan.Entries[ShapeIndex];
            if CanBypass and (AllUnique or (FShapeUses[Scratch.Shape]=1)) then begin
              { A partially reused plan can outlive groups for skipped shapes. }
              if PreparedEntry<>nil then PreparedEntry^.Batch:=nil;
              AddFallback(Scratch);Inc(CharacterSingletonBypasses);Continue;
            end;
            if not Process(Scratch)then begin
              if PreparedEntry<>nil then PreparedEntry^.Batch:=nil;
              AddFallback(Scratch);
            end;
          end;
          PreparedEntry:=nil;
          if ProfileSharedEffects then InstanceBuildProcessSeconds:=
            InstanceBuildProcessSeconds+TimerSeconds(Timer,Stage);
        end;
      if ((FUsed+1023)div 1024>Limit)then ExpandOrdinary(Shapes);
    except
      on E:EInstanceBatchUnsupported do begin
        { A plan touched before the exception can still contain unvisited
          entries from an older pass. Do not retain pointers to batches that
          may expire while this partially completed plan appears current. }
        FPlans.Clear;
        Inc(CharacterInstanceFallbacks);ExpandOrdinary(Shapes);
      end;
    end;
  finally Scratch.Free end;
end;

initialization
  UseNegativeBindingMemos:=GetEnvironmentVariable('REZVIVO_INSTANCE_NEGATIVE_BINDING_MEMO')<>'0';
  UseCharacterInstancing:=GetEnvironmentVariable('REZVIVO_CHARACTER_INSTANCING')<>'0';
  UseCharacterResidentParameters:=GetEnvironmentVariable('REZVIVO_CHARACTER_RESIDENT_PARAMETERS')<>'0';
  UseCharacterPreparedBatches:=GetEnvironmentVariable('REZVIVO_CHARACTER_PREPARED_BATCHES')<>'0';
  UseCharacterLightRows:=GetEnvironmentVariable('REZVIVO_CHARACTER_LIGHT_ROWS')<>'0';
  UseCharacterLightRowCache:=GetEnvironmentVariable('REZVIVO_CHARACTER_LIGHT_ROW_CACHE')<>'0';
  UseCharacterDrawUploadCache:=GetEnvironmentVariable('REZVIVO_CHARACTER_DRAW_UPLOAD_CACHE')<>'0';
  UseCharacterDeformationCheapShapes:=GetEnvironmentVariable('REZVIVO_CHARACTER_DEFORMATION_POLICY')='all';
end.
