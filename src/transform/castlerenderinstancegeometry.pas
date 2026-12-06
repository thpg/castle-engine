{ Immutable fitted vertex streams shared by every instance of a profile.
  No scene graph, GL handles, material resources or animation state. }
unit CastleRenderInstanceGeometry;
{$I castleconf.inc}
interface
uses Classes,SysUtils,CastleVectors,CastleRenderInstance;
type
  TCastleRenderVertexAttribute=record
    Name:string;
    Components:Integer;
    Values:array of Single;
    Offset:Cardinal;
  end;
  TCastleRenderVertexData=class
  private
    FCaches:ICastleRenderInstanceCaches;
    FRevision:QWord;
  public
    Positions,Normals:array of TVector3;
    Tangents:array of TVector4;
    Attributes:array of TCastleRenderVertexAttribute;
    AttributeStride:Cardinal;
    { Optional exact tangent data for generated components. A missing tangent
      is rejected by the renderer when its shader requires one. }
    constructor Create;
    procedure Seal;
    function AttributeIndex(const Name:string):Integer;
    function ResolveCache(Source:TObject;CacheClass:TCastleRenderInstanceCacheClass):TCastleRenderInstanceCache;
    property Revision:QWord read FRevision;
  end;
implementation
var NextRevision:QWord=0;
constructor TCastleRenderVertexData.Create;
begin
  inherited;Inc(NextRevision);FRevision:=NextRevision;
  FCaches:=TCastleRenderInstanceCaches.Create;
end;
procedure TCastleRenderVertexData.Seal;
var I:Integer;
begin
  if Length(Positions)<>Length(Normals)then
    raise EArgumentException.Create('Fitted coordinates/normal count mismatch');
  if(Length(Tangents)<>0)and(Length(Tangents)<>Length(Positions))then
    raise EArgumentException.Create('Fitted tangent count mismatch');
  AttributeStride:=0;
  for I:=0 to High(Attributes)do begin
    if(Attributes[I].Components<1)or(Attributes[I].Components>16)or
      (Length(Attributes[I].Values)<>Length(Positions)*Attributes[I].Components)then
      raise EArgumentException.Create('Fitted attribute count mismatch: '+Attributes[I].Name);
    Attributes[I].Offset:=AttributeStride;
    Inc(AttributeStride,Attributes[I].Components*SizeOf(Single));
  end;
end;
function TCastleRenderVertexData.AttributeIndex(const Name:string):Integer;
begin
  Result:=0;
  while(Result<Length(Attributes))and(Attributes[Result].Name<>Name)do Inc(Result);
  if Result=Length(Attributes)then Result:=-1;
end;
function TCastleRenderVertexData.ResolveCache(Source:TObject;CacheClass:TCastleRenderInstanceCacheClass):TCastleRenderInstanceCache;
begin Result:=FCaches.Resolve(Source,CacheClass) end;
end.
