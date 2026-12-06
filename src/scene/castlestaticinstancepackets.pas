{ Pass-local packets for repeated rigid geometry. The owning scene and its
  original shapes remain authoritative for LOD, visibility, RTX and collisions.
  Only already visible, compatible opaque submissions are combined. }
unit CastleStaticInstancePackets;
{$I castleconf.inc}
interface
uses Classes, SysUtils, Generics.Collections, CastleVectors, CastleRenderInstance,
  CastleSceneInternalShape, CastleInstanceParameters, CastleRenderOptions;

type
  TStaticInstanceFrame = class
  private
    FPackets: {$ifdef FPC}specialize{$endif} TDictionary<String, ICastleRenderInstance>;
    FShapes, FPool, FRigidColors: TCollectedShapeList;
    FUsed: Integer;
    function PacketKey(const Source:TCollectedShape):String;
  public
    constructor Create;
    destructor Destroy; override;
    class function Accepts(const Source:TCollectedShape):Boolean;
    function Add(const Source:TCollectedShape):Boolean;
    { Call only after the draw batcher has released all pass-local bindings. }
    procedure Clear;
    property Shapes:TCollectedShapeList read FShapes;
    property RigidColors:TCollectedShapeList read FRigidColors;
  end;

var
  UseStaticInstancing:Boolean=True;
  { Only a sliced, isolated representative may prepare a static batch. }
  PreparingStaticInstanceVariant:Boolean=False;
  StaticInstanceAccepted,StaticInstanceBatchesDrawn,StaticInstanceFallbacks:QWord;
  StaticInstanceBuildSeconds, StaticInstanceDrawSeconds,
    StaticInstanceReleaseSeconds: Double;

implementation
uses X3DNodes, X3DFields, CastleImages;

type
  TStaticDrawPacket=class(TInterfacedObject,ICastleRenderInstance,
    ICastleInstanceParameters,ICastleStaticRenderInstance)
  private
    FSource:TGLShape;
    FLayout:TInstanceParameterLayout;
    FValues:TInstanceParameterVectors;
    FCaches:ICastleRenderInstanceCaches;
    FRevision:QWord;
    procedure AddEffect(const Node:TX3DNode);
  public
    constructor Create(const Source:TGLShape);
    destructor Destroy; override;
    function ResolveValue(const Source:TObject):TObject;
    function ShapeTransform(const Source:TObject;const Default:TMatrix4):TMatrix4;
    function PoseRevision:QWord;
    function UniformRevision:QWord;
    function ResolveCache(const Source:TObject;
      const CacheClass:TCastleRenderInstanceCacheClass):TCastleRenderInstanceCache;
    function ParameterLayout:TInstanceParameterLayout;
    function ParameterValues:PVector4;
    function ParameterRevision:QWord;
    function CanonicalShape:TObject;
  end;

procedure TStaticDrawPacket.AddEffect(const Node:TX3DNode);
var E:TEffectNode;F:TX3DField;N:TX3DNode;I:Integer;
begin
  if not(Node is TEffectNode)then Exit;
  E:=TEffectNode(Node);
  if not E.Enabled or(E.InterfaceDeclarations=nil)then Exit;
  for I:=0 to E.InterfaceDeclarations.Count-1 do begin
    F:=E.InterfaceDeclarations[I].Field;
    if F=nil then Continue;
    if F is TSFNode then begin
      N:=TSFNode(F).Value;
      { Static image textures remain native samplers. Floating palettes would
        require the actor texture-filter contract; leave those draws native. }
      if(N is TPixelTextureNode)and
        (TPixelTextureNode(N).FdImage.Value is TRGBAlphaFloatImage)then
        raise EInstanceBatchUnsupported.Create('Static floating palette');
    end else if FLayout.AddSource(F)<0 then
      raise EInstanceBatchUnsupported.Create('Unsupported static effect field');
  end;
end;

constructor TStaticDrawPacket.Create(const Source:TGLShape);
var M:TPhysicalMaterialNode;I:Integer;
begin
  inherited Create;
  FSource:=Source;FLayout:=TInstanceParameterLayout.Create;
  FCaches:=TCastleRenderInstanceCaches.Create;
  FRevision:=NextRenderInstanceUniformRevision;
  M:=TPhysicalMaterialNode(Source.State.Appearance.Material);
  FLayout.AddSource(M.FdBaseColor);FLayout.AddSource(M.FdTransparency);
  FLayout.AddSource(M.FdEmissiveColor);FLayout.AddSource(M.FdMetallic);
  FLayout.AddSource(M.FdRoughness);
  for I:=0 to Source.State.Appearance.FdEffects.Count-1 do
    AddEffect(Source.State.Appearance.FdEffects[I]);
  if Source.State.Effects<>nil then
    for I:=0 to Source.State.Effects.Count-1 do AddEffect(Source.State.Effects[I]);
  { Snapshot CURRENT pass values. In particular an RTX normal/depth capture
    must not reuse the rz_capture or camera values of the preceding color pass. }
  for I:=0 to FLayout.Count-1 do
    if not FLayout.Pack(I,FLayout.Entries[I].Source,FValues)then
      raise EInstanceBatchUnsupported.Create('Invalid static parameter layout');
end;

destructor TStaticDrawPacket.Destroy;
begin FCaches:=nil;FLayout.Free;inherited end;
function TStaticDrawPacket.ResolveValue(const Source:TObject):TObject;
begin Result:=Source end;
function TStaticDrawPacket.ShapeTransform(const Source:TObject;const Default:TMatrix4):TMatrix4;
begin Result:=Default end;
function TStaticDrawPacket.PoseRevision:QWord;
begin Result:=FRevision end;
function TStaticDrawPacket.UniformRevision:QWord;
begin Result:=FRevision end;
function TStaticDrawPacket.ParameterRevision:QWord;
begin Result:=FRevision end;
function TStaticDrawPacket.ResolveCache(const Source:TObject;
  const CacheClass:TCastleRenderInstanceCacheClass):TCastleRenderInstanceCache;
begin Result:=FCaches.Resolve(Source,CacheClass) end;
function TStaticDrawPacket.ParameterLayout:TInstanceParameterLayout;
begin Result:=FLayout end;
function TStaticDrawPacket.ParameterValues:PVector4;
begin if Length(FValues)=0 then Result:=nil else Result:=@FValues[0] end;
function TStaticDrawPacket.CanonicalShape:TObject;
begin Result:=FSource end;

constructor TStaticInstanceFrame.Create;
begin
  inherited;
  FPackets:={$ifdef FPC}specialize{$endif} TDictionary<String,ICastleRenderInstance>.Create;
  FShapes:=TCollectedShapeList.Create(False);FPool:=TCollectedShapeList.Create(True);
  FRigidColors:=TCollectedShapeList.Create(False);
end;
destructor TStaticInstanceFrame.Destroy;
begin Clear;FRigidColors.Free;FPool.Free;FShapes.Free;FPackets.Free;inherited end;

class function TStaticInstanceFrame.Accepts(const Source:TCollectedShape):Boolean;
var S:TGLShape;
begin
  Result:=False;
  if(Source=nil)or(Source.RenderOptions=nil)or(Source.Shape=nil)then Exit;
  if(Source.InstanceValues<>nil)or(Source.InstanceTemplate<>nil)or
    Source.SceneTransformDynamic or Source.ShadowCatcher or Source.UseBlending or
    (Source.RenderOptions.Mode<>rmFull)or not Source.RenderOptions.Lighting or
    (Source.RenderOptions.WireframeEffect<>weNormal)then Exit;
  S:=Source.Shape;
  if(S=nil)or(S.Cache=nil)or S.StaticInstanceRejected or S.DynamicGeometry or(S.State.Skin<>nil)or
    (S.State.Appearance=nil)or not(S.State.Appearance.Material is TPhysicalMaterialNode)or
    (S.State.Appearance.FdShaders.Count<>0)or
    ((S.State.ClipPlanes<>nil)and(S.State.ClipPlanes.Count<>0))or
    ((S.State.Lights<>nil)and(S.State.Lights.Count<>0))then Exit;
  { Explicit asset opt-in. Animated trees, vehicles, skin and custom callbacks
    retain their own rendering contracts. Cold resources use the native path. }
  Result:=S.State.Appearance.MetadataBoolean['castle.staticInstancing'];
end;

function TStaticInstanceFrame.PacketKey(const Source:TCollectedShape):String;
var Key:array[0..5]of Pointer;I,Used,Count:Integer;Node:TX3DNode;
  Enabled:Boolean;
  procedure Bytes(const Value;Size:Integer);
  begin
    Move(Value,Result[Used+1],Size);
    Inc(Used,Size);
  end;
begin
  { A shared prepared Cache proves geometry/vertex streams and State.Equals
    with IgnoreStateTransform. Exact appearance/options/fog identities also
    keep materials, textures and effect resources separate. No hash-only match. }
  Key[0]:=Pointer(Source.Shape.Cache);Key[1]:=Pointer(Source.Shape.Geometry);
  Key[2]:=Pointer(Source.Shape.State.Appearance);Key[3]:=Pointer(Source.RenderOptions);
  Key[4]:=Pointer(Source.Shape.Fog);
  { LightRender suppresses globally exported lights in their own scene.
    Equal geometry/materials across scenes do not prove equal light cohorts. }
  Key[5]:=Pointer(Source.Shape.ParentScene);
  { Native shared geometry caches do not compare inherited effects. Retain
    their exact binding roster as well; never infer it from Cache identity. }
  Count:=0;if Source.Shape.State.Effects<>nil then Count:=Source.Shape.State.Effects.Count;
  { One allocation for the exact key. Appending each inherited effect with
    SetLength would repeatedly resize a string for every visible car part. }
  SetLength(Result,SizeOf(Key)+SizeOf(Count)+Count*(SizeOf(Node)+SizeOf(Enabled)));
  Used:=0;Bytes(Key,SizeOf(Key));
  Bytes(Count,SizeOf(Count));
  for I:=0 to Count-1 do begin
    Node:=Source.Shape.State.Effects[I];Bytes(Node,SizeOf(Node));
    Enabled:=not(Node is TEffectNode)or TEffectNode(Node).Enabled;
    Bytes(Enabled,SizeOf(Enabled));
  end;
end;

function TStaticInstanceFrame.Add(const Source:TCollectedShape):Boolean;
var Key:String;P:ICastleRenderInstance;C:TCollectedShape;
begin
  Result:=False;
  if not Accepts(Source)then Exit;
  { One authored, numerical placement override needs only the instance matrix
    and its color. Retain the original material and its normal runtime uniforms. }
  if Source.Shape.State.Appearance.MetadataString['castle.staticInstanceField']<>'' then begin
    FRigidColors.Add(Source); Inc(StaticInstanceAccepted); Exit(True);
  end;
  Key:=PacketKey(Source);
  if not FPackets.TryGetValue(Key,P)then begin
    try P:=TStaticDrawPacket.Create(Source.Shape);
    except on E:EInstanceBatchUnsupported do P:=nil end;
    FPackets.Add(Key,P);
  end;
  if P=nil then begin Source.Shape.StaticInstanceRejected:=True;Exit end;
  if FUsed=FPool.Count then FPool.Add(TCollectedShape.Create);
  C:=FPool[FUsed];Inc(FUsed);
  C.Assign(Source);C.InstanceValues:=P;FShapes.Add(C);
  Inc(StaticInstanceAccepted);Result:=True;
end;

procedure TStaticInstanceFrame.Clear;
var I:Integer;
begin
  if FShapes<>nil then FShapes.ClearKeepCapacity;
  if FRigidColors<>nil then FRigidColors.ClearKeepCapacity;
  if FPool<>nil then for I:=0 to FUsed-1 do begin
    FPool[I].InstanceValues:=nil;FPool[I].InstanceTemplate:=nil;
    FPool[I].Shape:=nil;FPool[I].RenderOptions:=nil;
  end;
  FUsed:=0;
  if FPackets<>nil then FPackets.Clear;
end;

initialization
  UseStaticInstancing:=GetEnvironmentVariable('REZVIVO_STATIC_INSTANCING')<>'0';
end.
