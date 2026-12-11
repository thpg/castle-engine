{
  Copyright 2003-2024 Michalis Kamburelis.

  This file is part of "Castle Game Engine".

  "Castle Game Engine" is free software; see the file COPYING.md,
  included in this distribution, for details about the copyright.

  "Castle Game Engine" is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.

  ----------------------------------------------------------------------------
}

{ Render shapes, possibly coming from different TCastleScene instances. }
unit CastleInternalShapesRenderer;

{$I castleconf.inc}

interface

uses CastleVectors, CastleSceneInternalShape, CastleRenderOptions,
  CastleInternalOcclusionCulling, CastleSceneInternalBlending,
  CastleInternalBatchShapes, CastleInternalRenderer, CastleTransform,
  X3DNodes, CastleShapes, CastleUtils, CastleRenderInstance;

type
  TCollectedShapeFilter = function(const Shape: TShape): Boolean of object;
  { Collected information how to call TRenderEvent. }
  TCollectedRenderEvent = record
    Event: TRenderEvent;
    Transformation: TTransformation;
  end;

  { List of @link(TCollectedRenderEvent). }
  TRenderEventList = class({$ifdef FPC}specialize{$endif} TStructList<TCollectedRenderEvent>)
    procedure ExecuteAll(const PassParams: TRenderOnePassParams);
  end;

  { Collect shapes, possibly coming from different TCastleScene instances,
    to render them together using TShapesRenderer. }
  TShapesCollector = class
  private
    FCollected: TCollectedShapeList;
    FPool: TCollectedShapeList;
    FPoolUsed: Integer;
    FOwnsObjects: Boolean;
    FRenderEvents: TRenderEventList; //< may be nil, treat like empty
    function Acquire: TCollectedShape;
  public
    { Optional borrowed filter; checked before allocating a collected entry. }
    ShapeFilter: TCollectedShapeFilter;
    WholeObjectFilter: TWholeObjectFilter;
    ConfirmHiddenGroup: TWholeObjectFilter;
    { A specialised pass may express its complete shape predicate through
      whole-object categories and bounds. Other collection paths still
      apply ShapeFilter to individual meshes. }
    WholeObjectCategory: String;
    WholeObjectHandlesShapeFilter: Boolean;
    { Optional owning collector for a later transparent pass. Redirect only
      native blended shapes, retaining their exact matrices and render options.
      The caller restores this pointer before any nested depth capture. }
    DeferredBlending: TShapesCollector;
    constructor Create(const OwnsObjects: Boolean);
    destructor Destroy; override;

    { Add a shape to render.
      See TCollectedShape for the meaning of all the parameters. }
    procedure Add(const Shape: TGLShape; const RenderOptions: TCastleRenderOptions;
      const SceneTransform: TMatrix4; const SceneTransformDynamic: Boolean;
      const DepthRange: TDepthRange;
      const ShadowVolumesReceiver: Boolean;
      const ShadowCatcher: Boolean = false;
      const InstanceValues: ICastleRenderInstance = nil; const ShapeAlreadyFiltered: Boolean = False);

    { One opaque actor submission. Packet must retain Template's owner.
      Template selects a stable LOD/appearance set; unsupported passes expand
      through the same ordinary shape renderer, without changing visibility. }
    procedure AddInstanceTemplate(const Template:TCastleInstanceTemplate;
      const RenderOptions:TCastleRenderOptions;const SceneTransform:TMatrix4;
      const DepthRange:TDepthRange;const ShadowVolumesReceiver,ShadowCatcher:Boolean;
      const InstanceValues:ICastleRenderInstance);

    { Add all shapes from Source that pass the filters.
      Also add all collected render events (added to Source by AddRenderEvent).
      FilterOnlyShadowCatchers / FilterExcludeShadowCatchers select or skip
      shapes marked as dedicated shadow catchers (depth prepass / lit pass). }
    procedure AddFiltered(const Source: TShapesCollector;
      const FilterTransparent: TBooleanSet;
      const FilterShadowVolumesReceivers: TBooleanSet;
      const FilterOnlyShadowCatchers: Boolean = false;
      const FilterExcludeShadowCatchers: Boolean = false);

    { Clear shapes to render. }
    procedure Clear;

    { Add a custom rendering event.
      @seealso TRenderParams.AddRenderEvent. }
    procedure AddRenderEvent(const Transformation: TTransformation;
      const RenderEvent: TRenderEvent);
  end;

  { Render collected shapes.
    Applies cross-scene shape optimizations and features,
    like dynamic batching (so shapes from different TCastleScene instances
    may be batched too),
    and sorting shapes for blending (so shapes from different TCastleScene instances
    are sorted with each other). }
  TShapesRenderer = class
  strict private
    FOcclusionCullingRenderer: TOcclusionCullingRenderer;
    FDeferredOcclusion: TCollectedShapeList;
    FBlendingRenderer: TBlendingRenderer;
    FRenderer: TRenderer;
    FBatching: TBatchShapes;
    FInstanceBatches:TObject;
    FStaticFrame,FStaticBatches,FStaticColorBatches:TObject;
    FStaticCollecting:Boolean;
    FDynamicBatching: Boolean;
    FOcclusionCulling: Boolean;
    FOcclusionSort, FBlendingSort: TShapeSortNoAuto;
    FOnCustomShapeSort: TShapeSortEvent;

    { Checks we need DynamicBatching and we don't use occlusion culling. }
    function EffectiveDynamicBatching: Boolean;

    { Checks we need occlusion culling, and GPU has capability for it. }
    function EffectiveOcclusionCulling: Boolean;

    { Created on demand TBatchShapes instance.
      Use only if EffectiveDynamicBatching to not create needlessly. }
    function Batching: TBatchShapes;

    { Like LightRender, additionally turn off lights that are not
      supposed to light in the shadow (for shadow volumes).
      This simply turns LightOn to @false if the light has
      shadowVolumes = TRUE (see
      [https://castle-engine.io/x3d_extensions.php#section_ext_shadows]).

      It's useful to pass this as LightRenderEvent to @link(Render)
      when you use shadow algorithm that requires
      you to make a first pass rendering the scene all shadowed. }
    procedure LightRenderDisableShadowVolumeCastingLights(const Shape: TShape;
      const Light: TLightInstance;
      const IsGlobalLight: Boolean; var LightOn: boolean);

    { Turn off global lights that are duplicated in current scene.
      This way we render our own lights through SceneLights at each shape,
      not through GlobalLights,
      and so they work regardless of TCastleScene.CastGlobalLights
      and RenderOptions.ReceiveGlobalLights,
      and are controled by RenderOptions.ReceiveSceneLights. }
    procedure LightRender(const Shape: TShape;
      const Light: TLightInstance;
      const IsGlobalLight: Boolean; var LightOn: boolean);

    procedure SetOcclusionCulling(const Value: Boolean);

    procedure RenderShape_NoTests(
      const CollectedShape: TCollectedShape;
      const Params: TRenderParams; const PassParams: TRenderOnePassParams);
    procedure RenderShape_OcclusionTests(
      const CollectedShape: TCollectedShape;
      const Params: TRenderParams; const PassParams: TRenderOnePassParams);
    procedure RenderStaticBatches(const Params:TRenderParams;
      const PassParams:TRenderOnePassParams);
  public
    constructor Create;
    destructor Destroy; override;
    procedure PrepareGroupCollection(const Params: TRenderParams; const Collector: TShapesCollector);

    procedure PrepareResources;
    procedure GLContextClose;

    { Shapes can use this to make a "dummy render" to prepare
      for future rendering. }
    property Renderer: TRenderer read FRenderer;

    { Render all given shapes.

      Note: Params.Transformation may be ignored by this routine.
      They should be set to indicate identity.
      They are meaningless here: we have scene transformation in each collected
      shape.
      Same for Params.DepthRange (we follow this on shape now),

      TODO: Make sure they are ignored, assert they are identity.

      TODO: This should not take TRenderParams, and rename:
      - TRenderParams -> TCollectShapesParams
      - TRenderOnePassParams -> TRenderShapesParams
      Transformation:TTransformation should be only in TCollectShapesParams,
      thus it will be obvious that it's not used here. }
    procedure Render(const Shapes: TShapesCollector;
      const Params: TRenderParams; const PassParams: TRenderOnePassParams);

    { Combine (right before rendering) multiple shapes with a similar appearance into one.
      This can drastically reduce the number of "draw calls",
      making rendering much faster. }
    property DynamicBatching: Boolean
      read FDynamicBatching write FDynamicBatching default false;

    { Use the occlusion culling to optimize the rendering.
      The shapes obscured by other shapes will not be rendered.
      This makes sense when in your view, many shapes are typically obscured by others.

      See the https://castle-engine.io/occlusion_culling
      for details how does this work.

      This is ignored if GPU doesn't support the necessary functionality
      (@link(TGLFeatures.OcclusionQuery)). }
    property OcclusionCulling: boolean
      read FOcclusionCulling write SetOcclusionCulling default false;

    { Sort the opaque shapes when rendering, from front to back.
      @seealso TCastleViewport.OcclusionSort }
    property OcclusionSort: TShapeSortNoAuto
      read FOcclusionSort write FOcclusionSort default sortNone;

    { Sort the blending (partially-transparent) shapes when rendering,
      from back to front.
      @seealso TCastleViewport.BlendingSort }
    property BlendingSort: TShapeSortNoAuto
      read FBlendingSort write FBlendingSort default sortNone;

    { Used to sort shapes, if @link(TCastleViewport.BlendingSort) or
      @link(TCastleViewport.OcclusionSort) indicate sortCustom.
      @seealso TCastleViewport.OnCustomShapeSort }
    property OnCustomShapeSort: TShapeSortEvent
      read FOnCustomShapeSort write FOnCustomShapeSort;
  end;

var
  CollectorDiagnostics:Boolean=false;
  CollectorAllocated,CollectorReused,CollectorClears:QWord;
  CollectedFilterCalls,CollectedFilterInputShapes,CollectedFilterAcceptedShapes:QWord;

implementation

uses SysUtils,
  {$ifdef OpenGLES} CastleGLES, {$else} CastleGL, {$endif}
  CastleScene, CastleGLUtils, CastleRenderContext, CastleColors, CastleImages,
  X3DCameraUtils, CastleTimeUtils, CastleInstanceBatches, CastleInstanceParameters,
  CastleRendererInternalShader, CastleLog, CastleStaticInstancePackets,
  CastleInternalResourceWarmup;

{ TRenderEventList ---------------------------------------------------------- }

procedure TRenderEventList.ExecuteAll(const PassParams: TRenderOnePassParams);
var
  I: Integer;
begin
  for I := 0 to Count - 1 do
    L[I].Event(L[I].Transformation, PassParams);
end;

{ TShapesCollector ----------------------------------------------------------- }

constructor TShapesCollector.Create(const OwnsObjects: Boolean);
begin
  inherited Create;
  FOwnsObjects := OwnsObjects and (GetEnvironmentVariable('REZVIVO_LEGACY_COLLECTOR_ALLOC')<>'1');
  FCollected := TCollectedShapeList.Create(OwnsObjects and not FOwnsObjects);
  if FOwnsObjects then FPool := TCollectedShapeList.Create(true);
end;

destructor TShapesCollector.Destroy;
begin
  FreeAndNil(FCollected);
  FreeAndNil(FPool);
  FreeAndNil(FRenderEvents);
  inherited;
end;

procedure TShapesCollector.Clear;
var I: Integer;
begin
  { Pooled entries outlive frames. Release instance/assets when the owner is
    cleared; filtered collectors only borrow entries and must not touch them. }
  if FOwnsObjects then
    for I := 0 to FPoolUsed - 1 do
    begin
      FPool[I].InstanceValues := nil;
      FPool[I].InstanceTemplate := nil;
      FPool[I].Shape := nil;
      FPool[I].RenderOptions := nil;
    end;
  if CollectorDiagnostics then Inc(CollectorClears);
  FCollected.ClearKeepCapacity;
  FPoolUsed := 0;
  if FRenderEvents <> nil then
    FRenderEvents.Clear;
end;

function TShapesCollector.Acquire: TCollectedShape;
begin
  { Only the owning collector holds reusable entries. Filtered views borrow
    them and cannot recycle/free them; deferred blending allocates in its
    own owner from the outset, so clearing the source cannot overwrite it. }
  if not FOwnsObjects then begin
    if CollectorDiagnostics then Inc(CollectorAllocated);
    Exit(TCollectedShape.Create);
  end;
  if FPoolUsed = FPool.Count then begin
    FPool.Add(TCollectedShape.Create);
    if CollectorDiagnostics then Inc(CollectorAllocated);
  end else if CollectorDiagnostics then Inc(CollectorReused);
  Result := FPool[FPoolUsed];
  Inc(FPoolUsed);
end;

procedure TShapesCollector.Add(const Shape: TGLShape;
  const RenderOptions: TCastleRenderOptions;
  const SceneTransform: TMatrix4;
  const SceneTransformDynamic: Boolean;
  const DepthRange: TDepthRange;
  const ShadowVolumesReceiver: Boolean;
  const ShadowCatcher: Boolean;
  const InstanceValues: ICastleRenderInstance; const ShapeAlreadyFiltered: Boolean);
var
  NewCollected: TCollectedShape;
  Owner: TShapesCollector;
begin
  if not ShapeAlreadyFiltered and Assigned(ShapeFilter) and not ShapeFilter(Shape) then Exit;
  Owner := Self;
  if (DeferredBlending <> nil) and RenderOptions.Blending and
     (RenderOptions.Mode <> rmSolidColor) and (Shape.AlphaChannel = acBlending) then
    Owner := DeferredBlending;
  NewCollected := Owner.Acquire;
  NewCollected.InstanceTemplate := nil;
  NewCollected.Shape := Shape;
  NewCollected.RenderOptions := RenderOptions;
  NewCollected.SceneTransform := SceneTransform;
  NewCollected.SceneTransformDynamic := SceneTransformDynamic;
  NewCollected.DepthRange := DepthRange;
  NewCollected.ShadowVolumesReceiver := ShadowVolumesReceiver;
  NewCollected.ShadowCatcher := ShadowCatcher;
  NewCollected.InstanceValues := InstanceValues;
  Owner.FCollected.Add(NewCollected);
end;

procedure TShapesCollector.AddInstanceTemplate(const Template:TCastleInstanceTemplate;
  const RenderOptions:TCastleRenderOptions;const SceneTransform:TMatrix4;
  const DepthRange:TDepthRange;const ShadowVolumesReceiver,ShadowCatcher:Boolean;
  const InstanceValues:ICastleRenderInstance);
var I:Integer;C:TCollectedShape;S:TGLShape;Simple:Boolean;
begin
  if(Template=nil)or(Template.Count=0)then Exit;
  if InstanceValues=nil then raise EArgumentException.Create('Template requires retained instance packet');
  Simple:=not Assigned(ShapeFilter)and not(RenderOptions.Blending and
    (RenderOptions.Mode<>rmSolidColor)and Template.HasBlending);
  Template.PrepareResources;
  if not Simple then begin
    for I:=0 to Template.Count-1 do Add(Template[I],RenderOptions,SceneTransform,
      True,DepthRange,ShadowVolumesReceiver,ShadowCatcher,InstanceValues);
    Exit;
  end;
  C:=Acquire;C.InstanceTemplate:=Template;C.Shape:=Template[0];
  C.RenderOptions:=RenderOptions;C.SceneTransform:=SceneTransform;
  C.SceneTransformDynamic:=True;C.DepthRange:=DepthRange;
  C.ShadowVolumesReceiver:=ShadowVolumesReceiver;C.ShadowCatcher:=ShadowCatcher;
  C.InstanceValues:=InstanceValues;FCollected.Add(C);
end;

procedure TShapesCollector.AddFiltered(const Source: TShapesCollector;
  const FilterTransparent: TBooleanSet;
  const FilterShadowVolumesReceivers: TBooleanSet;
  const FilterOnlyShadowCatchers: Boolean;
  const FilterExcludeShadowCatchers: Boolean);
var
  PreviousCount: Integer;
  ProfileStarted: TTimerResult;
begin
  if ProfileSharedEffects then begin
    ProfileStarted := Timer;
    Inc(CollectedFilterCalls);
    Inc(CollectedFilterInputShapes,Source.FCollected.Count);
  end;
  PreviousCount:=FCollected.Count;
  FCollected.AppendFiltered(Source.FCollected,FilterTransparent,
    FilterShadowVolumesReceivers,FilterOnlyShadowCatchers,FilterExcludeShadowCatchers);
  if ProfileSharedEffects then
    Inc(CollectedFilterAcceptedShapes,FCollected.Count-PreviousCount);

  if Source.FRenderEvents <> nil then
  begin
    if FRenderEvents = nil then
      FRenderEvents := TRenderEventList.Create;
    FRenderEvents.Clear;
    FRenderEvents.AddRange(Source.FRenderEvents);
  end else
    if FRenderEvents <> nil then FRenderEvents.Clear;
  if ProfileSharedEffects then CollectedFilterSeconds := CollectedFilterSeconds +
    TimerSeconds(Timer, ProfileStarted);
end;

procedure TShapesCollector.AddRenderEvent(const Transformation: TTransformation;
  const RenderEvent: TRenderEvent);
var
  CollectedRenderEvent: TCollectedRenderEvent;
begin
  if FRenderEvents = nil then
    FRenderEvents := TRenderEventList.Create;
  CollectedRenderEvent.Event := RenderEvent;
  CollectedRenderEvent.Transformation := Transformation;
  FRenderEvents.Add(CollectedRenderEvent);
end;

{ TShapesRenderer ----------------------------------------------------------- }

constructor TShapesRenderer.Create;
begin
  inherited;
  FOcclusionCullingRenderer := TOcclusionCullingRenderer.Create;
  FBlendingRenderer := TBlendingRenderer.Create;
  FRenderer := TRenderer.Create(nil);
  FOcclusionSort := sortNone;
  FBlendingSort := sortNone;
end;

destructor TShapesRenderer.Destroy;
begin
  FreeAndNil(FStaticBatches);
  FreeAndNil(FStaticColorBatches);
  FreeAndNil(FStaticFrame);
  FreeAndNil(FDeferredOcclusion);
  FreeAndNil(FInstanceBatches);
  FreeAndNil(FOcclusionCullingRenderer);
  FreeAndNil(FBlendingRenderer);
  FreeAndNil(FRenderer);
  FreeAndNil(FBatching);
  inherited;
end;

procedure TShapesRenderer.PrepareResources;

  { Call TGLShape.PrepareResources for shapes in "batching pool". }
  procedure BatchingShapesPrepareResources;
  var
    I: Integer;
    DummyRenderOptions: TCastleRenderOptions;
    NeedsRenderOptions: Boolean;
  begin
    // TODO: should not be required here?
    DummyRenderOptions := TCastleRenderOptions.Create(nil);
    try
      for I := 0 to Batching.PoolShapesCount - 1 do
      begin
        Assert(Batching.PoolShapes[I] <> nil);
        NeedsRenderOptions := Batching.PoolShapes[I].OverrideRenderOptions = nil;
        { We need to set OverrideRenderOptions,
          otherwise the PoolShapes[I] would not have any RenderOptions
          instance, which is necessary to be prepared. }
        if NeedsRenderOptions then
          Batching.PoolShapes[I].OverrideRenderOptions := DummyRenderOptions;
        Batching.PoolShapes[I].PrepareResources;
        if NeedsRenderOptions then
          Batching.PoolShapes[I].OverrideRenderOptions := nil;
      end;
    finally FreeAndNil(DummyRenderOptions) end;
  end;

  { Simulate rendering for shapes in "batching pool". }
  procedure BatchingShapesRender;
  var
    I: Integer;
    DummyStatistics: TRenderStatistics;
    DummyCamera: TRenderingCamera;
    DummyRenderOptions: TCastleRenderOptions;
    SavedRenderMode: TRenderer.TRenderMode;
    Shape: TGLShape;
  begin
    // TODO: should not be required for rendering here?
    DummyRenderOptions := TCastleRenderOptions.Create(nil);
    try
      SavedRenderMode := Renderer.RenderMode;
      Renderer.RenderMode := rmPrepareRenderSelf;

      DummyCamera := TRenderingCamera.Create;
      try
        DummyCamera.FromViewVectors(DefaultX3DCameraView, TMatrix4.Identity);

        Renderer.RenderBegin(nil, DummyCamera, nil, 0, 0, 0, @DummyStatistics);

        for I := 0 to Batching.PoolShapesCount - 1 do
        begin
          Shape := Batching.PoolShapes[I];
          TGLShape(Shape).Fog := nil;
          Renderer.RenderShape(TGLShape(Shape), DummyRenderOptions,
            TMatrix4.Identity, false, drFull);
        end;

        Renderer.RenderEnd;
      finally FreeAndNil(DummyCamera) end;

      Renderer.RenderMode := SavedRenderMode; // restore Renderer.RenderMode
    finally FreeAndNil(DummyRenderOptions) end;
  end;

begin
  if EffectiveDynamicBatching then
  begin
    BatchingShapesPrepareResources;
    BatchingShapesRender;
  end;
end;

procedure TShapesRenderer.GLContextClose;
begin
  FStaticCollecting:=False;
  if FStaticBatches<>nil then TInstanceBatches(FStaticBatches).GLContextClose;
  if FStaticColorBatches<>nil then TInstanceBatches(FStaticColorBatches).GLContextClose;
  if FStaticFrame<>nil then TStaticInstanceFrame(FStaticFrame).Clear;
  if FInstanceBatches<>nil then TInstanceBatches(FInstanceBatches).GLContextClose;
  if FOcclusionCullingRenderer <> nil then
    FOcclusionCullingRenderer.Utils.GLContextClose;

  if FBatching <> nil then
    FBatching.GLContextClose;

  if FRenderer <> nil then
    FRenderer.GLContextClose;
end;

function TShapesRenderer.Batching: TBatchShapes;
begin
  if FBatching = nil then
    FBatching := TBatchShapes.Create;
  Result := FBatching;
end;

procedure TShapesRenderer.LightRenderDisableShadowVolumeCastingLights(const Shape: TShape;
  const Light: TLightInstance;
  const IsGlobalLight: Boolean; var LightOn: boolean);
begin
  if Light.Node.FdShadowVolumes.Value then
    LightOn := false;
  LightRender(Shape, Light, IsGlobalLight, LightOn);
end;

procedure TShapesRenderer.LightRender(const Shape: TShape;
  const Light: TLightInstance;
  const IsGlobalLight: Boolean; var LightOn: boolean);
begin
  if IsGlobalLight and
      (*Do not filter out headlight nodes, even if they belong to current scene.
        Headlight nodes are always considered "global lights" and are not present
        on our GlobalLights list, so we don't want to filter them out here.

        Testcase: castle-game, with "Tower" level that defines in basic_castle_final.x3dv
        headlight like this:

          NavigationInfo {
            headlight TRUE
            headlightNode DirectionalLight {
              ...
            }
          }
      *)
      (not Light.Node.InternalHeadlight) and
      (Light.Node.Scene = Shape.ParentScene) then
    LightOn := false;
end;

procedure TShapesRenderer.RenderShape_NoTests(
  const CollectedShape: TCollectedShape;
  const Params: TRenderParams; const PassParams: TRenderOnePassParams);
var
  RenderOptions: TCastleRenderOptions; //< a shortcut for CollectedShape.RenderOptions
  Shape: TGLShape; //< a shortcut for CollectedShape.Shape
  SavedInstance: ICastleRenderInstance;
  Gpu:ICastleInstanceGpuParameters;
  InstancePrepare:ICastleRenderInstancePrepare;
  InstanceFeedback:ICastleRenderInstanceFeedback;
  DrawCallsBefore:QWord;
  PrepareStarted:TTimerResult;

  procedure RenderNormal;
  var
    DepthRange: TDepthRange;
    SavedChannels: TColorChannels;
  begin
    { Shadow maps require normal DepthRange,
      don't mess with DepthRange in case when we render shadow maps. }
    if Params.RenderingCamera.Target in [rtShadowMap, rtVarianceShadowMap] then
      DepthRange := drFull
    else
      DepthRange := CollectedShape.DepthRange;

    { PATCH (Vatokat): depth-only pass — mask color writes per shape. The
      renderer reapplies RenderOptions.InternalColorChannels for every shape
      (castleinternalrenderer_renderer.inc), so a global RenderContext mask
      would be overridden; swapping the shape's own channels works. }
    if PassParams.OnlyDepth then
    begin
      SavedChannels := RenderOptions.InternalColorChannels;
      RenderOptions.InternalColorChannels := [];
      try
        Renderer.RenderShape(Shape, RenderOptions,
          CollectedShape.SceneTransform,
          CollectedShape.SceneTransformDynamic,
          DepthRange);
      finally
        { An optional instance shader may reject this batch. Its ordinary
          fallback and later colour passes must retain the original mask. }
        RenderOptions.InternalColorChannels := SavedChannels;
      end;
    end else
      Renderer.RenderShape(Shape, RenderOptions,
        CollectedShape.SceneTransform,
        CollectedShape.SceneTransformDynamic,
        DepthRange);
  end;

  procedure RenderWireframe(UseWireframeColor: boolean);
  var
    SavedMode: TRenderingMode;
    SavedSolidColor: TCastleColorRGB;
  begin
    {$ifndef OpenGLES} // TODO-es For OpenGLES, wireframe must be done differently
    glPolygonMode(GL_FRONT_AND_BACK, GL_LINE);
    {$endif}

    if UseWireframeColor then
    begin
      SavedMode := RenderOptions.Mode;
      SavedSolidColor := RenderOptions.SolidColor;
      RenderOptions.Mode := rmSolidColor;
      RenderOptions.SolidColor := RenderOptions.WireframeColor;

      RenderNormal;

      RenderOptions.Mode := SavedMode;
      RenderOptions.SolidColor := SavedSolidColor;
    end else
    begin
      RenderNormal;
    end;

    { We restore by just assuming that default mode is GL_FILL.
      Nothing else in CGE changes glPolygonMode for now, so this is trivially true.

      This way we avoid using glPushAttrib / glPopAttrib to save state.
      They are

      1. deprecated,
      2. using them would break RenderContext state knowledge, causing problems later.

         Testcase:
         - in CGE editor,
         - activate shadow volumes on 1 light,
         - add 2nd light, not casting shadows (maybe not needed to reproduce),
         - make plane larger 100x100 (maybe not needed to reproduce),
         - add sphere and box,
         - add on them sphere and box collider,
         - activate "Physics -> Show Colliders".

         Using glPushAttrib / glPopAttrib would break rendering, making some
         objects weirdly wireframe depending on what was last hovered-over
         with a mouse in editor.  }

    {$ifndef OpenGLES} // TODO-es For OpenGLES, wireframe must be done differently
    glPolygonMode(GL_FRONT_AND_BACK, GL_FILL);
    {$endif}
  end;

  { Render taking RenderOptions.WireframeEffect into account.
    Also controls Renderer.WireframePass,
    this way shaders for non-wireframe and wireframe can coexist,
    which avoids FPS drops e.g. at weSilhouette rendering a single 3D model
    (which would otherwise recreate all shaders in all frames). }
  procedure RenderWithWireframeEffect;
  var
    WireframeEffect: TWireframeEffect;
    SavedPolygonOffset: TPolygonOffset;
  begin
    WireframeEffect := RenderOptions.WireframeEffect;
    if InternalForceWireframe <> weNormal then
    begin
      { Do not allow InternalForceWireframe to fill (make non-wireframe) polygons
        that were supposed to be wireframe. This would look weird, e.g. some wireframe
        gizmos would become filled. }
      if not ( (WireframeEffect = weWireframeOnly) and
               (InternalForceWireframe = weSolidWireframe) ) then
        WireframeEffect := InternalForceWireframe;
    end;
    case WireframeEffect of
      weNormal:
        begin
          Renderer.WireframePass := 0;
          RenderNormal;
        end;
      weWireframeOnly:
        begin
          Renderer.WireframePass := 1;
          RenderWireframe(RenderOptions.Mode = rmSolidColor);
        end;
      weSolidWireframe:
        begin
          Renderer.WireframePass := 0;
          SavedPolygonOffset := RenderContext.PolygonOffset;
          RenderContext.PolygonOffsetEnable(RenderOptions.SolidWireframeScale, RenderOptions.SolidWireframeBias);
          RenderNormal;
          RenderContext.PolygonOffset := SavedPolygonOffset;

          Renderer.WireframePass := 1;
          RenderWireframe(true);
        end;
      weSilhouette:
        begin
          Renderer.WireframePass := 0;
          RenderNormal;

          Renderer.WireframePass := 1;
          SavedPolygonOffset := RenderContext.PolygonOffset;
          RenderContext.PolygonOffsetEnable(RenderOptions.SilhouetteScale, RenderOptions.SilhouetteBias);

          (* Old idea, may be resurrected one day:

          { rmSolidColor still does backface culling.
            This is very good in this case. When rmSolidColor and weSilhouette,
            and objects are solid (so backface culling is used) we can
            significantly improve the effect by reverting glFrontFace,
            this way we will cull *front* faces. This will not be noticed
            in case of rmSolidColor will single solid color, and it will
            improve the silhouette look, since front-face edges will not be
            rendered at all (no need to even hide them by glPolygonOffset,
            which is somewhat sloppy).

            TODO: this is probably incorrect now, that some meshes
            may have FrontFaceCcw = false.
            What we really would like to is to negate the FrontFaceCcw
            interpretation inside this RenderWireframe call.
          }
          if RenderOptions.Mode = rmSolidColor then
            glFrontFace(GL_CW);
          *)

          RenderWireframe(true);
          RenderContext.PolygonOffset := SavedPolygonOffset;
        end;
      {$ifndef COMPILER_CASE_ANALYSIS}
      else raise EInternalError.Create('Render: RenderOptions.WireframeEffect ?');
      {$endif}
    end;
  end;

begin
  if Params.InternalPass = 0 then
  begin
    Inc(Params.Statistics.ShapesRendered);
    if PassParams.UsingBlending then
      Inc(Params.Statistics.ShapesRenderedBlending);
  end;

  Shape := CollectedShape.Shape;
  RenderOptions := CollectedShape.RenderOptions;

  // OcclusionBoxStateEnd will do nothing if OcclusionCulling = false
  FOcclusionCullingRenderer.Utils.OcclusionBoxStateEnd(false);

  FBlendingRenderer.BeforeRenderShape(Shape, RenderOptions);

  SavedInstance := Renderer.InstanceValues;
  Renderer.InstanceValues := CollectedShape.InstanceValues;
  if(Renderer.InstanceBatch=nil)and(Shape.State.Skin<>nil)and
    (Shape.State.Skin.FdJoints.Count>1)and
    Supports(Renderer.InstanceValues,ICastleInstanceGpuParameters,Gpu)and
    (Gpu.GpuProducer<>nil)and(Gpu.CpuFallback<>nil)then
    Renderer.InstanceValues:=Gpu.CpuFallback;
  try
    if(Renderer.InstanceBatch=nil)and
      Supports(Renderer.InstanceValues,ICastleRenderInstancePrepare,InstancePrepare)then
    begin
      if ProfileSharedEffects then begin
        PrepareStarted:=Timer; Inc(InstancePrepareCalls);
      end;
      InstancePrepare.PrepareOrdinaryRender;
      if ProfileSharedEffects then
        InstancePrepareSeconds:=InstancePrepareSeconds+TimerSeconds(Timer,PrepareStarted);
    end;
    DrawCallsBefore:=Params.Statistics.DrawCalls;
    RenderWithWireframeEffect;
    { Report against the collected packet even if its last complete CPU pose
      was needed for this draw. Rigid attachments already have current CPU
      transforms and deliberately do not switch to that older palette. }
    if(Params.Statistics.DrawCalls>DrawCallsBefore)and
      (Renderer.InstanceBatch=nil)and(Shape.State.Skin<>nil)and
      (Shape.State.Skin.FdJoints.Count>1)and
      Supports(CollectedShape.InstanceValues,ICastleRenderInstanceFeedback,InstanceFeedback)then
      InstanceFeedback.InstanceShapeRendered(Shape,False);
  finally
    Renderer.InstanceValues := SavedInstance;
  end;
end;

procedure TShapesRenderer.RenderShape_OcclusionTests(
  const CollectedShape: TCollectedShape;
  const Params: TRenderParams; const PassParams: TRenderOnePassParams);
var NativeOcclusion,Visible,HasGroup,WholeObject:Boolean;
begin
  { About "Params.RenderingCamera.Target = rtScreen" below:

    We do not make occlusion query when rendering to something else
    than screen (like shadow map or cube map environment for mirror).
    Such views are drastically different from normal camera view,
    so the whole idea that "what is visible in this frame is similar
    to what was visible in previous frame" breaks down there.

    TODO: In the future, this could be solved nicer, by having separate
    occlusion query states for different views. But this isn't easy
    to implement, as occlusion query state is part of TShape and
    octree nodes (for hierarchical occ query), so all these things
    should have a map "target->oq state" for various rendering targets. }

  NativeOcclusion:=EffectiveOcclusionCulling and (CollectedShape.InstanceValues = nil) and
      { REZVIVO: scene-local opt-out also skips stale query results.
        GPU skinning cannot use the rest-pose box for visibility recovery. }
      ((not (CollectedShape.Shape.ParentScene is TCastleScene)) or
       TCastleScene(CollectedShape.Shape.ParentScene).SceneOcclusionCulling) and
      (Params.RenderingCamera.Target = rtScreen);

  { Decide visibility before inspecting materials, lights and bindings for
    static instancing. A hidden complete car may contain dozens of parts;
    none needs those checks. Preserve individual queries for ordinary
    spatial groups, whose positive box does not prove a member visible. }
  HasGroup:=False;
  WholeObject:=False;
  if NativeOcclusion and FStaticCollecting then
  begin
    HasGroup:=FOcclusionCullingRenderer.SelectStaticBatch(
      CollectedShape,Params,PassParams,Visible,WholeObject);
    if HasGroup and not Visible then Exit;
  end;
  if FStaticCollecting and (not NativeOcclusion or HasGroup)then
  begin
    { Add validates eligibility itself; do not repeat Accepts for every
      surviving part. }
    if TStaticInstanceFrame(FStaticFrame).Add(CollectedShape)then Exit;
    { No conservative group, unsupported binding, or cold resources: retain
      the original query and draw. Never enqueue inside a live shape query. }
  end;
  if HasGroup and WholeObject then
  begin
    { The complete-object test also covers glass. Do not look it up and
      evaluate it again in Render after the conservative decision above. }
    RenderShape_NoTests(CollectedShape,Params,PassParams);
    Exit;
  end;
  if NativeOcclusion then
  begin
    FOcclusionCullingRenderer.Render(CollectedShape, Params, PassParams,
      {$ifdef FPC}@{$endif} RenderShape_NoTests);
  end else
    RenderShape_NoTests(CollectedShape, Params, PassParams);
end;

procedure TShapesRenderer.RenderStaticBatches(const Params:TRenderParams;
  const PassParams:TRenderOnePassParams);
var Frame:TStaticInstanceFrame;
  procedure Submit(Instances:TInstanceBatches;BatchShapes:TCollectedShapeList;Colored:Boolean);
var C,Fallback:TCollectedShape;B:TInstanceDrawBatch;I:Integer;
  Stage:TTimerResult;
begin
  Fallback:=TCollectedShape.Create;
  try
    Instances.DisableShadowVolumeCastingLights:=PassParams.DisableShadowVolumeCastingLights;
    if ProfileSharedEffects then Stage:=Timer;
    try
      if Colored then Instances.BuildRigidColors(BatchShapes,Params.RenderingCamera.CurrentMatrix)
      else Instances.Build(BatchShapes,Params.RenderingCamera.CurrentMatrix);
    finally
      if ProfileSharedEffects then StaticInstanceBuildSeconds:=
        StaticInstanceBuildSeconds+TimerSeconds(Timer,Stage);
    end;
    if ProfileSharedEffects then Stage:=Timer;
    try
    for C in Instances.RenderShapes do begin
      B:=Instances.Group(C);
      if B=nil then begin
        RenderShape_NoTests(C,Params,PassParams);Continue;
      end;
      if B.Rendered then Continue;
      Renderer.InstanceBatch:=B;
      try
        try
          RenderShape_NoTests(C,Params,PassParams);
          B.Rendered:=True;
          if B.Submitted then Inc(StaticInstanceBatchesDrawn);
          if Params.InternalPass=0 then Inc(Params.Statistics.ShapesRendered,B.Count-1);
        except
          on E:EInstanceBatchUnsupported do begin
            B.Rejected:=True;Inc(StaticInstanceFallbacks);
            for I:=0 to B.Count-1 do B.Items[I].Shape.StaticInstanceRejected:=True;
            WritelnLog('Static instances','Native fallback: '+E.Message);
          end;
        end;
      finally Renderer.InstanceBatch:=nil end;
      if B.Rendered then Continue;
      Instances.EndDeformationRun(False);
      for I:=0 to B.Count-1 do begin
        B.CopyItem(I,Fallback);RenderShape_NoTests(Fallback,Params,PassParams);
      end;
    end;
    Instances.EndDeformationRun(True);
    finally
      if ProfileSharedEffects then StaticInstanceDrawSeconds:=
        StaticInstanceDrawSeconds+TimerSeconds(Timer,Stage);
    end;
  finally
    Renderer.InstanceBatch:=nil;
    Fallback.Free;
    { Release plans and their packet owners before source scenes can unload.
      GL draw buffers remain allocated for the next pass. }
    if ProfileSharedEffects then Stage:=Timer;
    try
      if Colored then Instances.FinishRigidColors else Instances.ForgetPassBindings;
    finally
      if ProfileSharedEffects then StaticInstanceReleaseSeconds:=
        StaticInstanceReleaseSeconds+TimerSeconds(Timer,Stage);
    end;
  end;
  end;
begin
  FStaticCollecting:=False;
  if FStaticFrame=nil then Exit;
  Frame:=TStaticInstanceFrame(FStaticFrame);
  if Frame.Shapes.Count<>0 then begin
    if FStaticBatches=nil then FStaticBatches:=TInstanceBatches.Create;
    Submit(TInstanceBatches(FStaticBatches),Frame.Shapes,False);
  end;
  if Frame.RigidColors.Count<>0 then begin
    if FStaticColorBatches=nil then FStaticColorBatches:=TInstanceBatches.Create;
    Submit(TInstanceBatches(FStaticColorBatches),Frame.RigidColors,True);
  end;
end;

procedure TShapesRenderer.Render(const Shapes: TShapesCollector;
  const Params: TRenderParams; const PassParams: TRenderOnePassParams);

  procedure BatchingCommit;
  var
    Shape: TCollectedShape;
  begin
    if EffectiveDynamicBatching then
    begin
      Batching.Commit;
      for Shape in Batching.Batched do
      begin
        { Otherwise, shapes from batching FPool
          would never have PrepareResources called.
          Note: Unsure if this is still necessary. }
        Shape.Shape.PrepareResources;

        { Should we call RenderShape_NoTests or RenderShape_OcclusionTests?
          Doesn't matter, we know that occlusion culling is not done when
          batching is used, so RenderShape_OcclusionTests just calls
          RenderShape_NoTests. }
        RenderShape_NoTests(Shape, Params, PassParams);
      end;
      Batching.FreeBatched;
    end;
  end;

var
  LightRenderEvent: TLightRenderEvent;
  CollectedShape: TCollectedShape;
  Batch:TInstanceDrawBatch;
  Instances:TInstanceBatches;
  Light:TLightInstance;
  CanInstance,CanInstanceRigid,LightOn,HasTemplates,HasInstanceValues:Boolean;
  RefreshOcclusionGroups: Boolean;
  OcclusionStage: Integer;
  InstanceParameters:ICastleInstanceParameters;
  InstanceFeedback:ICastleRenderInstanceFeedback;
  InstanceIndex:Integer;
  RenderList:TCollectedShapeList;
  FallbackShape:TCollectedShape;
  ProfileStage:TTimerResult;
begin
  FStaticCollecting:=False;
  if ProfileSharedEffects then ProfileStage:=Timer;
  if Shapes.FRenderEvents <> nil then
    Shapes.FRenderEvents.ExecuteAll(PassParams);
  if ProfileSharedEffects then begin
    ShapeRenderEventsSeconds:=ShapeRenderEventsSeconds+TimerSeconds(Timer,ProfileStage);
    ProfileStage:=Timer;
  end;

  if FInstanceBatches<>nil then
    TInstanceBatches(FInstanceBatches).MaintainFrame(Shapes.FCollected.Count=0);

  // Optimization for common case: Early exit if no Shapes to process
  if Shapes.FCollected.Count = 0 then begin
    if FInstanceBatches<>nil then TInstanceBatches(FInstanceBatches).Clear;
    if ProfileSharedEffects then ShapePassPrefixSeconds:=ShapePassPrefixSeconds+
      TimerSeconds(Timer,ProfileStage);
    Exit;
  end;

  if PassParams.DisableShadowVolumeCastingLights then
    LightRenderEvent := {$ifdef FPC}@{$endif}LightRenderDisableShadowVolumeCastingLights
  else
    LightRenderEvent := {$ifdef FPC}@{$endif}LightRender;

  if EffectiveOcclusionCulling then
  begin
    FOcclusionCullingRenderer.Utils.ProjectionMatrix :=
      RenderContext.ProjectionMatrix;
    FOcclusionCullingRenderer.Utils.CameraMatrix :=
      Params.RenderingCamera.Matrix;
    if Params.RenderingCamera.Target = rtScreen then
      FOcclusionCullingRenderer.BeginView(Params);
  end;

  { Initialize Batching.
    PreserveShapeOrder may be overridden to true below. }
  if EffectiveDynamicBatching then
  begin
    Batching.PreserveShapeOrder := false;
    Assert(Batching.Batched.Count = 0);
  end;

  HasTemplates:=False;HasInstanceValues:=False;
  for CollectedShape in Shapes.FCollected do
  begin
    if CollectedShape.InstanceValues<>nil then HasInstanceValues:=True;
    if CollectedShape.InstanceTemplate<>nil then begin
      HasTemplates:=True;HasInstanceValues:=True;Break;
    end;
  end;
  if ProfileSharedEffects then ShapePassPrefixSeconds:=ShapePassPrefixSeconds+
    TimerSeconds(Timer,ProfileStage);
  FrameProfiler.Start(fmRenderCollectedShapesSort);
  if ProfileSharedEffects then ProfileStage:=Timer;

  if PassParams.UsingBlending then
  begin
    { We'll draw partially transparent objects now,
      only from scenes with RenderOptions.Blending. }

    if EffectiveDynamicBatching then
      Batching.PreserveShapeOrder := true;

    { TODO: The sorting is repeated at every render call.
      This is not optimal,
      we could instead reuse results from sorting in previous render call,
      if everything is still OK (nothing was added/removed from the world,
      order is still OK). }
    if HasTemplates then Shapes.FCollected.OnCustomShapeSort:=nil
    else Shapes.FCollected.OnCustomShapeSort := OnCustomShapeSort;
    Shapes.FCollected.SortBackToFront(
      Params.RenderingCamera.View,
      BlendingSort);

    FBlendingRenderer.RenderBegin;
    { PATCH (Vatokat): allow the shadow volume renderer to write depth even
      in a blending pass (depth-only prepass for transparent receivers). }
    if PassParams.ForceDepthBufferUpdate then
      RenderContext.DepthBufferUpdate := true;
  end else
  begin
    if HasTemplates then Shapes.FCollected.OnCustomShapeSort:=nil
    else Shapes.FCollected.OnCustomShapeSort := OnCustomShapeSort;
    Shapes.FCollected.SortFrontToBack(
      Params.RenderingCamera.View,
      OcclusionSort);
  end;

  FrameProfiler.Stop(fmRenderCollectedShapesSort);
  if ProfileSharedEffects then begin
    CollectedSortSeconds:=CollectedSortSeconds+TimerSeconds(Timer,ProfileStage);
    ProfileStage:=Timer;
  end;

  Instances:=nil;RenderList:=Shapes.FCollected;FallbackShape:=nil;
  CanInstanceRigid:=not PassParams.UsingBlending and
    (InternalForceWireframe=weNormal)and(Renderer.RenderMode=rmRender)and
    not Assigned(OnCustomShapeSort)and
    TInstanceBatches.Supported;
  { A native consumer of posed vertices affects animated packets only.
    Static packets explicitly reject skin, dynamic geometry and placements. }
  CanInstance:=HasInstanceValues and CanInstanceRigid and
    (not RequireDeformedMeshBuffers or ExportInstancePoseRanges);
  { Point/spot radius selection is per shape. Until that selection is part of
    the batch key, retain the exact original renderer for these views. }
  if CanInstance and(Params.GlobalLights<>nil)then
    for Light in TLightInstancesList(Params.GlobalLights)do begin
      if Light.Node=nil then Continue;
      if(Light.Node is TDirectionalLightNode)and(Light.Node.FdEffects.Count=0)then Continue;
      for CollectedShape in Shapes.FCollected do begin
        if(CollectedShape.InstanceValues=nil)or not CollectedShape.RenderOptions.Lighting or
          not CollectedShape.RenderOptions.ReceiveGlobalLights then Continue;
        LightOn:=Light.Node.FdOn.Value;
        { This is the exact internal callback selected above: it removes
          duplicate own-scene lights and disabled shadow-volume lights. Do not
          reject an off/filtered-out light merely because it exists in a list. }
        if Assigned(LightRenderEvent)then LightRenderEvent(CollectedShape.Shape,Light,True,LightOn);
        if LightOn and(not(Light.Node is TDirectionalLightNode)or(Light.Node.FdEffects.Count<>0))then
        begin CanInstance:=False;Break end;
      end;
      if not CanInstance then Break;
    end;
  if CanInstance then begin
    if FInstanceBatches=nil then FInstanceBatches:=TInstanceBatches.Create;
    Instances:=TInstanceBatches(FInstanceBatches);
    Instances.DisableShadowVolumeCastingLights:=PassParams.DisableShadowVolumeCastingLights;
    Instances.Build(Shapes.FCollected,Params.RenderingCamera.CurrentMatrix);
    RenderList:=Instances.RenderShapes;
  end else if HasTemplates then begin
    if FInstanceBatches=nil then FInstanceBatches:=TInstanceBatches.Create;
    Instances:=TInstanceBatches(FInstanceBatches);
    Instances.ExpandOrdinary(Shapes.FCollected);
    RenderList:=Instances.RenderShapes;
  end;

  if HasTemplates and not CanInstance then begin
    RenderList.OnCustomShapeSort:=OnCustomShapeSort;
    if PassParams.UsingBlending then
      RenderList.SortBackToFront(Params.RenderingCamera.View,BlendingSort)
    else RenderList.SortFrontToBack(Params.RenderingCamera.View,OcclusionSort);
  end;

  { Resource warmup intentionally draws only a small native representative.
    Instanced submission bypasses that vertex limit and must not turn a
    camera prewarm into a full static-scene render. }
  FStaticCollecting:=UseStaticInstancing and CanInstanceRigid and
    (not ResourceWarmupActive or PreparingStaticInstanceVariant) and
    not EffectiveDynamicBatching and not PassParams.InsideStencilTest and
    not PassParams.OnlyDepth and(Params.InternalPass=0)and
    (Params.RenderingCamera.Target=rtScreen);
  { Native point/spot selection varies per placement. Keep those views on
    the ordinary renderer until that selection becomes an instance input. }
  if FStaticCollecting and(Params.GlobalLights<>nil)then
    for Light in TLightInstancesList(Params.GlobalLights)do
      if(Light.Node<>nil)and Light.Node.FdOn.Value and
        (not(Light.Node is TDirectionalLightNode)or(Light.Node.FdEffects.Count<>0))then
      begin FStaticCollecting:=False;Break end;
  if FStaticCollecting then begin
    if FStaticFrame=nil then FStaticFrame:=TStaticInstanceFrame.Create;
    TStaticInstanceFrame(FStaticFrame).Clear;
  end;

  if ProfileSharedEffects then begin
    InstanceBuildSeconds:=InstanceBuildSeconds+TimerSeconds(Timer,ProfileStage);
    ProfileStage:=Timer;
  end;
  Renderer.RenderBegin(Params.GlobalLights as TLightInstancesList,
    Params.RenderingCamera,
    LightRenderEvent, Params.InternalPass, { wireframe pass } 0, Params.UserPass,
    @Params.Statistics);
  if ProfileSharedEffects then begin
    ShapePassBeginSeconds:=ShapePassBeginSeconds+TimerSeconds(Timer,ProfileStage);
    ProfileStage:=Timer;
  end;
  try
    RefreshOcclusionGroups := EffectiveOcclusionCulling and
      FOcclusionCullingRenderer.NeedsCurrentViewQueries and
      (Params.RenderingCamera.Target = rtScreen) and (Params.InternalPass = 0) and
      not PassParams.UsingBlending and not PassParams.InsideStencilTest and
      not Assigned(OnCustomShapeSort) and (Renderer.RenderMode = rmRender) and
      (InternalForceWireframe = weNormal);
    if RefreshOcclusionGroups then
    begin
      if FDeferredOcclusion = nil then FDeferredOcclusion := TCollectedShapeList.Create(False);
      Assert(FDeferredOcclusion.Count = 0);
    end;
    for OcclusionStage := 0 to Ord(RefreshOcclusionGroups) do
    begin
    if OcclusionStage = 1 then
    begin
      { Draw large/current opaque occluders once, then query all deferred
        groups before any of their members writes depth. GPU can evaluate
        those boxes before CPU prepares subsequent submissions. On desktop
        one batch read prevents pending groups from submitting all hidden
        members. Other pending/unsafe queries still draw conservatively. }
      if Instances <> nil then Instances.EndDeformationRun(True);
      FOcclusionCullingRenderer.BeginGroupPrefetch;
      for CollectedShape in FDeferredOcclusion do
        FOcclusionCullingRenderer.PrefetchGroup(CollectedShape, Params, PassParams);
      FOcclusionCullingRenderer.EndGroupPrefetch;
      FOcclusionCullingRenderer.Utils.OcclusionBoxStateEnd(False);
      RenderList := FDeferredOcclusion;
    end;
    for CollectedShape in RenderList do
    begin
      if RefreshOcclusionGroups and (OcclusionStage = 0) and
        (FOcclusionCullingRenderer.StaticGroup(CollectedShape, Params, PassParams) <> nil) then
      begin
        FDeferredOcclusion.Add(CollectedShape);
        Continue;
      end;
      Batch:=nil;if Instances<>nil then Batch:=Instances.Group(CollectedShape);
      if Batch<>nil then begin
        if Batch.Rendered then Continue;
        Renderer.InstanceBatch:=Batch;
        try
          try
            RenderShape_OcclusionTests(CollectedShape,Params,PassParams);
            Batch.Rendered:=True;
            if Batch.Submitted and Supports(CollectedShape.InstanceValues,ICastleInstanceParameters,InstanceParameters)and
              (InstanceParameters.ParameterLayout<>nil)then
              InstanceParameters.ParameterLayout.MarkGpuShapeReady(CollectedShape.Shape);
            if Batch.Submitted and(CollectedShape.Shape.State.Skin<>nil)and
              (CollectedShape.Shape.State.Skin.FdJoints.Count>1)then
              for InstanceIndex:=0 to Batch.Count-1 do
                if Supports(Batch.Items[InstanceIndex].InstanceValues,
                  ICastleRenderInstanceFeedback,InstanceFeedback)then
                  InstanceFeedback.InstanceShapeRendered(Batch.Items[InstanceIndex].Shape,True);
            if Params.InternalPass=0 then Inc(Params.Statistics.ShapesRendered,Batch.Count-1);
          except
            on E:EInstanceBatchUnsupported do begin
              Batch.Rejected:=True;Inc(CharacterInstanceFallbacks);
              if not (E is ENativePoseUnavailable) and
                Supports(CollectedShape.InstanceValues,ICastleInstanceParameters,InstanceParameters)and
                (InstanceParameters.ParameterLayout<>nil)then InstanceParameters.ParameterLayout.RejectGpu;
              WritelnLog('Character instances','Fallback: '+E.Message);
            end;
          end;
        finally Renderer.InstanceBatch:=nil end;
        if Batch.Rendered then Continue;
        if Instances<>nil then Instances.EndDeformationRun(False);
        { Compact submissions have one representative, not one collected
          object per actor. A failed shader/compute must still draw EVERY
          actor using its own exact current CPU fallback packet. }
        if FallbackShape=nil then FallbackShape:=TCollectedShape.Create;
        for InstanceIndex:=0 to Batch.Count-1 do begin
          Batch.CopyItem(InstanceIndex,FallbackShape);
          RenderShape_OcclusionTests(FallbackShape,Params,PassParams);
        end;
        Continue;
      end;
      if Instances<>nil then Instances.EndDeformationRun(True);
      if not ((CollectedShape.InstanceValues = nil) and
        EffectiveDynamicBatching and Batching.Batch(CollectedShape)) then
        RenderShape_OcclusionTests(CollectedShape, Params, PassParams);
    end;
    end;

    if Instances<>nil then Instances.EndDeformationRun(True);
    BatchingCommit;
    RenderStaticBatches(Params,PassParams);

    { This must be called after BatchingCommit,
      since BatchingCommit may render some shapes }
    if PassParams.UsingBlending then
      FBlendingRenderer.RenderEnd;

    { As each RenderShape_OcclusionTests inside could set OcclusionBoxState,
      be sure to restore state now.
      OcclusionBoxStateEnd will do nothing if EffectiveOcclusionCulling = false. }
    FOcclusionCullingRenderer.Utils.OcclusionBoxStateEnd(true);
  finally
    FStaticCollecting:=False;
    if FStaticBatches<>nil then TInstanceBatches(FStaticBatches).ForgetPassBindings;
    if FStaticFrame<>nil then TStaticInstanceFrame(FStaticFrame).Clear;
    if ProfileSharedEffects then begin
      ShapeDrawLoopSeconds:=ShapeDrawLoopSeconds+TimerSeconds(Timer,ProfileStage);
      ProfileStage:=Timer;
    end;
    Renderer.InstanceBatch:=nil;
    { TObjectList.Clear drops capacity; Count := 0 allocates a temporary
      deletion array in FPC. Pop borrowed pointers without either allocation. }
    if FDeferredOcclusion <> nil then
      while FDeferredOcclusion.Count > 0 do
        FDeferredOcclusion.Delete(FDeferredOcclusion.Count - 1);
    try
      if Instances<>nil then Instances.EndDeformationRun(False);
    finally
      Renderer.RenderEnd;
      if Instances<>nil then Instances.Clear;
      FallbackShape.Free;
      if ProfileSharedEffects then
        ShapePassCleanupSeconds:=ShapePassCleanupSeconds+TimerSeconds(Timer,ProfileStage);
    end;
  end;
end;

function TShapesRenderer.EffectiveDynamicBatching: boolean;
begin
  {$warnings off} // using deprecated CastleScene.DynamicBatching to keep it working
  Result :=
    (Self.DynamicBatching or CastleScene.DynamicBatching) and
    (not EffectiveOcclusionCulling);
  {$warnings on}
end;

function TShapesRenderer.EffectiveOcclusionCulling: Boolean;
begin
  Result :=
    OcclusionCulling and
    (GLFeatures <> nil) and // paranoid check from old code, maybe not needed anymore
    GLFeatures.OcclusionQuery and
    GLFeatures.VertexBufferObject and
    (GLFeatures.OcclusionQueryCounterBits > 0);
end;

procedure TShapesRenderer.PrepareGroupCollection(const Params: TRenderParams;
  const Collector: TShapesCollector);
begin
  Collector.ConfirmHiddenGroup := nil;
  if not EffectiveOcclusionCulling or not UseStaticOcclusionGroups or
     ResourceWarmupActive or Params.UsingShadowVolumes or (Params.InternalPass <> 0) or
     (Params.RenderingCamera.Target <> rtScreen) or (Renderer.RenderMode <> rmRender) or
     (InternalForceWireframe <> weNormal) or Assigned(OnCustomShapeSort) or
     Assigned(Collector.WholeObjectFilter) or Assigned(Collector.ShapeFilter) then Exit;
  FOcclusionCullingRenderer.Utils.ProjectionMatrix := RenderContext.ProjectionMatrix;
  FOcclusionCullingRenderer.Utils.CameraMatrix := Params.RenderingCamera.Matrix;
  FOcclusionCullingRenderer.BeginView(Params);
  if not FOcclusionCullingRenderer.NeedsCurrentViewQueries then
    Collector.ConfirmHiddenGroup := {$ifdef FPC}@{$endif}FOcclusionCullingRenderer.ConfirmHiddenGroup;
end;

procedure TShapesRenderer.SetOcclusionCulling(const Value: Boolean);
begin
  if FOcclusionCulling <> Value then
  begin
    FOcclusionCulling := Value;
  end;

  { Old query results are rejected by frame age. BeginView also rejects
    results after a sharp camera change; toggling requires no scene walk. }
end;

initialization
  CollectorDiagnostics:=GetEnvironmentVariable('REZVIVO_RENDER_DIAGNOSTICS')='1';
end.
