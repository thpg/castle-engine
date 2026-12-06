{ Immutable per-instance values for a shared render graph.
  This unit deliberately has no OpenGL, scene or X3D dependency. }
unit CastleRenderInstance;

{$I castleconf.inc}

interface
uses Classes, SysUtils, CastleVectors;

type
  TCastleRenderInstanceCache = class
  public
    constructor Create; virtual;
  end;
  TCastleRenderInstanceCacheClass = class of TCastleRenderInstanceCache;
  ICastleRenderInstanceCaches = interface
    ['{E4B73356-169E-4206-966D-4B8A520894A3}']
    function Resolve(const Source:TObject;const CacheClass:TCastleRenderInstanceCacheClass):TCastleRenderInstanceCache;
  end;
  { Mutable GPU scratch belongs to the spatial instance, not the source mesh
    or one transient packet. It is never used as simulation input. }
  TCastleRenderInstanceCaches = class(TInterfacedObject,ICastleRenderInstanceCaches)
  private
    FKeys:array of TObject;
    FValues:array of TCastleRenderInstanceCache;
  public
    destructor Destroy;override;
    function Resolve(const Source:TObject;const CacheClass:TCastleRenderInstanceCacheClass):TCastleRenderInstanceCache;
  end;
  { The collector retains this interface through opaque, transparent and
    shadow passes. Replacements must have the same type as their source,
    remain immutable, and stay alive as long as this interface does.
    Missing entries return Source. Resolving a replacement is idempotent. }
  ICastleRenderInstance = interface
    ['{DBA0F194-9BB7-4584-9555-0871B2A55AF5}']
    function ResolveValue(const Source: TObject): TObject;
    function ShapeTransform(const Source: TObject; const Default: TMatrix4): TMatrix4;
    function PoseRevision:QWord;
    { Globally unique publication token for immutable numerical uniforms.
      Return zero to disable uniform revision reuse. A pooled packet must
      allocate a new token each time its values change. }
    function UniformRevision:QWord;
    function ResolveCache(const Source:TObject;const CacheClass:TCastleRenderInstanceCacheClass):TCastleRenderInstanceCache;
  end;

  { Opt-in proof for GPU matrix preparation. Return true only for a local
    matrix immutable for this fitted template/profile. Animated rigid head,
    hair and other attachments return false until their GPU follow mapping
    is supplied. No graph query or actor evaluation is permitted here. }
  ICastleInstanceStaticTransforms=interface
    ['{EF1C4B28-7618-4CE4-9ABD-1037BC378878}']
    function StaticShapeTransform(const Source:TObject;out LocalMatrix:TMatrix4):Boolean;
  end;

  { Stable spatial identity, separate from an immutable publication. Resource
    revision changes whenever geometry or a non-numerical replacement changes.
    Numerical pose/material changes keep it and get a new UniformRevision.
    Only sealed render graphs may implement this contract. }
  ICastleInstanceResidentIdentity=interface
    ['{8A9F1D2C-9E47-4BAC-85D2-CFCA795C312E}']
    function ResidentIdentity:IInterface;
    function ResourceRevision:QWord;
  end;

  { Pass-local rigid submissions may name a common prepared shape AFTER
    proving identical geometry/material bindings. This affects only the draw
    grouping key; each original shape keeps its own transform and bounds.
    The packet and canonical shape may not escape their rendering pass. }
  ICastleStaticRenderInstance=interface
    ['{68777F80-7631-4B9F-B597-38469F6675FD}']
    function CanonicalShape:TObject;
  end;

  { Optional lazy GPU resources for the ordinary draw path. Instanced draws
    use a shared atlas and must not upload every actor's private palettes.
    Called after selecting a fallback packet, before any of its textures bind.
    Resource preparation must also handle a reopened GL context. }
  ICastleRenderInstancePrepare = interface
    ['{3487EC51-247C-4377-9929-5E769725CC82}']
    procedure PrepareOrdinaryRender;
  end;

  { Optional feedback about the path that actually drew a packet. This is
    render eligibility feedback only: it must never advance simulation or
    change the packet's numerical values. A shader being compiled previously
    does not guarantee that the current lighting/pass can use that path. }
  ICastleRenderInstanceFeedback = interface
    ['{DE53BFD0-92D0-4965-BD28-7F9C46F82F05}']
    procedure InstanceShapeRendered(const Source:TObject;const Instanced:Boolean);
  end;

  { Optional scene/shape view for consumers such as ray-query gather. The
    returned packet retains the source scene and all geometry. The provider
    itself is a non-reference-counted spatial component. No actor evaluation
    is permitted while enumerating this view. }
  ICastleRenderInstanceSource = interface
    ['{2309A9B7-268E-4378-ACF2-73441E6BE697}']
    function InstancePacket:ICastleRenderInstance;
    function InstanceScene:TObject;
    function InstanceShapeCount:Integer;
    function InstanceShape(Index:Integer):TObject;
    function InstanceModelTransform:TMatrix4;
  end;

{ Scene-thread only, like publication and GL resource operations. }
function NextRenderInstanceUniformRevision:QWord;
function ResolveInstanceValue(const Instance: ICastleRenderInstance;
  const Source: TObject): TObject; inline;
function ResolveInstanceTransform(const Instance: ICastleRenderInstance;
  const Shape: TObject; const Default: TMatrix4): TMatrix4; inline;

implementation
var UniformPublication:QWord;
function NextRenderInstanceUniformRevision:QWord;
begin
  if UniformPublication=High(QWord)then
    raise EInvalidOperation.Create('Render instance revision exhausted');
  Inc(UniformPublication);Result:=UniformPublication;
end;
constructor TCastleRenderInstanceCache.Create;
begin inherited Create end;
destructor TCastleRenderInstanceCaches.Destroy;
var I:Integer;
begin
  for I:=0 to High(FValues)do FValues[I].Free;
  inherited;
end;
function TCastleRenderInstanceCaches.Resolve(const Source:TObject;
  const CacheClass:TCastleRenderInstanceCacheClass):TCastleRenderInstanceCache;
var I:Integer;V:TCastleRenderInstanceCache;
begin
  if(Source=nil)or(CacheClass=nil)then raise EArgumentException.Create('Invalid instance cache key');
  for I:=0 to High(FKeys)do if FKeys[I]=Source then begin
    if FValues[I].ClassType<>CacheClass then raise EInvalidOperation.Create('Instance cache type changed');
    Exit(FValues[I]);
  end;
  V:=CacheClass.Create;
  try
    I:=Length(FKeys);SetLength(FValues,I+1);
    try SetLength(FKeys,I+1) except SetLength(FValues,I);raise end;
    FKeys[I]:=Source;FValues[I]:=V;Result:=V;
  except V.Free;raise end;
end;
function ResolveInstanceTransform(const Instance: ICastleRenderInstance;
  const Shape: TObject; const Default: TMatrix4): TMatrix4;
begin
  if Instance<>nil then Result:=Instance.ShapeTransform(Shape,Default)
  else Result:=Default;
end;

function ResolveInstanceValue(const Instance: ICastleRenderInstance;
  const Source: TObject): TObject;
begin
  if (Instance <> nil) and (Source <> nil) then
    Result := Instance.ResolveValue(Source)
  else
    Result := Source;
end;

end.
