{ Pure CPU description and packing of opt-in instanced shader parameters.
  Sources are borrowed and must outlive the layout. No GL or scene mutation. }
unit CastleInstanceParameters;
{$I castleconf.inc}
interface
uses Classes, SysUtils, Generics.Collections, X3DFields, X3DNodes, CastleVectors, CastleImages,
  CastleRenderInstance;
const InstanceParameterTextureWidth = 1024;
  InstanceDrawBaseRows = 15;
  InstanceDirectionalLightRows = 3;
type
  { Borrowed sealed-graph sources. Match the full light instance, because a
    node can appear both as a scene light and as a transformed global copy. }
  TInstanceDirectionalLights = array of TLightInstance;
  TInstanceParameterPatch=record
    Offset,Count:Integer;
    Values:PVector4;
  end;
  PInstanceParameterPatch=^TInstanceParameterPatch;
  EInstanceBatchUnsupported = class(Exception);
  TInstanceParameterKind = (ipFloat, ipInt, ipBool, ipVec2, ipVec3, ipVec4,
    ipMat3, ipMat4, ipFloatTexture);
  TInstanceShaderStage = (issVertex, issFragment);
  TInstanceParameterVectors = array of TVector4;
  TInstanceParameterEntry = record
    Source: TObject;
    Name: String;
    Kind: TInstanceParameterKind;
    Vec4Offset, ElementCount, Width, Height: Integer;
    IsArray, RepeatS, RepeatT: Boolean;
  end;
  TInstanceParameterBinding = record
    Name: String;
    Entry: TInstanceParameterEntry;
  end;
  TInstanceParameterBindings = array of TInstanceParameterBinding;
{ The shader ABI contains semantic names/types only. Physical layout, palette
  dimensions and addressing modes are immutable descriptor DATA, not GLSL. }
procedure CanonicalizeInstanceBindings(var Bindings:TInstanceParameterBindings);
function InstanceBindingSchemaKey(const Bindings:TInstanceParameterBindings):String;
procedure InstanceBindingDescriptors(const Bindings:TInstanceParameterBindings;
  out Values:TInstanceParameterVectors);

type
  TInstanceParameterLayout = class
  private
    FEntries: array of TInstanceParameterEntry;
    { Created lazily: temporary shader alias views only use FindName and do
      not need this index. Entries never move logically after publication. }
    FSourceIndices: {$ifdef FPC}specialize{$endif} TDictionary<TObject, Integer>;
    FStride: Integer;
    FReadyShapes: array of TObject;
    FGpuRejected: Boolean;
    function GetCount: Integer;
    function GetEntry(Index: Integer): TInstanceParameterEntry;
  public
    destructor Destroy; override;
    { Returns -1 for an unsupported source. Existing source
      returns its index. Only explicitly supported single precision fields and
      TRGBAlphaFloatImage textures are accepted; no coercion from strings.
      Different sources may share a name; use the bindings overload to select
      shader-local aliases in that case. }
    function AddSource(Source: TObject; const Name: String = ''): Integer;
    function Find(Source: TObject): Integer;
    { Writes one entry at its layout offset. Array/texture dimensions and type
      must match. False means caller must discard the entire instance row.
      Data is grown to Stride if needed; untouched entries remain untouched. }
    function Pack(Index: Integer; Resolved: TObject;
      var Data: TInstanceParameterVectors): Boolean;
    function PackInto(Index: Integer; Resolved: TObject; Data: PVector4;
      Capacity: Integer): Boolean;
    { Scene-thread validation flags, separate from immutable packed values.
      Only renderer marks the exact source shape after an actual successful
      compatible draw. Reject is sticky until this asset layout is rebuilt. }
    procedure MarkGpuShapeReady(Source: TObject);
    function GpuShapeReady(Source: TObject): Boolean;
    procedure RejectGpu;
    property GpuRejected: Boolean read FGpuRejected;
    property Count: Integer read GetCount;
    property Stride: Integer read FStride;
    property Entries[Index: Integer]: TInstanceParameterEntry read GetEntry;
  end;
{ Caller declares sampler2D castle_InstanceData and supplies
  int castle_InstanceBase() in BOTH stages (fragment normally via flat varying).
  Base and offsets are in vec4 texels, texture width is exactly 1024.
  Uses non-mipmapped textures; texelFetch LOD must be literal 0. UV sampling
  respects RepeatS/T and defaults to nearest; LinearTextures opts into bilinear.
  Give each separately compiled GLSL part a unique HelperPrefix, for example
  castle_ip_vs0_ / castle_ip_vs1_ / castle_ip_fs0_. Caller owns shared sampler
  and base declarations; this unit only emits a base function prototype.
  Mapped declarators are removed, preserving unmapped names in comma lists.
  Initializers/struct/block declarations are unsupported. Unsupported syntax,
  bare arrays/samplers, preprocessor references and name shadowing fail closed:
  Rewritten remains the original text. No partial rewrite is returned. }
function RewriteInstanceParameters(const Layout: TInstanceParameterLayout;
  const Shader: String; const Stage: TInstanceShaderStage;
  out Rewritten, Error: String; const LinearTextures: Boolean = False;
  const HelperPrefix: String = 'castle_ip_';
  const BaseFunction: String = 'castle_InstanceBase';
  const DescriptorFunction: String = ''): Boolean; overload;
function RewriteInstanceParameters(const Bindings: TInstanceParameterBindings;
  const Shader: String; const Stage: TInstanceShaderStage;
  out Rewritten, Error: String; const LinearTextures: Boolean = False;
  const HelperPrefix: String = 'castle_ip_';
  const BaseFunction: String = 'castle_InstanceBase';
  const DescriptorFunction: String = ''): Boolean; overload;
{ Lexical inspection of original effect code. Sampler declarations and comments
  are ignored. False rejects unsupported aliases/bare sampler/preprocessor use.
  A texelFetch-only sampler does not depend on texture filtering/wrapping. }
function InstanceTextureUsesUv(const Shader, Name: String; out UsesUv: Boolean): Boolean;
type
  { Scene-thread cache of a pure lexical result. Source is an opaque lookup
    identity only, never dereferenced or owned. Exact shader text is checked
    on every access, including after address reuse. No light, material, pose
    or GL state is stored here. Each renderer owns its own bounded cache. }
  TInstanceTextureUsageCache=class
  private
    type TUsage=record Supported,UsesUv:Boolean end;
      TShaderUsage=class
        Shader:String;
        Values:{$ifdef FPC}specialize{$endif} TDictionary<String,TUsage>;
        constructor Create(const AShader:String);
        destructor Destroy;override;
      end;
    var FEntries:{$ifdef FPC}specialize{$endif} TObjectDictionary<TObject,TShaderUsage>;
    FTextBytes:SizeInt;
  public
    constructor Create;
    destructor Destroy;override;
    procedure Clear;
    function Check(Source:TObject;const Shader,Name:String;out UsesUv:Boolean):Boolean;
  end;

  { One call per compatible producer group after CPU atlas upload. Implementors
    retain no borrowed Inputs after return. Every input owns its immutable
    generation/rig dependencies. Texture is caller-owned RGBA32F, width 1024;
    BaseRows are packet bases in vec4 texels, not physical texture scanlines.
    Unsupported/context failures raise EInstanceBatchUnsupported for fallback. }
  ICastleInstanceGpuProducer = interface
    ['{33544675-EE14-4D4D-A37B-9F3629B6EF03}']
    procedure UpdateAtlas(TextureId: Cardinal; const Inputs: array of IInterface;
      const BaseRows: array of Integer);
  end;
  ICastleInstanceGpuParameters = interface
    ['{0D8C6B82-6843-49F2-893A-4F379BFB780D}']
    function GpuProducer: ICastleInstanceGpuProducer;
    function GpuInput: IInterface;
    function CpuFallback: ICastleRenderInstance;
    { A CPU packet may request one instanced draw to validate the shaders
      before switching to compute. Ordinary single actors must not pay for
      an unused shader family just because they have skinned geometry. }
    function GpuBootstrapRequested: Boolean;
  end;
  ICastleInstanceParameters = interface
    ['{C6582D49-07DA-41C9-95C8-57075BE786F3}']
    function ParameterLayout: TInstanceParameterLayout;
    function ParameterValues: PVector4;
    function ParameterRevision: QWord;
  end;

  { Optional immutable base + borrowed sparse patches. Template and patch
    memory remain valid through all passes while the packet is retained. }
  ICastleInstanceSparseParameters=interface
    ['{FF188B3B-514E-485E-870C-5C91DB7A82DC}']
    function ParameterTemplate:ICastleInstanceParameters;
    function ParameterPatches(out Count:Integer):PInstanceParameterPatch;
  end;
var
  InstanceTextureUsageHits,InstanceTextureUsageParses:QWord;
implementation
uses Math;

procedure CanonicalizeInstanceBindings(var Bindings:TInstanceParameterBindings);
var I,J:Integer;B:TInstanceParameterBinding;
begin
  { Bindings are small, cold schema descriptions. Preserve effect execution
    order; only their independent uniform lookup slots are canonicalized. }
  for I:=1 to High(Bindings)do begin
    B:=Bindings[I];J:=I-1;
    while(J>=0)and(CompareStr(Bindings[J].Name,B.Name)>0)do begin
      Bindings[J+1]:=Bindings[J];Dec(J);
    end;
    Bindings[J+1]:=B;
  end;
end;

function InstanceBindingSchemaKey(const Bindings:TInstanceParameterBindings):String;
var I:Integer;
begin
  Result:='character-instance-v4-descriptors';
  for I:=0 to High(Bindings)do
    Result:=Result+'|'+Bindings[I].Name+':'+IntToStr(Ord(Bindings[I].Entry.Kind))+
      ':'+IntToStr(Ord(Bindings[I].Entry.IsArray));
end;

procedure InstanceBindingDescriptors(const Bindings:TInstanceParameterBindings;
  out Values:TInstanceParameterVectors);
var I,Columns:Integer;E:TInstanceParameterEntry;Rows:TInstanceParameterVectors;
begin
  Values:=nil;
  SetLength(Rows,Length(Bindings)*2);
  for I:=0 to High(Bindings)do begin
    E:=Bindings[I].Entry;
    { Same exact-integer range as the instance atlas. Validation remains
      fail-closed before any descriptor reaches the GPU. }
    if(E.Vec4Offset<0)or(E.ElementCount<=0)or(E.Vec4Offset>16777216)or
      (E.ElementCount>16777216)or(E.Width<0)or(E.Height<0)or
      (E.Width>16777216)or(E.Height>16777216)then
      raise EInstanceBatchUnsupported.Create('Instance descriptor range');
    Columns:=1;if E.Kind=ipMat3 then Columns:=3 else if E.Kind=ipMat4 then Columns:=4;
    if Int64(E.Vec4Offset)+Int64(E.ElementCount)*Columns>16777216 then
      raise EInstanceBatchUnsupported.Create('Instance descriptor span');
    if(E.Kind=ipFloatTexture)and((E.Width<=0)or(E.Height<=0)or
      (Int64(E.Width)*E.Height<>E.ElementCount))then
      raise EInstanceBatchUnsupported.Create('Instance descriptor dimensions');
    Rows[I*2]:=Vector4(E.Vec4Offset,E.ElementCount,E.Width,E.Height);
    Rows[I*2+1]:=Vector4(Ord(E.RepeatS),Ord(E.RepeatT),0,0);
  end;
  Values:=Rows;
end;

function Columns(K: TInstanceParameterKind): Integer;
begin
  case K of ipMat3: Result:=3; ipMat4: Result:=4; else Result:=1 end;
end;

function Describe(Source: TObject; out E: TInstanceParameterEntry): Boolean;
var Image: TCastleImage;
begin
  E.Source:=Source; E.Name:=''; E.ElementCount:=1; E.Width:=0; E.Height:=0;
  E.Vec4Offset:=0; E.IsArray:=False; E.RepeatS:=False; E.RepeatT:=False;
  Result:=True;
  if Source is TMatrix4List then begin
    E.Kind:=ipMat4; E.IsArray:=True; E.ElementCount:=TMatrix4List(Source).Count;
  end else if Source is TPixelTextureNode then begin
    Image:=TPixelTextureNode(Source).FdImage.Value;
    if not (Image is TRGBAlphaFloatImage) or (Image.Width=0) or
      (Image.Height=0) or (Image.Depth<>1) then Exit(False);
    if QWord(Image.Width)*Image.Height>QWord(High(Integer)) then Exit(False);
    E.Kind:=ipFloatTexture; E.Width:=Image.Width; E.Height:=Image.Height;
    E.ElementCount:=E.Width*E.Height;
    E.RepeatS:=TPixelTextureNode(Source).RepeatS;
    E.RepeatT:=TPixelTextureNode(Source).RepeatT;
  end else if Source is TSFFloat then E.Kind:=ipFloat
  else if Source is TSFLong then E.Kind:=ipInt
  else if Source is TSFBool then E.Kind:=ipBool
  else if Source is TSFVec2f then E.Kind:=ipVec2
  else if Source is TSFVec3f then E.Kind:=ipVec3
  else if Source is TSFVec4f then E.Kind:=ipVec4
  else if Source is TSFRotation then E.Kind:=ipVec4
  else if Source is TSFMatrix3f then E.Kind:=ipMat3
  else if Source is TSFMatrix4f then E.Kind:=ipMat4
  else begin
    E.IsArray:=True;
    if Source is TMFFloat then begin E.Kind:=ipFloat; E.ElementCount:=TMFFloat(Source).Count end
    else if Source is TMFLong then begin E.Kind:=ipInt; E.ElementCount:=TMFLong(Source).Count end
    else if Source is TMFBool then begin E.Kind:=ipBool; E.ElementCount:=TMFBool(Source).Count end
    else if Source is TMFVec2f then begin E.Kind:=ipVec2; E.ElementCount:=TMFVec2f(Source).Count end
    else if Source is TMFVec3f then begin E.Kind:=ipVec3; E.ElementCount:=TMFVec3f(Source).Count end
    else if Source is TMFVec4f then begin E.Kind:=ipVec4; E.ElementCount:=TMFVec4f(Source).Count end
    else if Source is TMFRotation then begin E.Kind:=ipVec4; E.ElementCount:=TMFRotation(Source).Count end
    else if Source is TMFMatrix3f then begin E.Kind:=ipMat3; E.ElementCount:=TMFMatrix3f(Source).Count end
    else if Source is TMFMatrix4f then begin E.Kind:=ipMat4; E.ElementCount:=TMFMatrix4f(Source).Count end
    else Result:=False;
  end;
  if Source is TX3DField then E.Name:=TX3DField(Source).X3DName;
  if E.ElementCount<=0 then Result:=False;
end;

function TInstanceParameterLayout.GetCount: Integer;
begin Result:=Length(FEntries) end;
function TInstanceParameterLayout.GetEntry(Index: Integer): TInstanceParameterEntry;
begin Result:=FEntries[Index] end;
destructor TInstanceParameterLayout.Destroy;
begin
  FSourceIndices.Free;
  inherited;
end;
function TInstanceParameterLayout.Find(Source: TObject): Integer;
var I: Integer;
begin
  if FSourceIndices=nil then begin
    FSourceIndices:={$ifdef FPC}specialize{$endif} TDictionary<TObject,Integer>.Create;
    try
      { Alias views may contain one source under several shader names.
        Preserve the original linear lookup's first-entry semantics. }
      for I:=0 to High(FEntries) do
        if not FSourceIndices.ContainsKey(FEntries[I].Source) then
          FSourceIndices.Add(FEntries[I].Source,I);
    except
      FreeAndNil(FSourceIndices);
      raise;
    end;
  end;
  if not FSourceIndices.TryGetValue(Source,Result) then Result:=-1;
end;
function TInstanceParameterLayout.GpuShapeReady(Source: TObject): Boolean;
var I: Integer;
begin
  if FGpuRejected or (Source=nil) then Exit(False);
  for I:=0 to High(FReadyShapes) do if FReadyShapes[I]=Source then Exit(True);
  Result:=False;
end;
procedure TInstanceParameterLayout.MarkGpuShapeReady(Source: TObject);
var N: Integer;
begin
  if FGpuRejected or (Source=nil) or GpuShapeReady(Source) then Exit;
  N:=Length(FReadyShapes); SetLength(FReadyShapes,N+1); FReadyShapes[N]:=Source;
end;
procedure TInstanceParameterLayout.RejectGpu;
begin FGpuRejected:=True; FReadyShapes:=nil end;
function TInstanceParameterLayout.AddSource(Source: TObject; const Name: String): Integer;
var E: TInstanceParameterEntry; N: Integer;
begin
  Result:=Find(Source); if Result>=0 then begin
    if (Name<>'') and (Name<>FEntries[Result].Name) then Result:=-1;
    Exit;
  end;
  if not Describe(Source,E) then Exit(-1);
  if Name<>'' then E.Name:=Name;
  if E.ElementCount>(High(Integer)-FStride) div Columns(E.Kind) then Exit(-1);
  N:=Length(FEntries); E.Vec4Offset:=FStride;
  FSourceIndices.Add(Source,N);
  try
    SetLength(FEntries,N+1); FEntries[N]:=E;
  except
    FSourceIndices.Remove(Source);
    raise;
  end;
  Inc(FStride,E.ElementCount*Columns(E.Kind)); Result:=N;
end;

function TInstanceParameterLayout.Pack(Index: Integer; Resolved: TObject;
  var Data: TInstanceParameterVectors): Boolean;
begin
  if Length(Data)<Stride then SetLength(Data,Stride);
  if Stride=0 then Exit(False);
  Result:=PackInto(Index,Resolved,@Data[0],Length(Data));
end;

function TInstanceParameterLayout.PackInto(Index: Integer; Resolved: TObject;
  Data: PVector4; Capacity: Integer): Boolean;
type TVectorBuffer = array[0..(MaxInt div SizeOf(TVector4))-1] of TVector4;
  PVectorBuffer = ^TVectorBuffer;
var E,D: TInstanceParameterEntry; I,J,O,C: Integer; V: TVector4;
  V2: TVector2; V3: TVector3; M3: TMatrix3; M4: TMatrix4; Iv: Int32;
  Buffer: PVectorBuffer;
begin
  Result:=False;
  if (Data=nil) or (Index<0) or (Index>=Count) or not Describe(Resolved,D) then Exit;
  E:=FEntries[Index];
  if (Resolved.ClassType<>E.Source.ClassType) or (D.Kind<>E.Kind) or
    (D.IsArray<>E.IsArray) or (D.ElementCount<>E.ElementCount) or
    (D.Width<>E.Width) or (D.Height<>E.Height) or
    (D.RepeatS<>E.RepeatS) or (D.RepeatT<>E.RepeatT) then Exit;
  if (E.Vec4Offset>Capacity) or
    (E.ElementCount*Columns(E.Kind)>Capacity-E.Vec4Offset) then Exit;
  Buffer:=PVectorBuffer(Data);
  O:=E.Vec4Offset; C:=Columns(E.Kind);
  if E.Kind=ipFloatTexture then begin
    Move(TPixelTextureNode(Resolved).FdImage.Value.PixelPtr(0,0)^,
      Buffer^[O],SizeUInt(E.ElementCount)*SizeOf(TVector4)); Exit(True);
  end;
  { These native arrays already use the exact column-major float32 atlas
    layout. Validation above still checks type/count/capacity. Copy once,
    instead of fetching and rebuilding every matrix column / vec4 element.
    Padded vec2/vec3/mat3 and integer conversions use the general path. }
  if E.Kind=ipMat4 then begin
    if Resolved is TMatrix4List then
      Move(TMatrix4List(Resolved).L^,Buffer^[O],SizeUInt(E.ElementCount)*SizeOf(TMatrix4))
    else if E.IsArray then
      Move(TMFMatrix4f(Resolved).Items.L^,Buffer^[O],SizeUInt(E.ElementCount)*SizeOf(TMatrix4))
    else begin
      M4:=TSFMatrix4f(Resolved).Value;
      Move(M4,Buffer^[O],SizeOf(M4));
    end;
    Exit(True);
  end;
  if(E.Kind=ipVec4)and E.IsArray then begin
    if Resolved is TMFRotation then
      Move(TMFRotation(Resolved).Items.L^,Buffer^[O],SizeUInt(E.ElementCount)*SizeOf(TVector4))
    else
      Move(TMFVec4f(Resolved).Items.L^,Buffer^[O],SizeUInt(E.ElementCount)*SizeOf(TVector4));
    Exit(True);
  end;
  for I:=0 to E.ElementCount-1 do begin
    V:=Vector4(0,0,0,0);
    case E.Kind of
      ipFloat: if E.IsArray then V.X:=TMFFloat(Resolved).Items[I] else V.X:=TSFFloat(Resolved).Value;
      ipInt: begin
        if E.IsArray then Iv:=TMFLong(Resolved).Items[I] else Iv:=TSFLong(Resolved).Value;
        { Exact float32 transport, no silent truncation of flags/identifiers. }
        if (Int64(Iv)<-16777216) or (Int64(Iv)>16777216) then Exit;
        V.X:=Iv;
      end;
      ipBool: if E.IsArray then V.X:=Ord(TMFBool(Resolved).Items[I]) else V.X:=Ord(TSFBool(Resolved).Value);
      ipVec2: begin
        if E.IsArray then V2:=TMFVec2f(Resolved).Items[I] else V2:=TSFVec2f(Resolved).Value;
        V.X:=V2.X; V.Y:=V2.Y;
      end;
      ipVec3: begin
        if E.IsArray then V3:=TMFVec3f(Resolved).Items[I] else V3:=TSFVec3f(Resolved).Value;
        V.X:=V3.X; V.Y:=V3.Y; V.Z:=V3.Z;
      end;
      ipVec4: begin
        if Resolved is TMFRotation then V:=TMFRotation(Resolved).Items[I]
        else if Resolved is TSFRotation then V:=TSFRotation(Resolved).Value
        else if E.IsArray then V:=TMFVec4f(Resolved).Items[I] else V:=TSFVec4f(Resolved).Value;
      end;
      ipMat3: begin
        if E.IsArray then M3:=TMFMatrix3f(Resolved).Items[I] else M3:=TSFMatrix3f(Resolved).Value;
        for J:=0 to 2 do Buffer^[O+J]:=Vector4(M3.Data[J,0],M3.Data[J,1],M3.Data[J,2],0);
      end;
      ipMat4: begin
        if Resolved is TMatrix4List then M4:=TMatrix4List(Resolved).Items[I]
        else if E.IsArray then M4:=TMFMatrix4f(Resolved).Items[I] else M4:=TSFMatrix4f(Resolved).Value;
        for J:=0 to 3 do Buffer^[O+J]:=Vector4(M4.Data[J,0],M4.Data[J,1],M4.Data[J,2],M4.Data[J,3]);
      end;
      else Exit;
    end;
    if C=1 then Buffer^[O]:=V;
    Inc(O,C);
  end;
  Result:=True;
end;

type
  TToken = record A,B: Integer; Text: String; Directive: Boolean end;
  TTokens = array of TToken;
  ERewrite = class(Exception);
function IsIdentStart(C: Char): Boolean;
begin Result:=C in ['a'..'z','A'..'Z','_'] end;
function IsIdent(C: Char): Boolean;
begin Result:=IsIdentStart(C) or (C in ['0'..'9']) end;

procedure Tokenize(const S: String; out T: TTokens);
var I,A,N: Integer; Directive,LineStart: Boolean; Quote: Char;
begin
  T:=nil; N:=0; I:=1; Directive:=False; LineStart:=True;
  while I<=Length(S) do begin
    if S[I] in [#10,#13] then begin
      { Keep a preprocessor continuation marked, including CRLF. }
      A:=I-1; if (A>=1) and (S[A]=#13) then Dec(A);
      Directive:=Directive and (A>=1) and (S[A]='\');
      if (S[I]=#13) and (I<Length(S)) and (S[I+1]=#10) then Inc(I);
      LineStart:=True; Inc(I); Continue;
    end;
    if S[I] in [' ',#9] then begin Inc(I); Continue end;
    if (S[I]='/') and (I<Length(S)) and (S[I+1]='/') then begin
      while (I<=Length(S)) and not(S[I] in [#10,#13]) do Inc(I); Continue end;
    if (S[I]='/') and (I<Length(S)) and (S[I+1]='*') then begin
      Inc(I,2); while (I<Length(S)) and not((S[I]='*')and(S[I+1]='/')) do Inc(I);
      if I>=Length(S) then raise ERewrite.Create('Unterminated comment'); Inc(I,2); Continue end;
    A:=I;
    { '#' outside comments/strings is preprocessor syntax; never rewrite it. }
    if S[I]='#' then Directive:=True;
    LineStart:=False;
    if S[I] in ['"',#39] then begin
      Quote:=S[I]; Inc(I);
      while (I<=Length(S)) and (S[I]<>Quote) do begin
        if S[I]='\' then Inc(I); Inc(I);
      end;
      if I>Length(S) then raise ERewrite.Create('Unterminated string'); Inc(I);
    end else if S[I] in ['0'..'9'] then begin
      Inc(I); while (I<=Length(S)) and (S[I] in ['0'..'9']) do Inc(I);
    end else if IsIdentStart(S[I]) then begin
      Inc(I); while (I<=Length(S)) and IsIdent(S[I]) do Inc(I);
    end else Inc(I);
    { Token strings are separately allocated. Growing their managed array
      by one per token repeatedly moves all preceding records for large GLSL. }
    if N=Length(T)then SetLength(T,Max(64,Length(T)*2));
    T[N].A:=A; T[N].B:=I-1;
    T[N].Text:=Copy(S,A,I-A); T[N].Directive:=Directive;
    Inc(N);
  end;
  SetLength(T,N);
end;

function TypeName(K: TInstanceParameterKind): String;
begin
  case K of
    ipFloat: Result:='float'; ipInt: Result:='int'; ipBool: Result:='bool';
    ipVec2: Result:='vec2'; ipVec3: Result:='vec3'; ipVec4: Result:='vec4';
    ipMat3: Result:='mat3'; ipMat4: Result:='mat4'; ipFloatTexture: Result:='sampler2D';
  end;
end;

function InstanceTextureUsesUv(const Shader, Name: String; out UsesUv: Boolean): Boolean;
var T: TTokens; I: Integer;
begin
  UsesUv:=False; Result:=False;
  try
    Tokenize(Shader,T); I:=0;
    while I<Length(T) do begin
      if T[I].Text='uniform' then begin
        while (I<Length(T)) and (T[I].Text<>';') do Inc(I);
        if I=Length(T) then Exit;
      end else if T[I].Text=Name then begin
        if T[I].Directive then Exit;
        if (I<2) or (T[I-1].Text<>'(') then Exit;
        if (T[I-2].Text='texture') or (T[I-2].Text='texture2D') then UsesUv:=True
        else if T[I-2].Text<>'texelFetch' then Exit;
      end;
      Inc(I);
    end;
    Result:=True;
  except on E: ERewrite do Result:=False end;
end;

constructor TInstanceTextureUsageCache.TShaderUsage.Create(const AShader:String);
begin
  inherited Create;Shader:=AShader;
  Values:={$ifdef FPC}specialize{$endif} TDictionary<String,TUsage>.Create;
end;
destructor TInstanceTextureUsageCache.TShaderUsage.Destroy;
begin Values.Free;inherited end;
constructor TInstanceTextureUsageCache.Create;
begin
  inherited Create;
  FEntries:={$ifdef FPC}specialize{$endif} TObjectDictionary<TObject,TShaderUsage>.Create([doOwnsValues]);
end;
destructor TInstanceTextureUsageCache.Destroy;
begin FEntries.Free;inherited end;
procedure TInstanceTextureUsageCache.Clear;
begin FEntries.Clear;FTextBytes:=0 end;
function TInstanceTextureUsageCache.Check(Source:TObject;const Shader,Name:String;
  out UsesUv:Boolean):Boolean;
const MaxShaders=256;MaxNames=256;MaxTextBytes=4*1024*1024;
var Entry:TShaderUsage;Usage:TUsage;TextBytes:SizeInt;
begin
  TextBytes:=Length(Shader)*SizeOf(Char);
  if(Source=nil)or(TextBytes>MaxTextBytes)then begin
    Inc(InstanceTextureUsageParses);Exit(InstanceTextureUsesUv(Shader,Name,UsesUv));
  end;
  Entry:=nil;
  if FEntries.TryGetValue(Source,Entry)then begin
    if Entry.Shader=Shader then begin
      if Entry.Values.TryGetValue(Name,Usage)then begin
        Inc(InstanceTextureUsageHits);UsesUv:=Usage.UsesUv;Exit(Usage.Supported);
      end;
    end else begin
      Dec(FTextBytes,Length(Entry.Shader)*SizeOf(Char));
      FEntries.Remove(Source);Entry:=nil;
    end;
  end;
  if Entry=nil then begin
    if(FEntries.Count>=MaxShaders)or(FTextBytes+TextBytes>MaxTextBytes)then Clear;
    Entry:=TShaderUsage.Create(Shader);FEntries.Add(Source,Entry);Inc(FTextBytes,TextBytes);
  end;
  if Entry.Values.Count>=MaxNames then Entry.Values.Clear;
  Inc(InstanceTextureUsageParses);
  Usage.Supported:=InstanceTextureUsesUv(Shader,Name,Usage.UsesUv);
  Entry.Values.Add(Name,Usage);
  UsesUv:=Usage.UsesUv;Result:=Usage.Supported;
end;

function RewriteInstanceParameters(const Layout: TInstanceParameterLayout;
  const Shader: String; const Stage: TInstanceShaderStage;
  out Rewritten, Error: String; const LinearTextures: Boolean;
  const HelperPrefix: String; const BaseFunction: String;
  const DescriptorFunction: String): Boolean;
var T: TTokens; Removed: array of Boolean; Declared,Used: array of Boolean;
  RemoveEnd: array of Integer; DeclarationReplacement: array of String;
  I,J,K,L,N,First,NameStart,NameEnd,TypeIndex: Integer;
  HelperAt,LinePos,EndLine:Integer;
  HasMapped,ArrayDeclarator: Boolean;
  NameHeads:array[0..255]of Integer;
  NextName:array of Integer;
  E: TInstanceParameterEntry; Helpers,Body,S,Fn,Fetch,Kept,UniformPrefix,TextLine,OffsetInit: String;

  function Fail(const Msg: String): Boolean;
  begin Error:=Msg; Result:=False end;
  { A complete material can have dozens of parameters. Looking up every
    token via Entries used to copy an entire managed record per comparison.
    The chains only store indices. Keep exact case-sensitive name matching. }
  function Bucket(const Name: String): Integer; inline;
  begin
    Result := (Length(Name) xor Ord(Name[1]) xor (Ord(Name[Length(Name)]) shl 2)) and 255;
  end;
  function FindName(const Name: String): Integer;
  begin
    if Name='' then Exit(-1);
    Result:=NameHeads[Bucket(Name)];
    while Result>=0 do
    begin
      if Layout.FEntries[Result].Name=Name then Exit;
      Result:=NextName[Result];
    end;
  end;
  function Getter(Q: Integer): String;
  begin Result:=HelperPrefix+IntToStr(Q) end;
  function IsTypeToken(const S:String):Boolean;forward;
  function ObjectMacroReplacement(TokenIndex:Integer):Boolean;
  var Start,Stop,R,U,EndPos:Integer;
  begin
    Result:=False;Start:=TokenIndex;
    while(Start>=0)and(T[Start].Text<>'#')do Dec(Start);
    if(Start<0)or(Start+3>High(T))then Exit;
    if(T[Start+1].Text<>'define')or(TokenIndex<=Start+2)then Exit;
    { Function-like macro parameters may shadow a uniform. Never rewrite
      those definitions, conditions, macro names, stringify or token paste. }
    if(T[Start+3].Text='(')and(T[Start+3].A=T[Start+2].B+1)then Exit;
    EndPos:=T[Start].A;
    while EndPos<=Length(Shader)do begin
      while(EndPos<=Length(Shader))and not(Shader[EndPos]in[#10,#13])do Inc(EndPos);
      if(EndPos>Length(Shader))or(EndPos=1)or(Shader[EndPos-1]<>'\')then Break;
      if(Shader[EndPos]=#13)and(EndPos<Length(Shader))and(Shader[EndPos+1]=#10)then Inc(EndPos);
      Inc(EndPos);
    end;
    Stop:=Start+3;
    while(Stop<Length(T))and(T[Stop].A<EndPos)do Inc(Stop);
    for R:=Start+3 to Stop-1 do if T[R].Text='#'then Exit;
    if T[Start+2].Text='CASTLE_MAX_SKIN_JOINTS'then Exit;
    { A uniform-derived expression cannot define a compile-time array bound.
      Reject such macro consumers rather than producing a nonconstant bound. }
    for R:=0 to Length(T)-4 do
      if IsTypeToken(T[R].Text)and(T[R+2].Text='[')then begin
        U:=R+3;
        while(U<Length(T))and(T[U].Text<>']')and(T[U].Text<>';')do begin
          if T[U].Text=T[Start+2].Text then Exit;
          Inc(U);
        end;
      end;
    Result:=TokenIndex<Stop;
  end;
  function IsTypeToken(const S: String): Boolean;
  begin
    Result:=(S='float')or(S='int')or(S='uint')or(S='bool')or
      (S='vec2')or(S='vec3')or(S='vec4')or(S='ivec2')or(S='ivec3')or
      (S='ivec4')or(S='uvec2')or(S='uvec3')or(S='uvec4')or
      (S='bvec2')or(S='bvec3')or(S='bvec4')or(S='mat2')or(S='mat3')or
      (S='mat4')or(S='sampler2D');
  end;
  function ResolveArrayCount(const Name: String; out Value: Integer): Boolean;
  var Q,P,Last,V: Integer; Tail: String;
  begin
    if TryStrToInt(Name,Value) then Exit(Value>0);
    Result:=False; Value:=0;
    { This generated native-skin define is the only accepted symbolic size.
      No expression evaluation, external defines or conditional guessing. }
    if Name<>'CASTLE_MAX_SKIN_JOINTS' then Exit;
    for Q:=0 to Length(T)-4 do
      if (T[Q].Text='#') and (T[Q+1].Text='define') and
        (T[Q+2].Text=Name) then begin
        if not TryStrToInt(T[Q+3].Text,V) or (V<=0) then Exit(False);
        P:=T[Q+3].B+1; Last:=P;
        while (Last<=Length(Shader)) and not(Shader[Last] in [#10,#13]) do Inc(Last);
        Tail:=Trim(Copy(Shader,P,Last-P));
        if (Tail<>'') and (Pos('//',Tail)<>1) then Exit(False);
        if Result and (Value<>V) then Exit(False);
        Value:=V; Result:=True;
      end;
    for Q:=0 to Length(T)-3 do
      if (T[Q].Text='#') and (T[Q+1].Text='undef') and (T[Q+2].Text=Name) then Exit(False);
  end;
  function CloseAt(A,Last: Integer; const OpenS,CloseS: String): Integer;
  var Q,Depth: Integer;
  begin
    Depth:=0;
    for Q:=A to Last do begin
      if T[Q].Text=OpenS then Inc(Depth);
      if T[Q].Text=CloseS then begin Dec(Depth); if Depth=0 then Exit(Q) end;
    end;
    raise ERewrite.Create('Unbalanced '+OpenS);
  end;
  { Reconstruct original spans; recursively rewrite index/UV expressions. }
  function RewriteRange(A,B: Integer): String;
  var Q,R,Idx,EndCall,Comma1,Comma2,Depth,Cursor: Integer; X,Y,Name: String;
    Entry: TInstanceParameterEntry;
  begin
    Result:=''; if A>B then Exit; Cursor:=T[A].A; Q:=A;
    while Q<=B do begin
      if Removed[Q] then begin
        if (RemoveEnd[Q]<Q) or (RemoveEnd[Q]>B) then
          raise ERewrite.Create('Invalid removed declaration span');
        Result:=Result+Copy(Shader,Cursor,T[Q].A-Cursor)+DeclarationReplacement[Q];
        Cursor:=T[RemoveEnd[Q]].B+1; Q:=RemoveEnd[Q]+1;
        Continue;
      end;
      Idx:=FindName(T[Q].Text);
      { Texture calls are replaced as a unit, never their sampler argument. }
      if (T[Q].Text='texelFetch') or (T[Q].Text='texture2D') or (T[Q].Text='texture') then
        if (Q+3<=B) and (T[Q+1].Text='(') then begin
          Idx:=FindName(T[Q+2].Text);
          if (Idx>=0) and (Layout.Entries[Idx].Kind=ipFloatTexture) then begin
            if T[Q].Directive then raise ERewrite.Create('Mapped texture in preprocessor');
            if not Declared[Idx] then raise ERewrite.Create('Mapped sampler has no supported uniform declaration');
            if T[Q+3].Text<>',' then raise ERewrite.Create('Unsupported sampler expression');
            EndCall:=CloseAt(Q+1,B,'(',')'); Comma1:=Q+3; Comma2:=-1; Depth:=0;
            for R:=Comma1+1 to EndCall-1 do begin
              if (T[R].Text='(')or(T[R].Text='[') then Inc(Depth);
              if (T[R].Text=')')or(T[R].Text=']') then Dec(Depth);
              if (T[R].Text=',')and(Depth=0) then begin
                if Comma2>=0 then raise ERewrite.Create('Unsupported texture overload'); Comma2:=R;
              end;
            end;
            Name:=Getter(Idx); Used[Idx]:=True;
            if T[Q].Text='texelFetch' then begin
              if (Comma2<0) or (Comma2+2<>EndCall) or (T[Comma2+1].Text<>'0') then
                raise ERewrite.Create('Only literal texelFetch LOD 0 is supported');
              X:=RewriteRange(Comma1+1,Comma2-1); Name:=Name+'_texel';
            end else begin
              if Comma2>=0 then raise ERewrite.Create('Texture bias/LOD overload unsupported');
              X:=RewriteRange(Comma1+1,EndCall-1); Name:=Name+'_uv';
            end;
            Result:=Result+Copy(Shader,Cursor,T[Q].A-Cursor)+Name+'('+X+')';
            Cursor:=T[EndCall].B+1; Q:=EndCall+1; Continue;
          end;
          Idx:=-1;
        end;
      if Idx>=0 then begin
        if T[Q].Directive and not ObjectMacroReplacement(Q)then raise ERewrite.Create('Mapped name in preprocessor: '+T[Q].Text+
          ' near='+Copy(Shader,Max(1,T[Q].A-48),112));
        if not Declared[Idx] then raise ERewrite.Create('Mapped name has no supported uniform declaration');
        if (Q>A) and ((T[Q-1].Text='.') or IsTypeToken(T[Q-1].Text)) then
          raise ERewrite.Create('Mapped name shadowing/member access');
        Entry:=Layout.Entries[Idx]; Used[Idx]:=True;
        if Entry.Kind=ipFloatTexture then raise ERewrite.Create('Bare/unsupported texture use');
        R:=Q; X:='';
        if Entry.IsArray then begin
          if (Q+1>B)or(T[Q+1].Text<>'[') then raise ERewrite.Create('Bare array use');
          R:=CloseAt(Q+1,B,'[',']'); if R=Q+2 then raise ERewrite.Create('Empty array index');
          X:=RewriteRange(Q+2,R-1);
        end;
        Y:=Getter(Idx)+'('+X+')';
        Result:=Result+Copy(Shader,Cursor,T[Q].A-Cursor)+Y;
        Cursor:=T[R].B+1; Q:=R+1;
      end else Inc(Q);
    end;
    Result:=Result+Copy(Shader,Cursor,T[B].B-Cursor+1);
  end;

  function ReadExpr(const Offset: String): String;
  begin Result:=HelperPrefix+'read('+Offset+')' end;
  function TexAddress(const Axis: String; Size: Integer; RepeatAxis: Boolean): String;
  begin
    if RepeatAxis then Result:='(('+Axis+' % '+IntToStr(Size)+') + '+IntToStr(Size)+') % '+IntToStr(Size)
    else Result:='clamp('+Axis+', 0, '+IntToStr(Size-1)+')';
  end;
begin
  Rewritten:=Shader; Error:=''; Result:=False;
  if Layout=nil then Exit(Fail('Nil parameter layout'));
  try
    if (HelperPrefix='') or not IsIdentStart(HelperPrefix[1]) then
      Exit(Fail('Invalid helper prefix'));
    for I:=2 to Length(HelperPrefix) do if not IsIdent(HelperPrefix[I]) then
      Exit(Fail('Invalid helper prefix'));
    if (BaseFunction='') or not IsIdentStart(BaseFunction[1]) then
      Exit(Fail('Invalid base function'));
    for I:=2 to Length(BaseFunction) do if not IsIdent(BaseFunction[I]) then
      Exit(Fail('Invalid base function'));
    if DescriptorFunction<>'' then begin
      if not IsIdentStart(DescriptorFunction[1])then Exit(Fail('Invalid descriptor function'));
      for I:=2 to Length(DescriptorFunction)do if not IsIdent(DescriptorFunction[I])then
        Exit(Fail('Invalid descriptor function'));
    end;
    FillChar(NameHeads,SizeOf(NameHeads),$FF);
    SetLength(NextName, Layout.Count);
    for I:=0 to Layout.Count-1 do if Layout.FEntries[I].Name<>'' then
    begin
      if FindName(Layout.FEntries[I].Name)>=0 then
        Exit(Fail('Ambiguous layout names; supply shader-local bindings'));
      J:=Bucket(Layout.FEntries[I].Name);
      NextName[I]:=NameHeads[J];
      NameHeads[J]:=I;
    end;
    Tokenize(Shader,T); if Length(T)=0 then Exit(True);
    SetLength(Removed,Length(T)); SetLength(RemoveEnd,Length(T));
    SetLength(DeclarationReplacement,Length(T));
    SetLength(Declared,Layout.Count); SetLength(Used,Layout.Count);
    for I:=0 to High(T) do if Pos(HelperPrefix,T[I].Text)=1 then
      Exit(Fail('Reserved helper identifier collision'));
    { Remove only declarations whose full grammar and type are understood. }
    I:=0; First:=-1;
    while I<Length(T) do begin
      if T[I].Text<>'uniform' then begin Inc(I); Continue end;
      J:=I+1; while (J<Length(T)) and (T[J].Text<>';') do Inc(J);
      if J=Length(T) then Exit(Fail('Unterminated uniform declaration'));
      HasMapped:=False;
      for K:=I+1 to J-1 do if FindName(T[K].Text)>=0 then HasMapped:=True;
      if HasMapped then begin
        K:=I+1;
        if (I>0) and not T[I-1].Directive and (T[I-1].Text=')') then
          Exit(Fail('Layout-qualified mapped declaration unsupported'));
        if (T[K].Text='lowp')or(T[K].Text='mediump')or(T[K].Text='highp') then Inc(K);
        TypeIndex:=K;
        if T[I].Directive or (K+1>=J) or not IsTypeToken(T[K].Text) then
          Exit(Fail('Unsupported mapped uniform type/block'));
        Inc(K); UniformPrefix:=Copy(Shader,T[I].A,T[K].A-T[I].A); Kept:='';
        while K<J do begin
          NameStart:=K;
          if (T[K].Text='') or not IsIdentStart(T[K].Text[1]) then
            Exit(Fail('Expected simple uniform declarator'));
          N:=FindName(T[K].Text); Inc(K); ArrayDeclarator:=False; L:=1;
          if (K<J) and (T[K].Text='[') then begin
            ArrayDeclarator:=True;
            if (K+2>=J) or (T[K+2].Text<>']') or
              not ResolveArrayCount(T[K+1].Text,L) then begin
              Fn:='Unsupported uniform array size: name='+T[NameStart].Text+
                ' type='+T[TypeIndex].Text+' declaration='+
                Copy(Shader,T[NameStart].A,Min(160,T[J].B-T[NameStart].A+1));
              if N>=0 then Fn:=Fn+' expected='+IntToStr(Layout.Entries[N].ElementCount);
              Exit(Fail(Fn));
            end;
            Inc(K,3);
          end;
          NameEnd:=K-1;
          if (K<J) and (T[K].Text<>',') then
            Exit(Fail('Uniform initializer/nested declarator unsupported'));
          if N>=0 then begin
            E:=Layout.Entries[N];
            if T[TypeIndex].Text<>TypeName(E.Kind) then Exit(Fail('Mapped uniform type differs from layout'));
            if (ArrayDeclarator<>E.IsArray) or
              (ArrayDeclarator and (L<>E.ElementCount)) then
              Exit(Fail('Uniform array length differs from layout'));
            if Declared[N] then Exit(Fail('Duplicate mapped uniform declaration'));
            Declared[N]:=True;
          end else begin
            if Kept<>'' then Kept:=Kept+', ';
            Kept:=Kept+Copy(Shader,T[NameStart].A,T[NameEnd].B-T[NameStart].A+1);
          end;
          if K<J then begin Inc(K); if K=J then Exit(Fail('Trailing uniform comma')) end;
        end;
        if Kept<>'' then DeclarationReplacement[I]:=UniformPrefix+Kept+';';
        RemoveEnd[I]:=J; for K:=I to J do Removed[K]:=True;
        if First<0 then First:=T[I].A;
      end;
      I:=J+1;
    end;
    Body:=Copy(Shader,1,T[0].A-1)+RewriteRange(0,High(T))+Copy(Shader,T[High(T)].B+1,MaxInt);
    if First>=0 then for I:=0 to High(T) do
      if (T[I].A<First) and (FindName(T[I].Text)>=0) then
        Exit(Fail('Mapped reference precedes its uniform declaration'));
    Helpers:='';
    for I:=0 to Layout.Count-1 do if Declared[I] then begin
      E:=Layout.Entries[I]; Fn:=Getter(I); N:=Columns(E.Kind);
      if DescriptorFunction='' then S:=IntToStr(E.Vec4Offset)
      else S:='int('+HelperPrefix+'descriptor('+IntToStr(I)+',0).x)';
      if E.IsArray then S:=S+' + i * '+IntToStr(N);
      if E.Kind=ipFloatTexture then begin
        if DescriptorFunction<>'' then begin
          Helpers:=Helpers+'vec4 '+Fn+'_texel(ivec2 p) { ivec4 d=ivec4('+HelperPrefix+
            'descriptor('+IntToStr(I)+',0)); return '+ReadExpr('d.x + p.y * d.z + p.x')+'; }'+#10;
          Helpers:=Helpers+'vec4 '+Fn+'_sample(ivec2 p) { ivec4 d=ivec4('+HelperPrefix+
            'descriptor('+IntToStr(I)+',0)); vec4 w='+HelperPrefix+'descriptor('+IntToStr(I)+',1); '+
            'p=ivec2(w.x!=0.0 ? ((p.x % d.z)+d.z)%d.z : clamp(p.x,0,d.z-1), '+
            'w.y!=0.0 ? ((p.y % d.w)+d.w)%d.w : clamp(p.y,0,d.w-1)); return '+Fn+'_texel(p); }'+#10;
          Fetch:='vec2 size='+HelperPrefix+'descriptor('+IntToStr(I)+',0).zw; ';
          if LinearTextures then Fetch:=Fetch+'vec2 p=uv*size-0.5; ivec2 q=ivec2(floor(p)); vec2 f=fract(p); '+
            'return mix(mix('+Fn+'_sample(q),'+Fn+'_sample(q+ivec2(1,0)),f.x),mix('+Fn+
            '_sample(q+ivec2(0,1)),'+Fn+'_sample(q+ivec2(1,1)),f.x),f.y);'
          else Fetch:=Fetch+'return '+Fn+'_sample(ivec2(floor(uv*size)));';
          Helpers:=Helpers+'vec4 '+Fn+'_uv(vec2 uv) { '+Fetch+' }'+#10;
          Continue;
        end;
        Helpers:=Helpers+'vec4 '+Fn+'_texel(ivec2 p) { return '+
          ReadExpr(IntToStr(E.Vec4Offset)+' + p.y * '+IntToStr(E.Width)+' + p.x')+'; }'+#10;
        Helpers:=Helpers+'vec4 '+Fn+'_sample(ivec2 p) { p = ivec2('+
          TexAddress('p.x',E.Width,E.RepeatS)+', '+TexAddress('p.y',E.Height,E.RepeatT)+'); return '+Fn+'_texel(p); }'+#10;
        if LinearTextures then Fetch:='vec2 p = uv * vec2('+IntToStr(E.Width)+', '+IntToStr(E.Height)+') - 0.5; '+
          'ivec2 q = ivec2(floor(p)); vec2 f = fract(p); return mix(mix('+Fn+'_sample(q), '+Fn+
          '_sample(q+ivec2(1,0)), f.x), mix('+Fn+'_sample(q+ivec2(0,1)), '+Fn+'_sample(q+ivec2(1,1)), f.x), f.y);'
        else Fetch:='return '+Fn+'_sample(ivec2(floor(uv * vec2('+IntToStr(E.Width)+', '+IntToStr(E.Height)+'))));';
        Helpers:=Helpers+'vec4 '+Fn+'_uv(vec2 uv) { '+Fetch+' }'+#10;
        Continue;
      end;
      OffsetInit:='';
      if DescriptorFunction<>'' then begin OffsetInit:='int o='+S+'; ';S:='o' end;
      case E.Kind of
        ipFloat: Fetch:=ReadExpr(S)+'.x'; ipInt: Fetch:='int('+ReadExpr(S)+'.x)';
        ipBool: Fetch:='('+ReadExpr(S)+'.x != 0.0)';
        ipVec2: Fetch:=ReadExpr(S)+'.xy'; ipVec3: Fetch:=ReadExpr(S)+'.xyz';
        ipVec4: Fetch:=ReadExpr(S);
        ipMat3,ipMat4: begin
          Fetch:=TypeName(E.Kind)+'(';
          for J:=0 to N-1 do begin
            if J>0 then Fetch:=Fetch+', '; Fetch:=Fetch+ReadExpr(S+' + '+IntToStr(J));
            if E.Kind=ipMat3 then Fetch:=Fetch+'.xyz';
          end;
          Fetch:=Fetch+')';
        end;
      end;
      S:=''; if E.IsArray then S:='int i';
      Helpers:=Helpers+TypeName(E.Kind)+' '+Fn+'('+S+') { '+OffsetInit+'return '+Fetch+'; }'+#10;
    end;
    if Helpers='' then begin Rewritten:=Body; Exit(True) end;
    if DescriptorFunction<>'' then Helpers:='int '+DescriptorFunction+'();'+#10+
      'vec4 '+HelperPrefix+'descriptor(int s,int r) { int p='+DescriptorFunction+
      '()+s*2+r; return texelFetch(castle_InstanceData,ivec2(p%1024,p/1024),0); }'+#10+Helpers;
    Helpers:=#10+'int '+BaseFunction+'();'+#10+
      'vec4 '+HelperPrefix+'read(int o) { int p = '+BaseFunction+'() + o; return texelFetch(castle_InstanceData, ivec2(p % 1024, p / 1024), 0); }'+#10+Helpers;
    { A mapped uniform may be in one branch of #ifdef, while another helper
      is required in the opposite branch. Keep all generated helpers outside
      conditional directives; retain mandatory version/extension headers. }
    HelperAt:=1;LinePos:=1;
    while LinePos<=Length(Body)do begin
      EndLine:=LinePos;
      while(EndLine<=Length(Body))and not(Body[EndLine]in[#10,#13])do Inc(EndLine);
      TextLine:=Trim(Copy(Body,LinePos,EndLine-LinePos));
      if(Pos('#version',TextLine)=1)or(Pos('#extension',TextLine)=1)then begin
        while(EndLine<=Length(Body))and(Body[EndLine]in[#10,#13])do Inc(EndLine);
        HelperAt:=EndLine;
      end else if(TextLine<>'')and(Pos('//',TextLine)<>1)then Break;
      LinePos:=EndLine;
      while(LinePos<=Length(Body))and(Body[LinePos]in[#10,#13])do Inc(LinePos);
    end;
    Insert(Helpers,Body,HelperAt); Rewritten:=Body; Result:=True;
  except on Ex: ERewrite do begin Error:=Ex.Message; Rewritten:=Shader; Result:=False end end;
end;

function RewriteInstanceParameters(const Bindings: TInstanceParameterBindings;
  const Shader: String; const Stage: TInstanceShaderStage;
  out Rewritten, Error: String; const LinearTextures: Boolean;
  const HelperPrefix: String; const BaseFunction: String;
  const DescriptorFunction: String): Boolean;
var View: TInstanceParameterLayout; I,J,K: Integer; Name: String;
begin
  Rewritten:=Shader; Error:=''; Result:=False;
  View:=TInstanceParameterLayout.Create;
  try
    SetLength(View.FEntries,Length(Bindings));
    for I:=0 to High(Bindings) do begin
      Name:=Bindings[I].Name;
      if (Name='') or not IsIdentStart(Name[1]) then begin Error:='Invalid binding name'; Exit end;
      for K:=2 to Length(Name) do if not IsIdent(Name[K]) then begin Error:='Invalid binding name'; Exit end;
      for J:=0 to I-1 do if Bindings[J].Name=Name then begin Error:='Duplicate binding name'; Exit end;
      View.FEntries[I]:=Bindings[I].Entry; View.FEntries[I].Name:=Name;
      if (View.FEntries[I].Vec4Offset<0) or (View.FEntries[I].ElementCount<=0) or
        (View.FEntries[I].ElementCount>(High(Integer)-View.FEntries[I].Vec4Offset) div Columns(View.FEntries[I].Kind)) then
      begin Error:='Invalid binding range'; Exit end;
      if View.FEntries[I].Kind=ipFloatTexture then
        if (View.FEntries[I].Width<=0) or (View.FEntries[I].Height<=0) or
          (Int64(View.FEntries[I].Width)*View.FEntries[I].Height<>View.FEntries[I].ElementCount) then
        begin Error:='Invalid binding texture dimensions'; Exit end;
    end;
    Result:=RewriteInstanceParameters(View,Shader,Stage,Rewritten,Error,LinearTextures,HelperPrefix,BaseFunction,DescriptorFunction);
  finally View.Free end;
end;
end.
