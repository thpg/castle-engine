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

{ Rendering with occlusion culling.
  @exclude }
unit CastleInternalOcclusionCulling;

{$I castleconf.inc}

interface

uses
  CastleVectors, CastleSceneCore, CastleSceneInternalShape,
  {$ifdef OpenGLES} CastleGLES, {$else} CastleGL, {$endif}
  CastleGLUtils, CastleRenderContext, CastleFrustum, CastleGLShaders,
  CastleBoxes, CastleTransform, CastleRenderPrimitives, CastleRenderOptions,
  CastleTimeUtils;

type
  TShapeRenderEvent = procedure (const Shape: TCollectedShape;
    const Params: TRenderParams; const PassParams: TRenderOnePassParams) of object;

  TOcclusionCullingUtilsRenderer = class
  strict private
    RenderBox: TCastleRenderUnlitMesh;
    OcclusionBoxState: boolean;
    SavedDepthBufferUpdate: Boolean;
    SavedColorChannels: TColorChannels;
    SavedCullFace: Boolean;
    UnitBoxGeometry: Boolean;
    procedure GLContextOpen;
    procedure UploadUnitBox;
    procedure OcclusionBoxStateBegin;
  private
    procedure DrawBox(const Box: TBox3D);
  public
    ProjectionMatrix: TMatrix4;
    CameraMatrix: TMatrix4;
    SceneMatrix: TMatrix4;
    procedure GLContextClose;
    procedure OcclusionBoxStateEnd(const RestoreDefaults: Boolean);
  end;

  TOcclusionCullingRenderer = class
  strict private
    FUtils: TOcclusionCullingUtilsRenderer;
    FViewValid: Boolean;
    FPreviousPosition, FPreviousDirection, FPreviousUp: TVector3;
    FPreviousProjection: TMatrix4;
    FVisibleFrame: Int64;
    FViewIdentity: QWord;
    FPreviousViewport:TVector4;
    FPreviousViewFrame: Int64;
    { Borrowed from the current opaque render list until EndGroupPrefetch. }
    FLastPrefetchedGroup: TStaticOcclusionGroup;
    function GroupNearPlaneSafe(const Group: TStaticOcclusionGroup;
      const SceneTransform: TMatrix4): Boolean;
    procedure AskGroup(const Group: TStaticOcclusionGroup;
      const CollectedShape: TCollectedShape; const Params: TRenderParams);
    function GroupVisible(const Group: TStaticOcclusionGroup;
      const CollectedShape: TCollectedShape; const Params: TRenderParams): Boolean;
    function BlendedObjectVisible(const Group: TStaticOcclusionGroup;
      const CollectedShape: TCollectedShape; const Params: TRenderParams): Boolean;
    procedure PrefetchGroupBox(const Group: TStaticOcclusionGroup;
      const CollectedShape: TCollectedShape; const Params: TRenderParams);
  public
    constructor Create;
    destructor Destroy; override;
    property Utils: TOcclusionCullingUtilsRenderer read FUtils;
    procedure BeginView(const Params: TRenderParams);
    function NeedsCurrentViewQueries: Boolean;
    function ConfirmHiddenGroup(const Group: TStaticOcclusionGroup; const SceneTransform: TMatrix4): Boolean;
    function StaticGroup(const CollectedShape: TCollectedShape;
      const Params: TRenderParams; const PassParams: TRenderOnePassParams): TStaticOcclusionGroup;
    procedure BeginGroupPrefetch;
    procedure PrefetchGroup(const CollectedShape: TCollectedShape;
      const Params: TRenderParams; const PassParams: TRenderOnePassParams);
    procedure EndGroupPrefetch;
    { Visibility-only gate for deferred rigid batches. It uses conservative
      group BOX queries, never a precise query around a postponed draw.
      False means no safe group policy exists: keep the native shape path. }
    function SelectStaticBatch(const CollectedShape:TCollectedShape;
      const Params:TRenderParams;const PassParams:TRenderOnePassParams;
      out Visible,WholeObject:Boolean):Boolean;
    procedure Render(const CollectedShape: TCollectedShape;
      const Params: TRenderParams; const PassParams: TRenderOnePassParams;
      const RenderShape: TShapeRenderEvent);
  end;

type
  TOcclusionCategoryStatistics = record
    Name: String;
    ShapeQueries, BoxQueries: QWord;
  end;

{ Internal A/B switch. Pending queries always keep their owner until resolved. }
var
  UseNonBlockingOcclusion: Boolean = true;
  OcclusionDiagnostics: Boolean = false;
  OcclusionPending, OcclusionAged, OcclusionFallback, OcclusionReads: QWord;
  OcclusionReadSeconds: Double;
  UseStaticOcclusionGroups: Boolean = True;
  UseOcclusionVisibleReuse: Boolean = True;
  UseStaticOcclusionBox: Boolean = True;
  UseCurrentViewOcclusion: Boolean = True;
  { Native desktop: one batch read only on a view reset. Mobile retains
    nonblocking fallback until its synchronization cost has been measured. }
  UseCurrentViewBatchRead: Boolean = {$ifdef OpenGLES}False{$else}True{$endif};
  OcclusionCurrentSyncs: QWord;
  OcclusionConsumedResultReuses: QWord;
  OcclusionCurrentSyncSeconds, OcclusionCurrentSyncMaxSeconds: Double;
  OcclusionViewSamples, OcclusionViewResets, OcclusionMotionResets,
    OcclusionProjectionResets: QWord;
  OcclusionCurrentQueries, OcclusionCurrentResults, OcclusionCurrentRejected,
    OcclusionCurrentPending: QWord;
  OcclusionCurrentPendingGroups, OcclusionCurrentRepolls,
    OcclusionCurrentLateRejected: QWord;
  OcclusionGroupQueries, OcclusionGroupReuses, OcclusionGroupRejectedShapes,
    OcclusionShapeQueries, OcclusionVisibleQuerySkips, OcclusionBoxVertexUploads: QWord;
  OcclusionCategories: array of TOcclusionCategoryStatistics;

implementation

uses SysUtils,
  CastleClassUtils, CastleInternalShapeOctree, CastleInternalGLUtils,
  CastleUtils, CastleLog, CastleScene;

var NextOcclusionViewIdentity: QWord = 0;

function ShapeDiagnosticCategory(const Shape: TGLShape): Integer;
var Name: String; I: Integer;
begin
  if Shape.OcclusionDiagnosticCategory <> 0 then
    Exit(Shape.OcclusionDiagnosticCategory - 1);
  Name := '';
  if Shape.State.Appearance <> nil then
    Name := Shape.State.Appearance.MetadataString['castle.occlusionCategory'];
  if (Name = '') and (Shape.Node <> nil) then Name := Shape.Node.X3DName;
  if Name = '' then Name := 'unnamed';
  { Bound diagnostic cardinality. No ancestor scans, per-frame strings or
    dictionary allocations; the resolved slot stays on the shape. }
  Result := -1;
  for I := 0 to High(OcclusionCategories) do
    if OcclusionCategories[I].Name = Name then begin Result := I; Break end;
  if (Result < 0) and (Length(OcclusionCategories) >= 256) then
  begin
    Name := 'other_names';
    for I := 0 to High(OcclusionCategories) do
      if OcclusionCategories[I].Name = Name then begin Result := I; Break end;
  end;
  if Result < 0 then
  begin
    Result := Length(OcclusionCategories);
    SetLength(OcclusionCategories, Result + 1);
    OcclusionCategories[Result].Name := Name;
  end;
  Shape.OcclusionDiagnosticCategory := Result + 1;
end;

{ TOcclusionCullingUtilsRenderer ------------------------------------------------- }

procedure TOcclusionCullingUtilsRenderer.GLContextOpen;
const
  Indexes: array [0..35] of UInt16 =
  (
    // triangles:         // quads:
    0, 1, 3, 0, 3, 2,     // 0, 1, 3, 2,
    1, 5, 7, 1, 7, 3,     // 1, 5, 7, 3,
    5, 4, 6, 5, 6, 7,     // 5, 4, 6, 7,
    4, 0, 2, 4, 2, 6,     // 4, 0, 2, 6,
    2, 3, 7, 2, 7, 6,     // 2, 3, 7, 6,
    0, 4, 5, 0, 5, 1      // 0, 4, 5, 1
  );
begin
  RenderBox := TCastleRenderUnlitMesh.Create(false);
  RenderBox.SetIndexes(Indexes);
end;

procedure TOcclusionCullingUtilsRenderer.GLContextClose;
begin
  FreeAndNil(RenderBox);
  UnitBoxGeometry := False;
end;

procedure TOcclusionCullingUtilsRenderer.UploadUnitBox;
var Verts: array[0..7] of TVector4;
    I: Integer;
begin
  for I := 0 to 7 do
    Verts[I] := Vector4(I and 1, (I shr 1) and 1, (I shr 2) and 1, 1);
  RenderBox.SetVertexes(Verts, False);
  UnitBoxGeometry := True;
  Inc(OcclusionBoxVertexUploads);
end;

procedure TOcclusionCullingUtilsRenderer.OcclusionBoxStateBegin;
begin
  if not OcclusionBoxState then
  begin
    if RenderBox = nil then
      GLContextOpen;

    SavedDepthBufferUpdate := RenderContext.DepthBufferUpdate;
    RenderContext.DepthBufferUpdate := false;

    SavedColorChannels := RenderContext.ColorChannels;
    RenderContext.ColorChannels := [];

    SavedCullFace := RenderContext.CullFace;
    RenderContext.CullFace := false;

    { Do not alpha test.
      This also means that texture enabled for fixed-function will be meaningless,
      it will not affect occlusion result, which is good.

      Note that we don't care to save/restore this state,
      as each state will reenable alpha test by RenderContext.FixedFunctionAlphaTestEnable
      if necessary. }
    RenderContext.FixedFunctionAlphaTestDisable;

    OcclusionBoxState := true;
  end;
end;

procedure TOcclusionCullingUtilsRenderer.OcclusionBoxStateEnd(const RestoreDefaults: Boolean);
begin
  if OcclusionBoxState then
  begin
    if RestoreDefaults then
    begin
      RenderContext.DepthBufferUpdate := true;
      RenderContext.ColorChannels := [0..3];
      RenderContext.CullFace := false;
    end else
    begin
      RenderContext.DepthBufferUpdate := SavedDepthBufferUpdate;
      RenderContext.ColorChannels := SavedColorChannels;
      RenderContext.CullFace := SavedCullFace;
    end;

    OcclusionBoxState := false;
  end;
end;

procedure TOcclusionCullingUtilsRenderer.DrawBox(const Box: TBox3D);
var
  Verts: array [0..7] of TVector4;
  BoxMatrix: TMatrix4;
  Extent: TVector3;
begin
  if Box.IsEmpty then Exit;

  OcclusionBoxStateBegin;

  if UseStaticOcclusionBox then
  begin
    { One immutable cube replaces glBufferSubData to the SAME tiny VBO for
      every queried object. Rewriting a buffer used by the preceding query
      can serialize CPU/driver/GPU even though query reads are nonblocking. }
    if not UnitBoxGeometry then UploadUnitBox;
    BoxMatrix := TMatrix4.Identity;
    Extent := Box.Size;
    BoxMatrix.Data[0][0] := Extent.X;
    BoxMatrix.Data[1][1] := Extent.Y;
    BoxMatrix.Data[2][2] := Extent.Z;
    BoxMatrix.Data[3][0] := Box.Data[0].X;
    BoxMatrix.Data[3][1] := Box.Data[0].Y;
    BoxMatrix.Data[3][2] := Box.Data[0].Z;
    RenderBox.ModelViewProjection := ProjectionMatrix * CameraMatrix * SceneMatrix * BoxMatrix;
    RenderBox.Render(pmTriangles);
    Exit;
  end;

  { Verts index in octal notation indicates which of 8 vertexes it is. }
  Verts[0] := Vector4(Box.Data[0], 1);
  Verts[1] := Vector4(Box.Data[0], 1); Verts[1].Data[0] := Box.Data[1][0];
  Verts[2] := Vector4(Box.Data[0], 1); Verts[2].Data[1] := Box.Data[1][1];
  Verts[4] := Vector4(Box.Data[0], 1); Verts[4].Data[2] := Box.Data[1][2];

  Verts[3] := Vector4(Box.Data[1], 1); Verts[3].Data[2] := Box.Data[0][2];
  Verts[5] := Vector4(Box.Data[1], 1); Verts[5].Data[1] := Box.Data[0][1];
  Verts[6] := Vector4(Box.Data[1], 1); Verts[6].Data[0] := Box.Data[0][0];
  Verts[7] := Vector4(Box.Data[1], 1);

  RenderBox.ModelViewProjection := ProjectionMatrix * CameraMatrix * SceneMatrix;
  RenderBox.SetVertexes(Verts, true);
  UnitBoxGeometry := False;
  Inc(OcclusionBoxVertexUploads);
  RenderBox.Render(pmTriangles);
end;

{ TOcclusionCullingRenderer ---------------------------------------------- }

const
  QueryTarget =
    {$ifndef OpenGLES} GL_SAMPLES_PASSED
    { Following https://registry.khronos.org/OpenGL-Refpages/es3/html/glBeginQuery.xhtml
      it seems better to use GL_ANY_SAMPLES_PASSED_CONSERVATIVE: it may sometimes return
      that object is visible when it is not, but it is faster. }
    {$else} GL_ANY_SAMPLES_PASSED_CONSERVATIVE
    {$endif};

constructor TOcclusionCullingRenderer.Create;
begin
  inherited Create;
  Inc(NextOcclusionViewIdentity);
  FViewIdentity := NextOcclusionViewIdentity;
  FUtils := TOcclusionCullingUtilsRenderer.Create;
end;

destructor TOcclusionCullingRenderer.Destroy;
begin
  FreeAndNil(FUtils);
  inherited;
end;

procedure TOcclusionCullingRenderer.BeginView(const Params: TRenderParams);
var
  Pos, Dir, Up, Delta: TVector3;
  ViewportKey:TVector4;
  MotionCut, ProjectionChanged, SameFrame: Boolean;
begin
  Pos := Params.RenderingCamera.View.Translation;
  Dir := Params.RenderingCamera.View.Direction;
  Up := Params.RenderingCamera.View.Up;
  Delta := Pos - FPreviousPosition;
  with RenderContext.Viewport do ViewportKey:=Vector4(Left,Bottom,Width,Height);
  ProjectionChanged :=
    (not CompareMem(@FPreviousProjection, @Utils.ProjectionMatrix, SizeOf(TMatrix4))) or
    (not CompareMem(@FPreviousViewport,@ViewportKey,SizeOf(ViewportKey)));
  SameFrame := FViewValid and
    (FPreviousViewFrame = TFramesPerSecond.RenderFrameId);
  { Opaque and transparent passes sample the same view within one frame. }
  if SameFrame and not ProjectionChanged and
    CompareMem(@Pos, @FPreviousPosition, SizeOf(TVector3)) and
    CompareMem(@Dir, @FPreviousDirection, SizeOf(TVector3)) and
    CompareMem(@Up, @FPreviousUp, SizeOf(TVector3)) then Exit;
  { Keep the conservative cut threshold. Predictable travel can still reveal
    an object behind a thin wall; extrapolating the camera does not prove
    that a previous negative visibility result remains valid. }
  MotionCut := SameFrame or (FViewValid and
    ((Delta.Length > 1.0) or
     (TVector3.DotProduct(Dir, FPreviousDirection) < 0.9961947) or
     (TVector3.DotProduct(Up, FPreviousUp) < 0.9961947)));
  FPreviousViewFrame := TFramesPerSecond.RenderFrameId;
  Inc(OcclusionViewSamples);
  { A query describes the preceding camera. On teleport, sharp turn or
    projection change render conservatively for one frame and refresh queries.
    Keep this state per viewport; shadow passes must not change it. }
  if (not FViewValid) or MotionCut or ProjectionChanged then
  begin
    Inc(OcclusionViewResets);
    if MotionCut then Inc(OcclusionMotionResets);
    if ProjectionChanged then Inc(OcclusionProjectionResets);
    FVisibleFrame := TFramesPerSecond.RenderFrameId;
    { Pending results may arrive several frames after this invalidation.
      A one-frame force-visible flag alone cannot make those safe to use. }
    Inc(NextOcclusionViewIdentity);FViewIdentity:=NextOcclusionViewIdentity;
  end;
  FPreviousViewport:=ViewportKey;
  FViewValid := True;
  FPreviousPosition := Pos;
  FPreviousDirection := Dir;
  FPreviousUp := Up;
  FPreviousProjection := Utils.ProjectionMatrix;
end;

  { Read OpenGL(ES) occlusion query result, return if hit > 0 samples
    (was visible). }
  function OcclusionQueryHit(const OcclusionQueryId: TGLQuery): Boolean;
  var
    SampleCount: TGLuint;
    Started: TTimerResult;
  begin
    if OcclusionDiagnostics then Started := Timer;
    {$ifdef CASTLE_WEBGL}
    SampleCount := glGetQueryParameter(OcclusionQueryId, GL_QUERY_RESULT);
    {$else}
    glGetQueryObjectuiv(OcclusionQueryId, GL_QUERY_RESULT, @SampleCount);
    {$endif}
    Result := SampleCount > 0;
    if OcclusionDiagnostics then
    begin
      Inc(OcclusionReads);
      OcclusionReadSeconds := OcclusionReadSeconds + Started.ElapsedTime;
    end;
  end;

  function OcclusionQueryResultAvailable(const OcclusionQueryId: TGLQuery;
    const ForceNonBlocking: Boolean = False): Boolean;
  var Available: TGLuint;
  begin
    {$ifdef CASTLE_WEBGL}
    { Is the occlusion query result available.

      On the web, asking for GL_QUERY_RESULT is like asking for
      GL_QUERY_RESULT_NO_WAIT on desktop.
      This means that if the result isn't ready, we get 0.

      And it is *never* ready in the same frame. We must wait some more
      (and not issue a new query) until it is ready.

      See
      - web:
        https://www.realtimerendering.com/blog/webgl-2-new-features/
        https://developer.mozilla.org/en-US/docs/Web/API/WebGL2RenderingContext/getQueryParameter
      - desktop: https://registry.khronos.org/OpenGL-Refpages/gl4/html/glGetQueryObject.xhtml
    }
    Result := glGetQueryParameter(OcclusionQueryId, GL_QUERY_RESULT_AVAILABLE);
    {$else}
    if not UseNonBlockingOcclusion and not ForceNonBlocking then Exit(true);
    Available := GL_FALSE;
    glGetQueryObjectuiv(OcclusionQueryId, GL_QUERY_RESULT_AVAILABLE, @Available);
    Result := Available <> GL_FALSE;
    {$endif}
  end;

function TOcclusionCullingRenderer.NeedsCurrentViewQueries: Boolean;
begin
  {$ifdef CASTLE_WEBGL}
  { WebGL cannot make a query result available within the current frame. }
  Result := False;
  {$else}
  Result := UseCurrentViewOcclusion and UseStaticOcclusionGroups and
    (FVisibleFrame = TFramesPerSecond.RenderFrameId);
  {$endif}
end;

function TOcclusionCullingRenderer.StaticGroup(const CollectedShape: TCollectedShape;
  const Params: TRenderParams; const PassParams: TRenderOnePassParams): TStaticOcclusionGroup;
var Scene: TCastleScene;
begin
  Result := nil;
  if not UseStaticOcclusionGroups or (CollectedShape.InstanceValues <> nil) or
    CollectedShape.SceneTransformDynamic or PassParams.InsideStencilTest or
    (Params.InternalPass <> 0) or
    (Params.RenderingCamera.Target <> rtScreen) or
    not (CollectedShape.Shape.ParentScene is TCastleScene) then Exit;
  Scene := TCastleScene(CollectedShape.Shape.ParentScene);
  if not Scene.SceneOcclusionCulling or not Scene.StaticOcclusionGrouping or
    (Scene.InternalWorldReferences > 1) then Exit;
  Result := Scene.InternalStaticOcclusionGroup(CollectedShape.Shape);
  if (Result <> nil) and (Result.MemberCount < 4) and not Result.WholeObject then Result := nil;
  { Transparent members of a complete object may READ its opaque-pass
    decision. Ordinary spatial groups retain their original opaque policy. }
  if (Result <> nil) and PassParams.UsingBlending and not Result.WholeObject then Result := nil;
end;

function TOcclusionCullingRenderer.GroupNearPlaneSafe(const Group: TStaticOcclusionGroup;
  const SceneTransform: TMatrix4): Boolean;
var
  ClipMatrix: TMatrix4;
  NearPlane: TVector4;
  NearestCorner: TVector3;
  NearDistance: Single;
  Axis: Integer;
begin
  { A query box clipped by the near plane can lose its front faces and
    falsely report no samples while a member is visible. Test the minimum
    signed near-plane distance over the COMPLETE box in scene coordinates.
    OpenGL's near clip plane is clip.z + clip.w >= 0. This also covers the
    camera being inside the box and works with orthographic projections. }
  ClipMatrix := Utils.ProjectionMatrix * Utils.CameraMatrix * SceneTransform;
  for Axis := 0 to 3 do
    NearPlane.Data[Axis] := ClipMatrix.Data[Axis][2] + ClipMatrix.Data[Axis][3];
  for Axis := 0 to 2 do
    if NearPlane.Data[Axis] >= 0 then NearestCorner.Data[Axis] := Group.Box.Data[0].Data[Axis]
    else NearestCorner.Data[Axis] := Group.Box.Data[1].Data[Axis];
  NearDistance := NearPlane.X * NearestCorner.X + NearPlane.Y * NearestCorner.Y +
    NearPlane.Z * NearestCorner.Z + NearPlane.W;
  Result := NearDistance > 0.0001;
end;

{ Read an issued query at most once. Some GLES implementations return
  zero on the second read of a positive result, hiding the whole cluster
  between camera cuts. Keep the answer separate from Visible, which may
  have inherited its value from a parent. Callers still validate age,
  pass, camera and instance before applying the answer. }
function GroupQueryHit(const Group: TStaticOcclusionGroup): Boolean;
begin
  if not Group.QueryResultReady then
  begin
    Group.QueryHit := OcclusionQueryHit(Group.QueryId);
    Group.QueryResultReady := True;
  end;
  Result := Group.QueryHit;
end;

function TOcclusionCullingRenderer.ConfirmHiddenGroup(const Group: TStaticOcclusionGroup;
  const SceneTransform: TMatrix4): Boolean;
var Frame: Int64;
begin
  Result := False;
  Frame := TFramesPerSecond.RenderFrameId;
  if (Group = nil) or (FVisibleFrame = Frame) or (Group.EvaluatedFrame = Frame) then Exit;
  if (Group.QueryFrame <> Frame - 1) or (Group.QueryView <> FViewIdentity) or
     (Group.QueryPass <> 0) or
     not CompareMem(@Group.QueryTransform, @SceneTransform, SizeOf(SceneTransform)) or
     not GroupNearPlaneSafe(Group, SceneTransform) then Exit;
  { Peek at exactly the query the ordinary opaque pass will consume.
    Leave its handle, age and renewal in GroupVisible. Never wait here. }
  if Group.QueryAsked then
    Result := (Group.QueryId <> GLObjectNone) and
      (Group.QueryResultReady or OcclusionQueryResultAvailable(Group.QueryId, True)) and
      not GroupQueryHit(Group)
  else
    Result := not Group.Visible and not Group.EvaluatedFromParent and
      (Group.EvaluatedFrame = Frame - 1) and (Group.EvaluatedView = FViewIdentity) and
      (Group.EvaluatedPass = 0) and
      CompareMem(@Group.EvaluatedTransform, @SceneTransform, SizeOf(SceneTransform));
end;

procedure TOcclusionCullingRenderer.AskGroup(const Group: TStaticOcclusionGroup;
  const CollectedShape: TCollectedShape; const Params: TRenderParams);
begin
  if Group.QueryId = GLObjectNone then Group.QueryId := glCreateQuery();
  glBeginQuery(QueryTarget, Group.QueryId);
  Utils.SceneMatrix := CollectedShape.SceneTransform;
  Utils.DrawBox(Group.Box);
  glEndQuery(QueryTarget);
  Group.QueryResultReady := False;
  Group.QueryAsked := True;
  Group.QueryFrame := TFramesPerSecond.RenderFrameId;
  Group.QueryView := FViewIdentity;
  Group.QueryPass := Params.InternalPass;
  Group.QueryTransform := CollectedShape.SceneTransform;
  Inc(OcclusionGroupQueries);
  if Params.InternalPass = 0 then Inc(Params.Statistics.BoxesOcclusionQueriedCount);
end;

procedure TOcclusionCullingRenderer.BeginGroupPrefetch;
begin
  FLastPrefetchedGroup := nil;
end;

procedure TOcclusionCullingRenderer.PrefetchGroup(const CollectedShape: TCollectedShape;
  const Params: TRenderParams; const PassParams: TRenderOnePassParams);
var Group: TStaticOcclusionGroup;
begin
  { Never query a car again after its opaque body has written depth. }
  if PassParams.UsingBlending then Exit;
  Group := StaticGroup(CollectedShape, Params, PassParams);
  if Group = nil then Exit;
  PrefetchGroupBox(Group, CollectedShape, Params);
end;

procedure TOcclusionCullingRenderer.PrefetchGroupBox(const Group: TStaticOcclusionGroup;
  const CollectedShape: TCollectedShape; const Params: TRenderParams);
var FrameId: Int64;
begin
  FrameId := TFramesPerSecond.RenderFrameId;
  if (Group.PrefetchFrame = FrameId) and (Group.PrefetchView = FViewIdentity) and
    (Group.PrefetchPass = Params.InternalPass) and
    CompareMem(@Group.PrefetchTransform, @CollectedShape.SceneTransform, SizeOf(TMatrix4)) then Exit;
  Group.PrefetchFrame := FrameId;
  Group.PrefetchView := FViewIdentity;
  Group.PrefetchPass := Params.InternalPass;
  Group.PrefetchTransform := CollectedShape.SceneTransform;
  if Group.ParentGroup <> nil then
  begin
    PrefetchGroupBox(Group.ParentGroup, CollectedShape, Params);
    { Pending/new-view parents fail open. A ready union-box negative can
      suppress every child's query without submitting their geometry. }
    if not GroupVisible(Group.ParentGroup, CollectedShape, Params) then Exit;
  end;
  { Issue only, before ANY member of a group writes depth. Do not mark this
    group evaluated: its first member must poll the result later. Retain
    ownership of an unresolved old query and conservatively draw that group. }
  if Group.QueryAsked and (Group.QueryId <> GLObjectNone) then
  begin
    if not Group.QueryResultReady and
       not OcclusionQueryResultAvailable(Group.QueryId, True) then Exit;
    Group.QueryAsked := False;
  end;
  if not GroupNearPlaneSafe(Group, CollectedShape.SceneTransform) then Exit;
  AskGroup(Group, CollectedShape, Params);
  FLastPrefetchedGroup := Group;
  Group.EvaluatedFrame := -1;
  Inc(OcclusionCurrentQueries);
end;

procedure TOcclusionCullingRenderer.EndGroupPrefetch;
{$ifndef CASTLE_WEBGL}
var
  Started: TTimerResult;
  Seconds: Double;
{$endif}
begin
  {$ifndef CASTLE_WEBGL}
  if UseCurrentViewBatchRead and (FLastPrefetchedGroup <> nil) and
     FLastPrefetchedGroup.QueryAsked and not FLastPrefetchedGroup.QueryResultReady then
  begin
    { A ready query guarantees readiness of earlier queries of the same
      target (OpenGL 4.6, section 4.2). Read the LAST ACTUALLY ISSUED query
      once, after all boxes. Without this, an early pending group can submit
      thousands of hidden meshes and keep a moving view in perpetual reset.
      This can wait for preceding GPU work, so measure its full wall cost.
      Store the reply for the draw pass, which still validates its view
      and issue frame. No per-group waits or glFinish. }
    Started := Timer;
    GroupQueryHit(FLastPrefetchedGroup);
    Seconds := Started.ElapsedTime;
    Inc(OcclusionCurrentSyncs);
    OcclusionCurrentSyncSeconds := OcclusionCurrentSyncSeconds + Seconds;
    if Seconds > OcclusionCurrentSyncMaxSeconds then
      OcclusionCurrentSyncMaxSeconds := Seconds;
  end;
  {$endif}
  FLastPrefetchedGroup := nil;
end;

function TOcclusionCullingRenderer.GroupVisible(const Group: TStaticOcclusionGroup;
  const CollectedShape: TCollectedShape; const Params: TRenderParams): Boolean;
const PendingGroupPollInterval = 16;
var FrameId: Int64;
    Available, CurrentQuery, CurrentResult, Repoll, ConsumedNegative: Boolean;
begin
  FrameId := TFramesPerSecond.RenderFrameId;
  CurrentQuery := (Group.QueryFrame = FrameId) and
    (Group.QueryView = FViewIdentity) and (Group.QueryPass = Params.InternalPass) and
    CompareMem(@Group.QueryTransform, @CollectedShape.SceneTransform, SizeOf(TMatrix4));
  Repoll := False;
  if (Group.EvaluatedFrame = FrameId) and
     (Group.EvaluatedView = FViewIdentity) and
     (Group.EvaluatedPass = Params.InternalPass) and
     CompareMem(@Group.EvaluatedTransform, @CollectedShape.SceneTransform, SizeOf(TMatrix4)) then
  begin
    Inc(OcclusionGroupReuses);
    if not (UseCurrentViewOcclusion and Group.Visible and Group.QueryAsked and
      (Group.QueryId <> GLObjectNone) and CurrentQuery and
      (Group.PrefetchFrame = FrameId) and (Group.PrefetchView = FViewIdentity)) then
      Exit(Group.Visible);
    { A pending result at the FIRST member must not force hundreds of later
      members to render. Their CPU work gives GPU time to complete the query.
      Poll only once per 16 fallback submissions; it was issued before any
      member wrote depth, so accepting a later ready-negative is still safe. }
    Dec(Group.CurrentPollCountdown);
    if Group.CurrentPollCountdown > 0 then Exit(Group.Visible);
    Repoll := True;
    Inc(OcclusionCurrentRepolls);
  end;
  if (Group.ParentGroup <> nil) and
    not GroupVisible(Group.ParentGroup, CollectedShape, Params) then
  begin
    { Keep any pending child query owned and untouched. This result belongs
      to the parent box; never later treat it as a consumed child query. }
    Group.Visible := False;
    Group.EvaluatedFromParent := True;
    Group.EvaluatedFrame := FrameId;
    Group.EvaluatedView := FViewIdentity;
    Group.EvaluatedPass := Params.InternalPass;
    Group.EvaluatedTransform := CollectedShape.SceneTransform;
    Exit(False);
  end;
  { A prefetched current result was already consumed on its issue frame.
    It remains valid at age ONE on the following unchanged-view frame,
    exactly as if we had read that query asynchronously only now. Dropping
    it merely because QueryAsked is false creates a no-query gap: the next
    frame draws the whole group, becomes slow, and triggers another cut.
    Do not extend lifetime from evaluation time: validate the actual query
    issue frame as well as BOTH view/pass/transform tuples. A pending query
    still follows the ordinary conservative path below. }
  ConsumedNegative := not Group.EvaluatedFromParent and
    not Group.QueryAsked and not Group.Visible and
    (Group.QueryFrame = FrameId - 1) and (Group.EvaluatedFrame = FrameId - 1) and
    (Group.QueryView = FViewIdentity) and (Group.EvaluatedView = FViewIdentity) and
    (Group.QueryPass = Params.InternalPass) and (Group.EvaluatedPass = Params.InternalPass) and
    CompareMem(@Group.QueryTransform, @CollectedShape.SceneTransform, SizeOf(TMatrix4)) and
    CompareMem(@Group.EvaluatedTransform, @CollectedShape.SceneTransform, SizeOf(TMatrix4));
  Group.Visible := not ConsumedNegative;
  if ConsumedNegative then Inc(OcclusionConsumedResultReuses);
  Available := True;
  CurrentResult := False;
  if Group.QueryAsked and (Group.QueryId <> GLObjectNone) then
  begin
    Available := Group.QueryResultReady or OcclusionQueryResultAvailable(Group.QueryId, CurrentQuery);
    if Available then
    begin
      if (FrameId - Group.QueryFrame <= 1) and
         (Group.QueryView = FViewIdentity) and
         (Group.QueryPass = Params.InternalPass) and
         CompareMem(@Group.QueryTransform, @CollectedShape.SceneTransform, SizeOf(TMatrix4)) then
      begin
        Group.Visible := GroupQueryHit(Group);
        CurrentResult := CurrentQuery;
        if CurrentResult then
        begin
          Inc(OcclusionCurrentResults);
          if not Group.Visible then
          begin
            Inc(OcclusionCurrentRejected);
            if Repoll then Inc(OcclusionCurrentLateRejected);
          end;
        end;
      end;
      Group.QueryAsked := False;
    end else if CurrentQuery then
    begin
      Inc(OcclusionCurrentPending);
      if not Repoll then Inc(OcclusionCurrentPendingGroups);
      Group.CurrentPollCountdown := PendingGroupPollInterval;
    end;
  end;
  { A freshly queried box uses THIS view and current occluder depth, so a
    camera cut does not invalidate it. Pending or old-view results still
    fail open. No wait, prediction or extension of negative-result lifetime. }
  if (FVisibleFrame = FrameId) and not CurrentResult then Group.Visible := True;
  if not GroupNearPlaneSafe(Group, CollectedShape.SceneTransform) then
    Group.Visible := True
  else if Available and not CurrentQuery then AskGroup(Group, CollectedShape, Params);
  Group.EvaluatedFrame := FrameId;
  Group.EvaluatedFromParent := False;
  Group.EvaluatedView := FViewIdentity;
  Group.EvaluatedPass := Params.InternalPass;
  Group.EvaluatedTransform := CollectedShape.SceneTransform;
  Result := Group.Visible;
end;

function TOcclusionCullingRenderer.BlendedObjectVisible(const Group: TStaticOcclusionGroup;
  const CollectedShape: TCollectedShape; const Params: TRenderParams): Boolean;
begin
  { The box includes glass as well as the opaque body. Reuse only an
    evaluation made for this exact frame/view/pass/instance. Do not issue
    or poll a query here: own body depth is already present. If opaque
    parts were not collected, or the view changed, conservatively draw the
    glass without reverting to hundreds of individual queries. }
  Result := True;
  if (Group.EvaluatedFrame = TFramesPerSecond.RenderFrameId) and
     (Group.EvaluatedView = FViewIdentity) and
     (Group.EvaluatedPass = Params.InternalPass) and
     CompareMem(@Group.EvaluatedTransform, @CollectedShape.SceneTransform, SizeOf(TMatrix4)) then
  begin
    Inc(OcclusionGroupReuses);
    Result := Group.Visible or not GroupNearPlaneSafe(Group, CollectedShape.SceneTransform);
  end else if Group.ParentGroup <> nil then
    Result := BlendedObjectVisible(Group.ParentGroup, CollectedShape, Params);
end;

function TOcclusionCullingRenderer.SelectStaticBatch(const CollectedShape:TCollectedShape;
  const Params:TRenderParams;const PassParams:TRenderOnePassParams;
  out Visible,WholeObject:Boolean):Boolean;
var G:TStaticOcclusionGroup;
begin
  Visible:=True;
  WholeObject:=False;
  G:=StaticGroup(CollectedShape,Params,PassParams);
  Result:=G<>nil;
  if not Result then Exit;
  WholeObject:=G.WholeObject;
  if PassParams.UsingBlending then Visible:=BlendedObjectVisible(G,CollectedShape,Params)
  else Visible:=GroupVisible(G,CollectedShape,Params);
  if not Visible then Inc(OcclusionGroupRejectedShapes);
end;

procedure TOcclusionCullingRenderer.Render(const CollectedShape: TCollectedShape;
  const Params: TRenderParams; const PassParams: TRenderOnePassParams;
  const RenderShape: TShapeRenderEvent);

  { We cannot trust the occlusion query results if the parent scene,
    and so also CollectedShape, occur multiple times within the Viewport
    under a different transformation.
    Making multiple occlusion queries and using only the last one would be wrong.

    Testcase: fps_game with OcclusionCulling - see at trees. }
  function SceneMultipleInstances: Boolean;
  begin
    Result :=
      { Note that Shape.ParentScene is useless when batching (always nil
        for batched shapes)... but luckily, occlusion culling is never used
        together with batching. }
      (CollectedShape.Shape.ParentScene <> nil) and
      (CollectedShape.Shape.ParentScene.InternalWorldReferences > 1);
  end;

const
  { On WebGL, we sometimes get occlusion query results after many frames
    since asking. Ignore them in such case. }
  MaxOcclusionQueryResultAge = 1; // frames
var
  Shape: TGLShape;
  WasVisible: Boolean;
  QueryResultAvailable, OcclusionQueryAsk: Boolean;
  QueryResultAge: Int64;
  Group: TStaticOcclusionGroup;
  StaticScene: Boolean;
  CategoryIndex: Integer;
begin
  Shape := CollectedShape.Shape;
  if PassParams.UsingBlending then
  begin
    Group := StaticGroup(CollectedShape, Params, PassParams);
    if Group <> nil then
    begin
      if BlendedObjectVisible(Group, CollectedShape, Params) then
        RenderShape(CollectedShape, Params, PassParams)
      else
        Inc(OcclusionGroupRejectedShapes);
      Exit;
    end;
  end;
  StaticScene := (Shape.ParentScene is TCastleScene) and
    TCastleScene(Shape.ParentScene).StaticOcclusionGrouping and
    not CollectedShape.SceneTransformDynamic and not SceneMultipleInstances and
    not PassParams.InsideStencilTest and not PassParams.UsingBlending and
    (Params.InternalPass = 0);

  if StaticScene and UseStaticOcclusionGroups then
  begin
    Group := TCastleScene(Shape.ParentScene).InternalStaticOcclusionGroup(Shape);
    if (Group <> nil) and ((Group.MemberCount >= 4) or Group.WholeObject) then
    begin
      if not GroupVisible(Group, CollectedShape, Params) then
      begin
        Inc(OcclusionGroupRejectedShapes);
        Exit;
      end;
      if Group.WholeObject then
      begin
        { Do not ask again for every wheel, lamp and body panel after the
          complete rigid object has already passed its conservative test.
          Pending/new-view/near-plane results draw all parts, never hide
          untested pixels. GL stays on this thread; no blocking read added. }
        RenderShape(CollectedShape, Params, PassParams);
        Exit;
      end;
    end;
  end;

  { Only POSITIVE results are retained for several frames: keep drawing the
    actual object. Negative results still require a fresh one-frame query.
    This cannot hide geometry when a moving occluder leaves the view. }
  if StaticScene and UseOcclusionVisibleReuse and not Shape.OcclusionQueryAsked and
     (Shape.OcclusionVisibleUntil > TFramesPerSecond.RenderFrameId) and
     (Shape.OcclusionVisibleView = FViewIdentity) and
     (Shape.OcclusionVisiblePass = Params.InternalPass) then
  begin
    Inc(OcclusionVisibleQuerySkips);
    RenderShape(CollectedShape, Params, PassParams);
    Exit;
  end;

  { Get occlusion query result from previous render. }
  if Shape.OcclusionQueryAsked and
     (Shape.OcclusionQueryId <> GLObjectNone) then
  begin
    QueryResultAvailable := OcclusionQueryResultAvailable(Shape.OcclusionQueryId);
    if not QueryResultAvailable then
    begin
      WasVisible := true;
      if OcclusionDiagnostics then Inc(OcclusionPending);
    end else
    begin
      QueryResultAge := TFramesPerSecond.RenderFrameId - Shape.OcclusionQueryAskedFrameId;
      if (QueryResultAge > MaxOcclusionQueryResultAge) or
         (Shape.OcclusionQueryViewIdentity <> FViewIdentity) or
         (Shape.OcclusionQueryPass <> Params.InternalPass) or
         not CompareMem(@Shape.OcclusionQueryTransform, @CollectedShape.SceneTransform, SizeOf(TMatrix4)) then
      begin
        WasVisible := true;
        if OcclusionDiagnostics then Inc(OcclusionAged);
      end else
        WasVisible := OcclusionQueryHit(Shape.OcclusionQueryId);
      Shape.OcclusionQueryAsked := False;
      if WasVisible and StaticScene and UseOcclusionVisibleReuse then
      begin
        Shape.OcclusionVisibleUntil := Shape.OcclusionQueryAskedFrameId + 4;
        Shape.OcclusionVisibleView := FViewIdentity;
        Shape.OcclusionVisiblePass := Params.InternalPass;
      end;
    end;
  end else
  begin
    WasVisible := true; // assume is visible
    QueryResultAvailable := true; // allow issuing a new query below
  end;

  if (FVisibleFrame = TFramesPerSecond.RenderFrameId) or SceneMultipleInstances then
  begin
    WasVisible := True;
    if OcclusionDiagnostics then Inc(OcclusionFallback);
  end;

  { Render shape, or shape box, possibly making new occlusion query. }
  OcclusionQueryAsk :=
    { Do not do occlusion query (although still use results from previous
      query) if we're within stencil test. This would incorrectly mark some shapes
      as non-visible (just because they don't pass stencil test on any pixel),
      while in fact they should be visible in the very next
      render pass. }
    (not PassParams.InsideStencilTest) and
    (not SceneMultipleInstances) and
    { only issue a new query if the previous one has resolved }
    QueryResultAvailable;

  if StaticScene and UseOcclusionVisibleReuse and WasVisible and
     (Shape.OcclusionVisibleUntil > TFramesPerSecond.RenderFrameId) and
     (Shape.OcclusionVisibleView = FViewIdentity) and
     (Shape.OcclusionVisiblePass = Params.InternalPass) then
  begin
    OcclusionQueryAsk := False;
    Inc(OcclusionVisibleQuerySkips);
  end;

  Shape.OcclusionQueryAsked := Shape.OcclusionQueryAsked or OcclusionQueryAsk;

  if OcclusionQueryAsk then
  begin
    if Shape.OcclusionQueryId = GLObjectNone then
      Shape.OcclusionQueryId := glCreateQuery();

    glBeginQuery(QueryTarget, Shape.OcclusionQueryId);
    Inc(OcclusionShapeQueries);
    if OcclusionDiagnostics then
    begin
      CategoryIndex := ShapeDiagnosticCategory(Shape);
      Inc(OcclusionCategories[CategoryIndex].ShapeQueries);
      if not WasVisible then
        Inc(OcclusionCategories[CategoryIndex].BoxQueries);
    end;

    if WasVisible then
    begin
      RenderShape(CollectedShape, Params, PassParams);
    end else
    begin
      { Object was not visible in the last frame.
        In this frame, only render it's bounding box, to test
        occlusion query. This is the speedup of using occlusion query:
        we render only bbox. }

      Utils.SceneMatrix := CollectedShape.SceneTransform;
      Utils.DrawBox(Shape.BoundingBox);
      if Params.InternalPass = 0 then
        Inc(Params.Statistics.BoxesOcclusionQueriedCount);
    end;

    glEndQuery(QueryTarget);

    Shape.OcclusionQueryAskedFrameId := TFramesPerSecond.RenderFrameId;
    Shape.OcclusionQueryViewIdentity := FViewIdentity;
    Shape.OcclusionQueryPass := Params.InternalPass;
    Shape.OcclusionQueryTransform := CollectedShape.SceneTransform;
  end else
  begin
    if WasVisible then
      RenderShape(CollectedShape, Params, PassParams);
  end;
end;

initialization
  OcclusionDiagnostics := GetEnvironmentVariable('REZVIVO_RENDER_DIAGNOSTICS') = '1';
  UseNonBlockingOcclusion := GetEnvironmentVariable('REZVIVO_LEGACY_OCCLUSION_WAIT') <> '1';
end.
