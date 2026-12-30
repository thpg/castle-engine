{
  Copyright 2003-2025 Michalis Kamburelis.

  This file is part of "Castle Game Engine".

  "Castle Game Engine" is free software; see the file COPYING.md,
  included in this distribution, for details about the copyright.

  "Castle Game Engine" is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.

  ----------------------------------------------------------------------------
}

{ Shape class for OpenGL rendering.
  @exclude Internal unit for CastleScene. }
unit CastleSceneInternalShape;

{$I castleconf.inc}

interface

uses Generics.Collections,
  X3DNodes, X3DFields, CastleImages, CastleVectors, CastleClassUtils,
  {$ifdef OpenGLES} CastleGLES, {$else} CastleGL, {$endif}
  CastleGLUtils, CastleInternalRenderer, CastleRenderOptions, CastleShapes,
  CastleTimeUtils, CastleRenderInstance, CastleBoxes, CastleFrustum, CastleUtils;

type
  { A conservative spatial group. Owned by the scene index; member shapes
    only keep borrowed pointers. Bounds include WHOLE member boxes, never
    just the grid cell. Queries are per view/pass; camera resets may prefetch
    and consume a ready current-frame query without reusing old visibility. }
  TStaticOcclusionGroup = class
  public
    Box: TBox3D;
    MemberCount: Integer;
    { An opt-in rigid object uses one complete bound for all its parts.
      Ordinary spatial cells still refine visibility per member shape. }
    WholeObject: Boolean;
    Category: String;
    Identity: Int64;
    IsCluster: Boolean;
    { Optional coarse gate for several complete rigid objects. Borrowed
      from the same index; the child retains its own precise query. }
    ParentGroup: TStaticOcclusionGroup;
    QueryId: TGLQuery;
    QueryAsked: Boolean;
    { The early collector and draw pass can consult the same GPU reply.
      Valid only for the current issue of QueryId. }
    QueryResultReady, QueryHit: Boolean;
    QueryFrame, EvaluatedFrame: Int64;
    EvaluatedFromParent: Boolean;
    QueryView, EvaluatedView: QWord;
    QueryPass, EvaluatedPass: Integer;
    QueryTransform, EvaluatedTransform: TMatrix4;
    PrefetchFrame: Int64;
    PrefetchView: QWord;
    PrefetchPass: Integer;
    PrefetchTransform: TMatrix4;
    CurrentPollCountdown: Integer;
    Visible: Boolean;
    { CPU-only, valid for one FilterVisible invocation, not a camera frame. }
    FrustumSerial: QWord;
    FrustumVisible: Boolean;
    FrustumRelation: TFrustumCollisionPossible;
    constructor Create;
    destructor Destroy; override;
  end;

  TWholeObjectFilter = function(const Group: TStaticOcclusionGroup;
    const SceneTransform: TMatrix4): Boolean of object;

  TStaticOcclusionIndex = class
  private
    type TActiveRun = record
      First, PastLast: Integer;
      Group: TStaticOcclusionGroup;
    end;
    var
    FGroups: {$ifdef FPC}specialize{$endif} TObjectList<TStaticOcclusionGroup>;
    FRevision, FGeometryRevision: QWord;
    FValid: Boolean;
    FActiveRevision, FFrustumSerial: QWord;
    FActiveValid: Boolean;
    FActiveCount, FRunCount: Integer;
    FActiveGroupBounds: TBox3D;
    FRuns: array of TActiveRun;
    FSelectedCategory: String;
    FSelectedRuns: array of Integer;
    FSelectedCount: Integer;
    procedure PrepareActiveRuns(const ActiveShapes: TShapeList;
      const ActiveRevision: QWord);
    function GetCount: Integer;
    function GetGroup(const Index: Integer): TStaticOcclusionGroup;
  public
    constructor Create;
    destructor Destroy; override;
    function Matches(const Revision, GeometryRevision: QWord): Boolean;
    procedure Build(const Shapes: TShapeList; const Revision, GeometryRevision: QWord);
    { Reject complete off-camera runs before testing individual shapes.
      Keep the original active/visible roster order, including ungrouped
      shapes. Caller must first validate Build's geometry/bounds revision,
      and supply the same local frustum as its ordinary visibility test. }
    procedure FilterVisible(const ActiveShapes: TShapeList;
      const ActiveRevision: QWord; const Frustum: TFrustum;
      const TestVisibility: TTestShapeVisibility; const Output: TShapeList;
      const FrustumOnlyPredicate: Boolean; const GroupFilter: TWholeObjectFilter;
      const SceneTransform: TMatrix4; const RequiredCategory: String = ''); overload;
    procedure FilterVisible(const ActiveShapes: TShapeList; const ActiveRevision: QWord;
      const Frustum: TFrustum; const TestVisibility: TTestShapeVisibility;
      const Output: TShapeList; const FrustumOnlyPredicate: Boolean = False); overload;
    property Count: Integer read GetCount;
    property Groups[const Index: Integer]: TStaticOcclusionGroup read GetGroup;
  end;

  { Shape within a scene rendered using OpenGL.
    This is TShape extended with some information needed by TCastleScene.
    Non-internal units never expose instances of this class. }
  TGLShape = class(TX3DRendererShape)
  strict private
    TexturesPrepared: Boolean;
    { Request from parent TCastleScene to call our PrepareResources at nearest
      convenient time. }
    procedure SchedulePrepareResources;
    function PrepareTexture(Shape: TShape; Texture: TAbstractTextureNode): Pointer;
    function UnprepareTexture(Shape: TShape; Texture: TAbstractTextureNode): Pointer;
    procedure UnprepareAllTextures;
  public
    PassedFrustumAndDistanceCulling: Boolean;

    { Used only when TCastleViewport.OcclusionCulling.
      OcclusionQueryId is GLObjectNone if not initialized yet.
      When it's GLObjectNone, value of OcclusionQueryAsked doesn't matter,
      OcclusionQueryAsked is always reset to @false when initializing
      OcclusionQueryId. }
    OcclusionQueryId: TGLQuery;
    OcclusionQueryAsked: boolean;
    OcclusionQueryAskedFrameId: TFrameId;
    OcclusionQueryViewIdentity: QWord;
    OcclusionQueryPass: Integer;
    OcclusionQueryTransform: TMatrix4;
    StaticOcclusionGroup: TStaticOcclusionGroup;
    OcclusionVisibleUntil: Int64;
    OcclusionVisibleView: QWord;
    OcclusionVisiblePass: Integer;
    OcclusionDiagnosticCategory: Integer;
    { A failed optional static batch stays on the native renderer until this
      shape changes or its GL context is recreated. No per-frame retries. }
    StaticInstanceRejected: Boolean;

    { Do not share the cache of this shape with other shapes.
      Offers tiny optimization when you know that this shape cannot be shared anyway.
      Never change it after initial render. }
    DisableSharedCache: Boolean;

    OverrideRenderOptions: TCastleRenderOptions;

    destructor Destroy; override;
    procedure Changed(const InactiveOnly: boolean;
      const Changes: TX3DChanges); override;
    procedure PrepareResources;
    { Partial scene warmup must not defer a cheap already-prepared shape. }
    property InternalTexturesPrepared: Boolean read TexturesPrepared;
    procedure GLContextClose;
  end;

  { Shape with additional information how to render it inside a world,
    that allows to render it independently of the containing TCastleScene.
    Meaning of fields follows the TShapesCollector.Add parameters.

    Implementation note: We tested whether remaking this to be a record
    makes sense for performance on https://github.com/michaliskambi/many-cubes/ .
    It doesn't. We would also lose the property of quick copy/replace
    (and we use it during sorting) and <> nil (used by shapes batching). }
  { Immutable selected opaque shape set. Its owner must be retained by every
    submitted InstanceValues packet. This avoids a template/asset refcycle. }
  TCastleInstanceTemplate = class
  private
    FShapes:array of TGLShape;
    FHasBlending:Boolean;
    FPreparedFrame:TFrameId;
    FSceneFrame:TFrameId;
    FPreparedScene,FPreparedFog:TObject;
    procedure ContextClose(Sender:TObject);
    function GetCount:Integer;
    function GetShape(Index:Integer):TGLShape;
  public
    constructor Create(const Shapes:array of TGLShape);
    destructor Destroy;override;
    procedure PrepareResources;
    function BeginSceneFrame(const Scene,Fog:TObject):Boolean;
    property Count:Integer read GetCount;
    property Shapes[Index:Integer]:TGLShape read GetShape;default;
    property HasBlending:Boolean read FHasBlending;
  end;
  TCollectedShape = class
    InstanceTemplate:TCastleInstanceTemplate;
    Shape: TGLShape;
    RenderOptions: TCastleRenderOptions;
    SceneTransform: TMatrix4;
    InstanceValues: ICastleRenderInstance;

    { An optimization hint, if @true it implies
      that SceneTransform for this Shape may change often,
      it may even change within the same frame (when the TCastleTransform
      is used many times in TAbstractRootTransform graph, e.g. through
      TCastleTransformReference).

      Value @true disables optimizations that try to assume the shape remains
      roughly in the same place, like using InsideLightRadius
      in TLightsRenderer.Render to eliminate lights from the shader code
      when the shape is outside of the light radius. }
    SceneTransformDynamic: Boolean;

    DepthRange: TDepthRange;
    ShadowVolumesReceiver: Boolean;

    { PATCH (Vatokat): this shape is a dedicated transparent shadow catcher —
      the shadow volume renderer gives it a depth-buffer presence (only for
      the z-fail counting) so it can receive shadows without any opaque
      surface behind. Generic transparent shapes never get this treatment
      (depth writes would corrupt their blending). Mirrors
      TCastleScene.ShadowCatcher. }
    ShadowCatcher: Boolean;

    { Scratch valid only between PrepareSortKeys and this list's Sort. Each
      pass refreshes it; it never relies on a previous camera/transform. }
    SortDistance: Single;
    SortEmpty: Boolean;

    { Should rendering this use blending (to account for partial transparency). }
    function UseBlending: Boolean;
    procedure Assign(const Source:TCollectedShape);
  end;

  TCollectedShapeList = class({$ifdef FPC}specialize{$endif} TObjectList<TCollectedShape>)
  strict private
    Camera: TViewVectors;
    procedure PrepareSortKeys(const ShapeSort: TShapeSortNoAuto);

    function CompareBackToFront2D(
      {$ifdef GENERICS_CONSTREF}constref{$else}const{$endif} ShapeA, ShapeB: TCollectedShape): Integer;
    function CompareBackToFront3DBox(
      {$ifdef GENERICS_CONSTREF}constref{$else}const{$endif} ShapeA, ShapeB: TCollectedShape): Integer;
    function CompareBackToFront3DOrigin(
      {$ifdef GENERICS_CONSTREF}constref{$else}const{$endif} A, B: TCollectedShape): Integer;
    function CompareBackToFront3DGround(
      {$ifdef GENERICS_CONSTREF}constref{$else}const{$endif} A, B: TCollectedShape): Integer;
    function CompareBackToFrontCustom(
      {$ifdef GENERICS_CONSTREF}constref{$else}const{$endif} A, B: TCollectedShape): Integer;

    function CompareFrontToBack2D(
      {$ifdef GENERICS_CONSTREF}constref{$else}const{$endif} A, B: TCollectedShape): Integer;
    function CompareFrontToBack3DBox(
      {$ifdef GENERICS_CONSTREF}constref{$else}const{$endif} A, B: TCollectedShape): Integer;
    function CompareFrontToBack3DOrigin(
      {$ifdef GENERICS_CONSTREF}constref{$else}const{$endif} A, B: TCollectedShape): Integer;
    function CompareFrontToBack3DGround(
      {$ifdef GENERICS_CONSTREF}constref{$else}const{$endif} A, B: TCollectedShape): Integer;
    function CompareFrontToBackCustom(
      {$ifdef GENERICS_CONSTREF}constref{$else}const{$endif} A, B: TCollectedShape): Integer;
  public
    { Used when ShapeSort is sortCustom for SortBackToFront or SortFrontToBack. }
    OnCustomShapeSort: TShapeSortEvent;

    { End a render pass without discarding the warmed list allocation.
      Owning lists and notification handlers keep normal removal semantics. }
    procedure ClearKeepCapacity;

    { Append borrowed render packets, retaining their order and evaluating
      the live material/options for this pass. The common concrete borrowed
      list needs no virtual notification or growth check for every item. }
    procedure AppendFiltered(const Source:TCollectedShapeList;
      const FilterTransparent,FilterShadowVolumesReceivers:TBooleanSet;
      const FilterOnlyShadowCatchers,FilterExcludeShadowCatchers:Boolean);

    { Sort shapes by distance to camera, farthest first.
      ShapeSort determines the sorting algorithm.
      See @link(TShapeSort) documentation. }
    procedure SortBackToFront(
      const ACamera: TViewVectors;
      const ShapeSort: TShapeSortNoAuto);

    { Sort shapes by distance to camera, closest first.
      ShapeSort determines the sorting algorithm.
      See @link(TShapeSort) documentation. }
    procedure SortFrontToBack(
      const ACamera: TViewVectors;
      const ShapeSort: TShapeSortNoAuto);
  end;

var
  UsePreparedShapeSort: Boolean = true;
  UseBorrowedShapeFilter: Boolean = true;
  ShapeSortDiagnostics: Boolean = false;
  ShapeSortKeyCount: QWord;
  ShapeSortPrepareSeconds: Double;
  StaticOcclusionIndexBuilds, StaticOcclusionIndexedShapes: QWord;
  UseStaticFrustumRuns: Boolean = True;
  StaticFrustumRunBuilds, StaticFrustumGroupTests, StaticFrustumSkippedShapes, StaticEarlyHiddenParts: QWord;

implementation

uses Generics.Defaults, Math, SysUtils,
  CastleScene, CastleInternalGLUtils, CastleApplicationProperties;

var NextGroupIdentity: Int64;

constructor TStaticOcclusionGroup.Create;
begin
  inherited;
  Identity := InterlockedIncrement64(NextGroupIdentity);
  Box := TBox3D.Empty;
  EvaluatedFrame := -1;
  PrefetchFrame := -1;
  Visible := True;
end;

destructor TStaticOcclusionGroup.Destroy;
begin
  FreeQuery(QueryId);
  inherited;
end;

constructor TStaticOcclusionIndex.Create;
begin
  inherited;
  FGroups := {$ifdef FPC}specialize{$endif} TObjectList<TStaticOcclusionGroup>.Create(True);
end;

destructor TStaticOcclusionIndex.Destroy;
begin
  FreeAndNil(FGroups);
  inherited;
end;

function TStaticOcclusionIndex.GetCount: Integer;
begin Result := FGroups.Count end;

function TStaticOcclusionIndex.GetGroup(const Index: Integer): TStaticOcclusionGroup;
begin Result := FGroups[Index] end;

function TStaticOcclusionIndex.Matches(const Revision, GeometryRevision: QWord): Boolean;
begin
  Result := FValid and (FRevision = Revision) and (FGeometryRevision = GeometryRevision);
end;

procedure TStaticOcclusionIndex.Build(const Shapes: TShapeList; const Revision, GeometryRevision: QWord);
const
  CellSize = 16.0;
  ObjectClusterSize = 32.0;
  CellLimit = 1048576;
var
  Cells: {$ifdef FPC}specialize{$endif} TDictionary<QWord, TStaticOcclusionGroup>;
  Clusters: {$ifdef FPC}specialize{$endif} TDictionary<QWord, TStaticOcclusionGroup>;
  Clustered: {$ifdef FPC}specialize{$endif} TList<TStaticOcclusionGroup>;
  Objects: {$ifdef FPC}specialize{$endif} TDictionary<TShapeTree, TStaticOcclusionGroup>;
  Ancestor: TShapeTree;
  Item: TShape;
  S: TGLShape;
  B: TBox3D;
  C: TVector3;
  X, Y, Z: Int64;
  Key: QWord;
  G, First, Parent: TStaticOcclusionGroup;
begin
  if Matches(Revision, GeometryRevision) then Exit;
  FValid := False;
  FActiveValid := False;
  FRunCount := 0;
  { Clear current borrowers BEFORE freeing old groups. Removed shapes have
    already been destroyed by CGE; never retain/dereference those pointers. }
  for Item in Shapes do
  begin
    S := TGLShape(Item);
    S.StaticOcclusionGroup := nil;
    { X3D transformation fast-path invalidates bounds without Shape.Changed. }
    S.OcclusionQueryViewIdentity := 0;
    S.OcclusionVisibleUntil := 0;
  end;
  FGroups.Clear;
  Cells := {$ifdef FPC}specialize{$endif} TDictionary<QWord, TStaticOcclusionGroup>.Create;
  Objects := {$ifdef FPC}specialize{$endif} TDictionary<TShapeTree, TStaticOcclusionGroup>.Create;
  Clusters := {$ifdef FPC}specialize{$endif} TDictionary<QWord, TStaticOcclusionGroup>.Create;
  Clustered := {$ifdef FPC}specialize{$endif} TList<TStaticOcclusionGroup>.Create;
  try
    for Item in Shapes do
    begin
      S := TGLShape(Item);
      if S.DynamicGeometry or (S.State.Skin <> nil) then Continue;
      B := S.BoundingBox;
      if B.IsEmpty then Continue;
      { Resolve the instance ancestor once when the index is built. A USE
        template can occur in many cars; the wrapper, not its shared X3D
        node or material, supplies the identity of this particular object. }
      Ancestor := S.ParentShapeTree;
      while Ancestor <> nil do
      begin
        if Ancestor is TShapeTreeTransform then
          if TShapeTreeTransform(Ancestor).TransformNode is TAbstractChildNode then
            if TAbstractChildNode(TShapeTreeTransform(Ancestor).TransformNode).
              MetadataBoolean['castle.occlusionWholeObject'] then Break;
        Ancestor := Ancestor.ParentShapeTree;
      end;
      if Ancestor <> nil then
      begin
        if not Objects.TryGetValue(Ancestor, G) then
        begin
          G := TStaticOcclusionGroup.Create;
          G.WholeObject := True;
          G.Category := TAbstractChildNode(TShapeTreeTransform(Ancestor).TransformNode).
            MetadataString['castle.occlusionCategory'];
          FGroups.Add(G); Objects.Add(Ancestor, G);
          if TAbstractChildNode(TShapeTreeTransform(Ancestor).TransformNode).
            MetadataBoolean['castle.occlusionWholeObjectCluster'] then Clustered.Add(G);
        end;
        G.Box.Include(B); Inc(G.MemberCount);
        S.StaticOcclusionGroup := G; Inc(StaticOcclusionIndexedShapes);
        Continue;
      end;
      if B.MaxSize > CellSize then Continue;
      C := B.Center;
      { Finite/range gate before Floor. Larger scenes retain ordinary culling. }
      if not ((Abs(C.X) < CellSize * CellLimit) and
              (Abs(C.Y) < CellSize * CellLimit) and
              (Abs(C.Z) < CellSize * CellLimit)) then Continue;
      X := Floor(C.X / CellSize); Y := Floor(C.Y / CellSize);
      Z := Floor(C.Z / CellSize);
      Key := QWord(X + CellLimit) or (QWord(Y + CellLimit) shl 21) or
        (QWord(Z + CellLimit) shl 42);
      if not Cells.TryGetValue(Key, G) then
      begin
        G := TStaticOcclusionGroup.Create;
        FGroups.Add(G); Cells.Add(Key, G);
      end;
      G.Box.Include(B);
      Inc(G.MemberCount);
      S.StaticOcclusionGroup := G;
      Inc(StaticOcclusionIndexedShapes);
    end;
    { A parking area can contain hundreds of fully hidden cars. Query a
      compact union before refining each car; retain complete object boxes
      and only build a parent where at least two objects share a cell. }
    for G in Clustered do
    begin
      if G.Box.MaxSize > ObjectClusterSize then Continue;
      C := G.Box.Center;
      if not ((Abs(C.X) < ObjectClusterSize * CellLimit) and
              (Abs(C.Y) < ObjectClusterSize * CellLimit) and
              (Abs(C.Z) < ObjectClusterSize * CellLimit)) then Continue;
      X := Floor(C.X / ObjectClusterSize); Y := Floor(C.Y / ObjectClusterSize);
      Z := Floor(C.Z / ObjectClusterSize);
      Key := QWord(X + CellLimit) or (QWord(Y + CellLimit) shl 21) or
        (QWord(Z + CellLimit) shl 42);
      if not Clusters.TryGetValue(Key, First) then
        Clusters.Add(Key, G)
      else
      begin
        Parent := First.ParentGroup;
        if Parent = nil then
        begin
          Parent := TStaticOcclusionGroup.Create;
          Parent.WholeObject := True;
          Parent.IsCluster := True;
          Parent.Category := First.Category;
          Parent.Box := First.Box; Parent.MemberCount := First.MemberCount;
          FGroups.Add(Parent); First.ParentGroup := Parent;
        end;
        Parent.Box.Include(G.Box); Inc(Parent.MemberCount, G.MemberCount);
        if Parent.Category <> G.Category then Parent.Category := '';
        G.ParentGroup := Parent;
      end;
    end;
  finally Clustered.Free; Clusters.Free; Objects.Free; Cells.Free end;
  FRevision := Revision;
  FGeometryRevision := GeometryRevision;
  FValid := True;
  Inc(StaticOcclusionIndexBuilds);
end;

procedure TStaticOcclusionIndex.PrepareActiveRuns(const ActiveShapes: TShapeList;
  const ActiveRevision: QWord);
var
  I: Integer;
  G: TStaticOcclusionGroup;
begin
  if FActiveValid and (FActiveRevision = ActiveRevision) and
    (FActiveCount = ActiveShapes.Count) then Exit;
  FActiveValid := False;
  FRunCount := 0;
  FActiveGroupBounds := TBox3D.Empty;
  FSelectedCategory := '';
  for I := 0 to ActiveShapes.Count - 1 do
  begin
    G := TGLShape(ActiveShapes[I]).StaticOcclusionGroup;
    { Small groups cost more than their ordinary individual tests. }
    if (G <> nil) and (G.MemberCount < 4) and not G.WholeObject then G := nil;
    if (FRunCount = 0) or (FRuns[FRunCount - 1].Group <> G) then
    begin
      if FRunCount = Length(FRuns) then
        SetLength(FRuns, Max(64, FRunCount * 2));
      FRuns[FRunCount].First := I;
      FRuns[FRunCount].Group := G;
      if G <> nil then FActiveGroupBounds.Include(G.Box);
      Inc(FRunCount);
    end;
    FRuns[FRunCount - 1].PastLast := I + 1;
  end;
  FActiveRevision := ActiveRevision;
  FActiveCount := ActiveShapes.Count;
  FActiveValid := True;
  Inc(StaticFrustumRunBuilds);
end;

procedure TStaticOcclusionIndex.FilterVisible(const ActiveShapes: TShapeList;
  const ActiveRevision: QWord; const Frustum: TFrustum;
  const TestVisibility: TTestShapeVisibility; const Output: TShapeList;
  const FrustumOnlyPredicate: Boolean);
begin
  FilterVisible(ActiveShapes, ActiveRevision, Frustum, TestVisibility, Output,
    FrustumOnlyPredicate, nil, TMatrix4.Identity);
end;

procedure TStaticOcclusionIndex.FilterVisible(const ActiveShapes: TShapeList;
  const ActiveRevision: QWord; const Frustum: TFrustum;
  const TestVisibility: TTestShapeVisibility; const Output: TShapeList;
  const FrustumOnlyPredicate: Boolean; const GroupFilter: TWholeObjectFilter;
  const SceneTransform: TMatrix4; const RequiredCategory: String);
var
  I, J, Slot, SelectedRunCount: Integer;
  G: TStaticOcclusionGroup;
  S: TShape;
  Inside: Boolean;

  function WholeObjectRelation(const Group: TStaticOcclusionGroup): TFrustumCollisionPossible;
  begin
    if Group.FrustumSerial <> FFrustumSerial then
    begin
      Result := fcSomeCollisionPossible;
      if Group.ParentGroup <> nil then
        Result := WholeObjectRelation(Group.ParentGroup);
      if Result = fcSomeCollisionPossible then
      begin
        Result := Frustum.Box3DCollisionPossible(Group.Box);
        Inc(StaticFrustumGroupTests);
      end;
      if (Result <> fcNoCollision) and Assigned(GroupFilter) and
         not GroupFilter(Group, SceneTransform) then Result := fcNoCollision;
      Group.FrustumRelation := Result;
      Group.FrustumVisible := Result <> fcNoCollision;
      Group.FrustumSerial := FFrustumSerial;
    end;
    Result := Group.FrustumRelation;
  end;

begin
  Assert(FValid);
  Assert(ActiveShapes <> Output);
  PrepareActiveRuns(ActiveShapes, ActiveRevision);
  Output.Clear;
  Output.AllocateAtLeast(ActiveShapes.Count);
  { If every eligible group is wholly inside this view, a flat native loop
    avoids a redundant group/run test for each visible shape. Ungrouped,
    dynamic and large shapes still receive their ordinary individual test.
    This is only a choice of loop, never acceptance of an untested shape. }
  if (RequiredCategory = '') and not Assigned(GroupFilter) and (FActiveGroupBounds.IsEmpty or
    (Frustum.Box3DCollisionPossible(FActiveGroupBounds) = fcInsideFrustum)) then
  begin
    if Assigned(TestVisibility) then
      for S in ActiveShapes do
      begin
        G := TGLShape(S).StaticOcclusionGroup;
        if (FrustumOnlyPredicate and (G <> nil) and G.WholeObject) or
          TestVisibility(S) then Output.Add(S);
      end
    else
      Output.AddRange(ActiveShapes);
    Exit;
  end;
  { A second viewport, reflection, shadow view or projection can use the same
    scene within one frame. Never reuse a frustum decision by FrameId. }
  if FFrustumSerial = High(QWord) then
  begin
    for G in FGroups do G.FrustumSerial := 0;
    FFrustumSerial := 0;
  end;
  Inc(FFrustumSerial);
  SelectedRunCount := FRunCount;
  if RequiredCategory <> '' then
  begin
    if FSelectedCategory <> RequiredCategory then
    begin
      FSelectedCount := 0;
      for I := 0 to FRunCount - 1 do
      begin
        G := FRuns[I].Group;
        if (G = nil) or not G.WholeObject or (G.Category <> RequiredCategory) then Continue;
        if FSelectedCount = Length(FSelectedRuns) then
          SetLength(FSelectedRuns, Max(32, FSelectedCount * 2));
        FSelectedRuns[FSelectedCount] := I;
        Inc(FSelectedCount);
      end;
      FSelectedCategory := RequiredCategory;
    end;
    SelectedRunCount := FSelectedCount;
  end;
  for Slot := 0 to SelectedRunCount - 1 do
  begin
    if RequiredCategory <> '' then I := FSelectedRuns[Slot] else I := Slot;
    G := FRuns[I].Group;
    Inside := False;
    if G <> nil then
    begin
      if G.WholeObject then
        Inside := WholeObjectRelation(G) = fcInsideFrustum
      else if G.FrustumSerial <> FFrustumSerial then
      begin
        G.FrustumVisible := Frustum.Box3DCollisionPossibleSimple(G.Box);
        G.FrustumSerial := FFrustumSerial;
        Inc(StaticFrustumGroupTests);
      end;
      if not G.FrustumVisible then
      begin
        Inc(StaticFrustumSkippedShapes, FRuns[I].PastLast - FRuns[I].First);
        Continue;
      end;
    end;
    { Full object bounds include every part. Only the caller that proves
      its predicate is JUST this frustum test may skip per-part tests.
      Custom predicates and distance checks keep their original callback.
      Ancestor/LOD activity and member order remain in ActiveShapes. }
    if Assigned(TestVisibility) and not (Inside and FrustumOnlyPredicate) then
      for J := FRuns[I].First to FRuns[I].PastLast - 1 do
      begin
        S := ActiveShapes[J];
        if TestVisibility(S) then Output.Add(S);
      end
    else
      for J := FRuns[I].First to FRuns[I].PastLast - 1 do
        Output.Add(ActiveShapes[J]);
  end;
end;

{ TGLShape --------------------------------------------------------------- }

destructor TGLShape.Destroy;
begin
  inherited;
end;

procedure TGLShape.Changed(const InactiveOnly: boolean;
  const Changes: TX3DChanges);
begin
  inherited;
  StaticInstanceRejected := False;

  OcclusionVisibleUntil := 0;
  { A ready result still belongs to the previous target. Do not reuse it,
    but keep ownership of any pending query until the GPU has finished. }
  OcclusionQueryViewIdentity := 0;

  if Cache <> nil then
  begin
    { Ignore changes that don't affect prepared arrays,
      like transformation, clip planes and everything else that is applied
      by renderer every time, and doesn't affect TGeometryArrays. }

    if Changes * [
         chCoordinate,
         chNormal,
         chTangent
       ] <> [] then
    begin
      Cache.InvalidateVertexData([vtCoordinate]);

      { Note: When bump mapping is used, upon changing normals -> we need to recalculate tangents.
        But that is already covered: tangents are also part of vtCoordinate. }
    end;

    { Note that Changes may contain both chCoordinate and chTextureCoordinate
      (e.g. in case of batching)
      in which case both "if" clauses should be entered.

      About chTextureImage:
      We regenerate arrays when chTextureImage occurred,
      because it means that potentially non-existing texture (e.g. ImageTexture
      with empty url, or invalid url) changed to existing (if you set correct
      ImageTexture.url). This means that number of texture coordinates
      we need to make has changed.
      Testcase "animate_symbols", using Unholy spell effect animations.

      TODO: Actually Cache.InvalidateVertexData is often not necessary in case of chTextureImage.
      It's only necessary when texture existence changed.
      This could be optimized more.
    }
    if Changes * [
         chTextureImage,
         chVisibleVRML1State,
         chGeometryVRML1State,
         chColorNode,
         chTextureCoordinate,
         chGeometry,
         chGeometryFontChanged,
         chFontStyle,
         chFontStyleFontChanged,
         chWireframe
       ] <> [] then
      Cache.InvalidateVertexData(AllVboTypes);
  end;

  if Changes * [
       chTextureImage,
       chTextureRendererProperties,
       { Needed to make TCastleText.CustomFont change applied OK,
         otherwise TCastleText could be rendered without blending. }
       chFontStyleFontChanged
     ] <> [] then
  begin
    { Make next PrepareResources prepare all textures.

      Testcase 1:
      - castle-model-viewer
      - open demo-models/rendered_texture/rendered_texture_tweak_size.x3dv
      - use s / S
      - without this fix, texture would change to none, and never again
        update RenderedTexture contents.

      Testcase 2, showing we need to unprepare *all* textures,
      not only e.g. State.MainTexture:
      - Use TCastleImageTransform with both Texture and TextureNormalMap,
        Repeat = 1 1
      - Change Repeat to 100 100 (changes boundaryModeS/T on TTexturePropertiesNode,
        which should eventually call chTextureRendererProperties
        on all shapes using the associated texture).
      - Without unpreparing all (if we would e.g. unprepare only
        State.MainTexture), we would see wrong lighting, as normalmap
        would use clamp instead of repeat.
    }
    UnprepareAllTextures;
    { Make sure PrepareResources is actually called soon. }
    SchedulePrepareResources;
  end;
end;

function TGLShape.UnprepareTexture(Shape: TShape; Texture: TAbstractTextureNode): Pointer;
begin
  Result := nil; // let EnumerateTextures to enumerate all textures

  { Do not call TTextureResources.Unprepare
    (which would do Texture.InternalRendererResourceFree in the end)
    when Texture is TInternalReusedPixelTextureNode,
    since this texture may be reused by other scenes.

    Testcase:
    - create in editor viewport, add TCastleText
    - add another TCastleText
    - remove one (any one) TCastleText --
      the other TCastleText display will be broken
      if condition "if not (Texture is TInternalReusedPixelTextureNode) then"
      below gets removed.
  }
  if not (Texture is TInternalReusedPixelTextureNode) then
    TTextureResources.Unprepare(Texture);
end;

function TGLShape.PrepareTexture(Shape: TShape; Texture: TAbstractTextureNode): Pointer;
var
  RenderOptions: TCastleRenderOptions;
begin
  Result := nil; // let EnumerateTextures to enumerate all textures

  // This method only captures textures on this shape
  Assert(Shape = Self);

  // TODO: add and always depend on local RenderOptions field, not ParentScene? or we need ParentScene anyway?
  if OverrideRenderOptions <> nil then
    RenderOptions := OverrideRenderOptions
  else
    RenderOptions := TCastleScene(ParentScene).RenderOptions;
  Assert(RenderOptions <> nil);

  TTextureResources.Prepare(RenderOptions, Texture);
end;

procedure TGLShape.PrepareResources;
begin
  if not TexturesPrepared then
  begin
    TexturesPrepared := true;
    EnumerateTextures({$ifdef FPC}@{$endif} PrepareTexture);
  end;
end;

procedure TGLShape.UnprepareAllTextures;
begin
  if TexturesPrepared then
  begin
    TexturesPrepared := false;
    EnumerateTextures({$ifdef FPC}@{$endif} UnprepareTexture);
  end;
end;

procedure TGLShape.GLContextClose;

  { Free Arrays and Vbo of all shapes. }
  procedure FreeCaches;
  var
    Pass: TTotalRenderingPass;
    I: Integer;
  begin
    if Cache <> nil then
    begin
      RendererCache.Shape_DecReference(Self, Cache);
      Assert(Cache = nil, 'At the end of GLContextClose, Cache should be nil');
    end;

    for Pass := Low(Pass) to High(Pass) do
    begin
      if ProgramCache[Pass] <> nil then
        RendererCache.Program_DecReference(ProgramCache[Pass]);
      for I := 0 to High(ProgramCacheVariants[Pass]) do
        if ProgramCacheVariants[Pass][I] <> nil then
          RendererCache.Program_DecReference(ProgramCacheVariants[Pass][I]);
      ProgramCacheVariants[Pass] := nil;
      Assert(ProgramCache[Pass] = nil, 'At the end of GLContextClose, all ProgramCache[Pass] should be nil');
    end;
  end;

begin
  UnprepareAllTextures;
  FreeCaches;
  StaticInstanceRejected := False;
  FreeQuery(OcclusionQueryId);
  OcclusionQueryAsked := False;
  OcclusionVisibleUntil := 0;
  StaticOcclusionGroup := nil;
end;

procedure TGLShape.SchedulePrepareResources;
begin
  if ParentScene <> nil then
    TCastleScene(ParentScene).InternalSchedulePrepareResources;
end;

{ TCollectedShape ---------------------------------------------------------- }

constructor TCastleInstanceTemplate.Create(const Shapes:array of TGLShape);
var I:Integer;
begin
  inherited Create;
  SetLength(FShapes,Length(Shapes));
  for I:=0 to High(Shapes)do begin
    if Shapes[I]=nil then raise EArgumentException.Create('Nil instance template shape');
    FShapes[I]:=Shapes[I];
    if Shapes[I].AlphaChannel=acBlending then FHasBlending:=True;
  end;
  FPreparedFrame:=High(TFrameId);
  FSceneFrame:=High(TFrameId);
  ApplicationProperties.OnGLContextCloseObject.Add({$ifdef FPC}@{$endif}ContextClose);
end;
destructor TCastleInstanceTemplate.Destroy;
begin
  ApplicationProperties.OnGLContextCloseObject.Remove({$ifdef FPC}@{$endif}ContextClose);
  inherited;
end;
procedure TCastleInstanceTemplate.ContextClose(Sender:TObject);
begin FPreparedFrame:=High(TFrameId);FSceneFrame:=High(TFrameId) end;
function TCastleInstanceTemplate.BeginSceneFrame(const Scene,Fog:TObject):Boolean;
begin
  Result:=(FSceneFrame<>TFramesPerSecond.RenderFrameId)or
    (FPreparedScene<>Scene)or(FPreparedFog<>Fog);
  if Result then begin
    FSceneFrame:=TFramesPerSecond.RenderFrameId;FPreparedScene:=Scene;FPreparedFog:=Fog;
  end;
end;
procedure TCastleInstanceTemplate.PrepareResources;
var I:Integer;
begin
  if FPreparedFrame=TFramesPerSecond.RenderFrameId then Exit;
  for I:=0 to High(FShapes)do FShapes[I].PrepareResources;
  FPreparedFrame:=TFramesPerSecond.RenderFrameId;
end;
function TCastleInstanceTemplate.GetCount:Integer;
begin Result:=Length(FShapes) end;
function TCastleInstanceTemplate.GetShape(Index:Integer):TGLShape;
begin Result:=FShapes[Index] end;

procedure TCollectedShape.Assign(const Source:TCollectedShape);
begin
  InstanceTemplate:=Source.InstanceTemplate;
  Shape:=Source.Shape;RenderOptions:=Source.RenderOptions;
  SceneTransform:=Source.SceneTransform;InstanceValues:=Source.InstanceValues;
  SceneTransformDynamic:=Source.SceneTransformDynamic;DepthRange:=Source.DepthRange;
  ShadowVolumesReceiver:=Source.ShadowVolumesReceiver;ShadowCatcher:=Source.ShadowCatcher;
end;

function TCollectedShape.UseBlending: Boolean;
begin
  { When RenderOptions.Blending=false, treat all shapes as opaque.
    Same for RenderOptions.Mode = rmSolidColor. }
  if (not RenderOptions.Blending) or (RenderOptions.Mode = rmSolidColor) then
    Exit(false);

  Result := Shape.AlphaChannel = acBlending;
end;

{ TCollectedShapeList ---------------------------------------------------------- }

procedure TCollectedShapeList.ClearKeepCapacity;
begin
  {$ifdef FPC}
  { FPC TList.Clear copies the deleted range, notifies each entry and then
    releases capacity. Our common render lists borrow raw shape pointers and
    have no observers: clear those pointers directly without a temporary
    array or repeated allocation on the next shadow/colour pass. }
  if not OwnsObjects and not Assigned(OnNotify) then
  begin
    if FLength > 0 then FillChar(FItems[0], FLength * SizeOf(TCollectedShape), 0);
    FLength := 0;
    Exit;
  end;
  {$endif}
  Count := 0;
end;

procedure TCollectedShapeList.AppendFiltered(const Source:TCollectedShapeList;
  const FilterTransparent,FilterShadowVolumesReceivers:TBooleanSet;
  const FilterOnlyShadowCatchers,FilterExcludeShadowCatchers:Boolean);
var
  I:Integer;
  Item:TCollectedShape;
begin
  {$ifdef FPC}
  if UseBorrowedShapeFilter and(ClassType=TCollectedShapeList) and
    not OwnsObjects and not Assigned(OnNotify) and(Source<>Self) and
    (Source.FLength<=High(Integer)-FLength) then
  begin
    if Capacity<FLength+Source.FLength then Capacity:=FLength+Source.FLength;
    for I:=0 to Source.FLength-1 do
    begin
      Item:=Source.FItems[I];
      if (Item.UseBlending in FilterTransparent) and
        (Item.ShadowVolumesReceiver in FilterShadowVolumesReceivers) and
        ((not FilterOnlyShadowCatchers)or Item.ShadowCatcher) and
        ((not FilterExcludeShadowCatchers)or not Item.ShadowCatcher)then
      begin
        FItems[FLength]:=Item;
        Inc(FLength);
      end;
    end;
    Exit;
  end;
  {$endif}
  { Preserve ownership and notifications for ordinary/user-supplied lists. }
  for Item in Source do
    if (Item.UseBlending in FilterTransparent) and
      (Item.ShadowVolumesReceiver in FilterShadowVolumesReceivers) and
      ((not FilterOnlyShadowCatchers)or Item.ShadowCatcher) and
      ((not FilterExcludeShadowCatchers)or not Item.ShadowCatcher)then Add(Item);
end;

type
  TCollectedShapeComparer = {$ifdef FPC}specialize{$endif} TComparer<TCollectedShape>;

procedure TCollectedShapeList.PrepareSortKeys(const ShapeSort: TShapeSortNoAuto);
var
  Item: TCollectedShape;
  Box: TBox3D;
  Point: TVector3;
  Started: TTimerResult;
begin
  if not UsePreparedShapeSort or (ShapeSort in [sortNone, sortCustom]) then Exit;
  if ShapeSortDiagnostics then Started := Timer;
  for Item in Self do
  begin
    Item.SortEmpty := false;
    case ShapeSort of
      sort2D, sort3D, sort3DVerticalBillboards:
        begin
          Box := Item.Shape.BoundingBox;
          Item.SortEmpty := Box.IsEmpty;
          if Item.SortEmpty then begin Item.SortDistance := 0; Continue; end;
          if ShapeSort = sort2D then
            Item.SortDistance := Item.SceneTransform.MultPoint(Box.Data[0]).Z
          else
            Item.SortDistance := TVector3.DotProduct(
              Item.SceneTransform.MultPoint(Box.Center), Camera.Direction);
        end;
      sort3DOrigin, sort3DGround:
        begin
          Point := (Item.SceneTransform * Item.Shape.OriginalState.Transformation.Transform).MultPoint(TVector3.Zero);
          if ShapeSort = sort3DGround then Point.Y := 0;
          Item.SortDistance := TVector3.DotProduct(Point, Camera.Direction);
        end;
    end;
  end;
  if ShapeSortDiagnostics then
  begin
    Inc(ShapeSortKeyCount, Count);
    ShapeSortPrepareSeconds := ShapeSortPrepareSeconds + Started.ElapsedTime;
  end;
end;

function TCollectedShapeList.CompareBackToFront2D(
  {$ifdef GENERICS_CONSTREF}constref{$else}const{$endif} ShapeA, ShapeB: TCollectedShape): Integer;
var
  A, B: TBox3D;

  { Representative point of ShapeA in world coordinates.
    Call only if ShapeA bbox is not empty. }
  function APoint: TVector3;
  begin
    Result := ShapeA.SceneTransform.MultPoint(A.Data[0]);
  end;

  { Representative point of ShapeA in world coordinates.
    Call only if ShapeB bbox is not empty. }
  function BPoint: TVector3;
  begin
    Result := ShapeB.SceneTransform.MultPoint(B.Data[0]);
  end;

begin
  if UsePreparedShapeSort then
  begin
    if (not ShapeA.SortEmpty) and (ShapeB.SortEmpty or (ShapeA.SortDistance < ShapeB.SortDistance)) then Exit(-1);
    if (not ShapeB.SortEmpty) and (ShapeA.SortEmpty or (ShapeB.SortDistance < ShapeA.SortDistance)) then Exit(1);
    Exit(0);
  end;
  A := ShapeA.Shape.BoundingBox;
  B := ShapeB.Shape.BoundingBox;

  { Note that we ignore camera position/direction for 2D comparison.
    We merely look at Z coordinates.
    This way looking at 2D Spine scene from the other side is also Ok.

    For speed, we don't look at bounding box .Center, only at .Data[0].
    The assumption here is that shape is thin 2D, and it doesn't really
    matter if we look at min,max or center point if we only compare Z.

      BoundingBox.Data[0].Z ~=
      BoundingBox.Data[1].Z ~=
      BoundingBox.Center.Z .
  }

  if (not A.IsEmpty) and
    ( B.IsEmpty or
      ( APoint.Z < BPoint.Z )) then
    Result := -1
  else
  if (not B.IsEmpty) and
    ( A.IsEmpty or
      ( BPoint.Z < APoint.Z )) then
    Result :=  1
  else
    Result :=  0;
end;

function TCollectedShapeList.CompareBackToFront3DBox(
  {$ifdef GENERICS_CONSTREF}constref{$else}const{$endif} ShapeA, ShapeB: TCollectedShape): Integer;
var
  A, B: TBox3D;

  { Center of ShapeA in world coordinates.
    Call only if ShapeA bbox is not empty. }
  function ACenter: TVector3;
  begin
    Result := ShapeA.SceneTransform.MultPoint(A.Center);
  end;

  { Center of ShapeB in world coordinates.
    Call only if ShapeB bbox is not empty. }
  function BCenter: TVector3;
  begin
    Result := ShapeB.SceneTransform.MultPoint(B.Center);
  end;

begin
  if UsePreparedShapeSort then
  begin
    if (not ShapeA.SortEmpty) and (ShapeB.SortEmpty or (ShapeA.SortDistance > ShapeB.SortDistance)) then Exit(-1);
    if (not ShapeB.SortEmpty) and (ShapeA.SortEmpty or (ShapeB.SortDistance > ShapeA.SortDistance)) then Exit(1);
    Exit(0);
  end;
  { We always treat empty box as closer than non-empty.
    And two empty boxes are always equal.

    Remember that code below must make sure that Result = 0
    for equal elements (Sort may depend on this). So A > B only when:
    - A empty, and B non-empty
    - both non-empty, and A closer

    We compare distances using
      TVector3.DotProduct(..., Camera.Direction)
    instead of
      PointsDistance(...., Camera.Translation)

    This way algorithm works reliably also for completely flat models
    (like Spine animations or images) aligned to camera as billboards,
    in 3D, with any camera direction.
  }

  A := ShapeA.Shape.BoundingBox;
  B := ShapeB.Shape.BoundingBox;

  if (not A.IsEmpty) and
    ( B.IsEmpty or
      ( TVector3.DotProduct(ACenter, Camera.Direction) >
        TVector3.DotProduct(BCenter, Camera.Direction))) then
    Result := -1
  else
  if (not B.IsEmpty) and
    ( A.IsEmpty or
      ( TVector3.DotProduct(BCenter, Camera.Direction) >
        TVector3.DotProduct(ACenter, Camera.Direction))) then
    Result :=  1
  else
    Result :=  0;
end;

function TCollectedShapeList.CompareBackToFront3DOrigin(
  {$ifdef GENERICS_CONSTREF}constref{$else}const{$endif} A, B: TCollectedShape): Integer;
var
  PointA, PointB: TVector3;
begin
  if UsePreparedShapeSort then Exit(Sign(B.SortDistance - A.SortDistance));
  PointA := (A.SceneTransform * A.Shape.OriginalState.Transformation.Transform).MultPoint(TVector3.Zero);
  PointB := (B.SceneTransform * B.Shape.OriginalState.Transformation.Transform).MultPoint(TVector3.Zero);
  Result := Sign(
    TVector3.DotProduct(PointB, Camera.Direction) -
    TVector3.DotProduct(PointA, Camera.Direction));
end;

function TCollectedShapeList.CompareBackToFront3DGround(
  {$ifdef GENERICS_CONSTREF}constref{$else}const{$endif} A, B: TCollectedShape): Integer;
var
  PointA, PointB: TVector3;
begin
  if UsePreparedShapeSort then Exit(Sign(B.SortDistance - A.SortDistance));
  { TODO: what's more efficient - MultTransform 2x, or multiply matrix + MultTransform? }
  PointA := (A.SceneTransform * A.Shape.OriginalState.Transformation.Transform).MultPoint(TVector3.Zero);
  PointB := (B.SceneTransform * B.Shape.OriginalState.Transformation.Transform).MultPoint(TVector3.Zero);
  PointA.Y := 0;
  PointB.Y := 0;
  Result := Sign(
    TVector3.DotProduct(PointB, Camera.Direction) -
    TVector3.DotProduct(PointA, Camera.Direction));
end;

function TCollectedShapeList.CompareBackToFrontCustom(
  {$ifdef GENERICS_CONSTREF}constref{$else}const{$endif} A, B: TCollectedShape): Integer;
begin
  Result := OnCustomShapeSort(Camera,
    A.Shape, B.Shape,
    A.RenderOptions, B.RenderOptions,
    A.SceneTransform, B.SceneTransform
  );
end;

procedure TCollectedShapeList.SortBackToFront(
  const ACamera: TViewVectors;
  const ShapeSort: TShapeSortNoAuto);
begin
  Camera := ACamera;

  { sort3DVerticalBillboards is just like sort3D,
    but project camera direction on Y=0 plane. }
  if ShapeSort = sort3DVerticalBillboards then
    Camera.Direction.Y := 0;

  PrepareSortKeys(ShapeSort);

  case ShapeSort of
    sort2D      : Sort(TCollectedShapeComparer.Construct({$ifdef FPC}@{$endif} CompareBackToFront2D));
    sort3DVerticalBillboards,
    sort3D      : Sort(TCollectedShapeComparer.Construct({$ifdef FPC}@{$endif} CompareBackToFront3DBox));
    sort3DOrigin: Sort(TCollectedShapeComparer.Construct({$ifdef FPC}@{$endif} CompareBackToFront3DOrigin));
    sort3DGround: Sort(TCollectedShapeComparer.Construct({$ifdef FPC}@{$endif} CompareBackToFront3DGround));
    sortCustom  :
      begin
        // does not sort if OnCustomShapeSort unassigned
        if Assigned(OnCustomShapeSort) then
          Sort(TCollectedShapeComparer.Construct({$ifdef FPC}@{$endif} CompareBackToFrontCustom));
      end;
    else ;
  end;
end;

function TCollectedShapeList.CompareFrontToBack2D(
  {$ifdef GENERICS_CONSTREF}constref{$else}const{$endif} A, B: TCollectedShape): Integer;
begin
  Result := -CompareBackToFront2D(A, B);
end;

function TCollectedShapeList.CompareFrontToBack3DBox(
  {$ifdef GENERICS_CONSTREF}constref{$else}const{$endif} A, B: TCollectedShape): Integer;
begin
  Result := -CompareBackToFront3DBox(A, B);
end;

function TCollectedShapeList.CompareFrontToBack3DOrigin(
  {$ifdef GENERICS_CONSTREF}constref{$else}const{$endif} A, B: TCollectedShape): Integer;
begin
  Result := -CompareBackToFront3DOrigin(A, B);
end;

function TCollectedShapeList.CompareFrontToBack3DGround(
  {$ifdef GENERICS_CONSTREF}constref{$else}const{$endif} A, B: TCollectedShape): Integer;
begin
  Result := -CompareBackToFront3DGround(A, B);
end;

function TCollectedShapeList.CompareFrontToBackCustom(
  {$ifdef GENERICS_CONSTREF}constref{$else}const{$endif} A, B: TCollectedShape): Integer;
begin
  Result := -CompareBackToFrontCustom(A, B);
end;

procedure TCollectedShapeList.SortFrontToBack(
  const ACamera: TViewVectors;
  const ShapeSort: TShapeSortNoAuto);
begin
  Camera := ACamera;

  { sort3DVerticalBillboards is just like sort3D,
    but project camera direction on Y=0 plane. }
  if ShapeSort = sort3DVerticalBillboards then
    Camera.Direction.Y := 0;

  PrepareSortKeys(ShapeSort);

  case ShapeSort of
    sort2D      : Sort(TCollectedShapeComparer.Construct({$ifdef FPC}@{$endif} CompareFrontToBack2D));
    sort3DVerticalBillboards,
    sort3D      : Sort(TCollectedShapeComparer.Construct({$ifdef FPC}@{$endif} CompareFrontToBack3DBox));
    sort3DOrigin: Sort(TCollectedShapeComparer.Construct({$ifdef FPC}@{$endif} CompareFrontToBack3DOrigin));
    sort3DGround: Sort(TCollectedShapeComparer.Construct({$ifdef FPC}@{$endif} CompareFrontToBack3DGround));
    sortCustom  :
      begin
        // does not sort if OnCustomShapeSort unassigned
        if Assigned(OnCustomShapeSort) then
          Sort(TCollectedShapeComparer.Construct({$ifdef FPC}@{$endif} CompareFrontToBackCustom));
      end;
    else ;
  end;
end;

initialization
  UsePreparedShapeSort := GetEnvironmentVariable('REZVIVO_LEGACY_SHAPE_SORT') <> '1';
  UseStaticFrustumRuns := GetEnvironmentVariable('REZVIVO_STATIC_FRUSTUM_RUNS') <> '0';
  ShapeSortDiagnostics := GetEnvironmentVariable('REZVIVO_RENDER_DIAGNOSTICS') = '1';
end.
