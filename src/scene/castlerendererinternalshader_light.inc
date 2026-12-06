{%MainUnit castlerendererinternalshader.pas}
{
  Copyright 2010-2024 Michalis Kamburelis.

  This file is part of "Castle Game Engine".

  "Castle Game Engine" is free software; see the file COPYING.md,
  included in this distribution, for details about the copyright.

  "Castle Game Engine" is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.

  ----------------------------------------------------------------------------
}

{ Generating shader code for lights. }

{$ifdef read_interface}

//type
  TLightingModel = (lmPhong, lmPhysical, lmUnlit);

  { Values, not pointer-only identity: fields can be changed directly in the
    editor and a light allocation may reuse an address. The effective matrix
    includes camera/pass and scene transforms; context lifetime is the program. }
  TPreparedLightKey = packed record
    Kind: Byte;
    Position: TVector4;
    Direction, Color, Attenuation: TVector3;
    Intensity, AmbientIntensity, Radius: Single;
    CosCutoff, BeamWidth, Exponent, Cutoff: Single;
    HasRadius, HasAttenuation: Boolean;
    ToEye: TMatrix4;
  end;

  TLightUniformKind = (luPosition, luRadius, luSpotCosCutoff, luBeamWidth,
    luSpotDirection, luSpotExponent, luSpotCutoff, luAttenuation,
    luAmbientColor, luColor);

  TLightUniforms = class
    class var PreparedHits, PreparedMisses: QWord;
    var
    PreparedKey: TPreparedLightKey;
    PreparedValid, PreparedEnabled, PreparedDiagnostics: Boolean;
    Number: Cardinal;
    ShaderProgram: TGLSLProgram;
    Handles: array [TLightUniformKind] of TGLSLUniform;
    AnyActive: Boolean;

    { Current values provided to OpenGL(ES) for these uniforms.

      Note that they are initially filled with zero.

      This is correct, as OpenGL and OpenGLES docs say:
      """
      All active uniform variables defined in a program object
      are initialized to 0 when the program object is linked successfully.
      """

      https://www.khronos.org/registry/OpenGL-Refpages/gl4/html/glUniform.xhtml
      https://www.khronos.org/registry/OpenGL-Refpages/es3.0/html/glUniform.xhtml
    }
    Position: TVector3;
    Radius: Single;
    SpotCosCutoff: Single;
    SpotBeamWidth: Single;
    SpotDirection: TVector3;
    SpotExponent: Single;
    SpotCutoff: Single;
    Attenuation: TVector3;
    AmbientColor, Color: TVector3;

    constructor Create(const AProgram: TGLSLProgram; const ANumber: Cardinal);
    procedure SetUniform(const Kind: TLightUniformKind;
      var CurrentValue: Single; const NewValue: Single); overload;
    procedure SetUniform(const Kind: TLightUniformKind;
      var CurrentValue: TVector3; const NewValue: TVector3); overload;
    procedure SetUniform(const Kind: TLightUniformKind;
      var CurrentValue: TVector4; const NewValue: TVector4); overload;
  end;

  TLightUniformsList = {$ifdef FPC}specialize{$endif} TObjectList<TLightUniforms>;

  { Manage GLSL defines for TLightShader. }
  TLightDefine = (
    ldTypePositional,
    ldTypeSpot,
    ldTypeEnvironment,
    ldTypePunctual,
    ldHasAttenuation,
    ldHasRadius,
    ldHasAmbient,
    ldHasSpecular,
    ldHasBeamWidth,
    ldHasSpotExponent);

  { Generating shader code to handle a single light.
    Follows castlerendererinternalshader_feature_api.md API conventions. }
  TLightShader = class
  private
    Number: Cardinal;
    Node: TAbstractLightNode;
    Light: PLightInstance;
    Shader: TShader;
    { Code calculated (on demand, when method called) using above vars. }
    FCode: TShaderSource;
    { Calculated by Prepare. Stored as TLightDefine array,
      since TLightShader.Prepare is executed very often and must be fast.
      Only TLightShader.Code actually changes it to a string. }
    Defines: array [0..9] of TLightDefine;
    DefinesCount: Cardinal;
  public
    RenderingCamera: TRenderingCamera; //< Set this after construction.
    LightingModel: TLightingModel;
    destructor Destroy; override;
    procedure Reset;
    { Prepare some stuff for Code generation, update Hash for this light shader. }
    procedure Prepare(var Hash: TShaderCodeHash; const LightNumber: Cardinal);
    function Code: TShaderSource;
    procedure SetDynamicUniforms(AProgram: TX3DShaderProgram);
  end;

  TLightShaders = class({$ifdef FPC}specialize{$endif} TObjectList<TLightShader>)
  private
    function Find(const Node: TAbstractLightNode; out Shader: TLightShader): boolean;
  end;

{$endif read_interface}

{$ifdef read_implementation}

{ TLightUniforms ------------------------------------------------------- }

constructor TLightUniforms.Create(const AProgram: TGLSLProgram; const ANumber: Cardinal);
const Names: array [TLightUniformKind] of String = (
  'Position', 'Radius', 'SpotCosCutoff', 'BeamWidth', 'SpotDirection',
  'SpotExponent', 'SpotCutoff', 'Attenuation', 'AmbientColor', 'Color');
var Kind: TLightUniformKind; Prefix: String;
begin
  inherited Create;
  Number := ANumber;
  ShaderProgram := AProgram;
  Prefix := 'castle_LightSource' + IntToStr(Number);
  for Kind := Low(Kind) to High(Kind) do begin
    Handles[Kind] := AProgram.Uniform(Prefix + Names[Kind], umIgnore);
    AnyActive := AnyActive or (Handles[Kind].Location <> GLUniformLocationNone);
  end;
  PreparedEnabled := GetEnvironmentVariable('REZVIVO_LEGACY_LIGHT_BINDINGS') <> '1';
  PreparedDiagnostics := GetEnvironmentVariable('REZVIVO_RENDER_DIAGNOSTICS') = '1';
end;

procedure TLightUniforms.SetUniform(const Kind: TLightUniformKind;
  var CurrentValue: Single; const NewValue: Single);
begin
  if CurrentValue <> NewValue then
  begin
    Handles[Kind].SetValue(NewValue);
    CurrentValue := NewValue;
  end;
end;

procedure TLightUniforms.SetUniform(const Kind: TLightUniformKind;
  var CurrentValue: TVector3; const NewValue: TVector3);
begin
  if not TVector3.PerfectlyEquals(CurrentValue, NewValue) then
  begin
    Handles[Kind].SetValue(NewValue);
    CurrentValue := NewValue;
  end;
end;

procedure TLightUniforms.SetUniform(const Kind: TLightUniformKind;
  var CurrentValue: TVector4; const NewValue: TVector4);
begin
  if not TVector4.PerfectlyEquals(CurrentValue, NewValue) then
  begin
    Handles[Kind].SetValue(NewValue);
    CurrentValue := NewValue;
  end;
end;

{ TLightShader --------------------------------------------------------------- }

destructor TLightShader.Destroy;
begin
  FreeAndNil(FCode);
  inherited;
end;

procedure TLightShader.Reset;
begin
  { Reuse only the allocation, never borrowed scene/view state or generated
    source. A pooled slot may describe a completely different light next draw. }
  FreeAndNil(FCode);
  Number := 0;
  Node := nil;
  Light := nil;
  Shader := nil;
  RenderingCamera := nil;
  DefinesCount := 0;
  LightingModel := Low(TLightingModel);
end;

const
  LightDefines: array [TLightDefine] of record
    Name: String;
    Hash: UInt32;
  end =
  ( (Name: 'LIGHT%d_TYPE_POSITIONAL'  ; Hash: 107; ),
    (Name: 'LIGHT%d_TYPE_SPOT'        ; Hash: 109; ),
    (Name: 'LIGHT%d_TYPE_ENVIRONMENT' ; Hash: 421; ),
    (Name: 'LIGHT%d_TYPE_PUNCTUAL'    ; Hash: 443; ),
    (Name: 'LIGHT%d_HAS_ATTENUATION'  ; Hash: 113; ),
    (Name: 'LIGHT%d_HAS_RADIUS'       ; Hash: 127; ),
    (Name: 'LIGHT%d_HAS_AMBIENT'      ; Hash: 131; ),
    (Name: 'LIGHT%d_HAS_SPECULAR'     ; Hash: 137; ),
    (Name: 'LIGHT%d_HAS_BEAM_WIDTH'   ; Hash: 139; ),
    (Name: 'LIGHT%d_HAS_SPOT_EXPONENT'; Hash: 149; )
  );

procedure TLightShader.Prepare(var Hash: TShaderCodeHash; const LightNumber: Cardinal);

  procedure Define(const D: TLightDefine);
  begin
    Assert(DefinesCount <= High(Defines), 'Too many light #defines, increase High(TLightShader.Defines)');
    Defines[DefinesCount] := D;
    Inc(DefinesCount);
    Hash.AddInteger(LightDefines[D].Hash * (LightNumber + 1));
  end;

begin
  DefinesCount := 0;
  Hash.AddInteger(101);

  if Node is TAbstractPositionalLightNode then
  begin
    Define(ldTypePositional);
    if Node is TSpotLightNode_1 then
    begin
      Define(ldTypeSpot);
      Define(ldHasSpotExponent);
    end else
    if Node is TSpotLightNode then
    begin
      Define(ldTypeSpot);
      Define(ldHasBeamWidth);
    end;

    if TAbstractPositionalLightNode(Node).HasAttenuation then
      Define(ldHasAttenuation);

    if TAbstractPositionalLightNode(Node).HasRadius then
      Define(ldHasRadius);
  end;
  if Node.FdAmbientIntensity.Value <> 0 then
    Define(ldHasAmbient);
  if (Shader.Material is TPhongMaterialInfo) and
     (not TPhongMaterialInfo(Shader.Material).SpecularColor.IsPerfectlyZero) then
    Define(ldHasSpecular);
  if Node is TAbstractPunctualLightNode then
    Define(ldTypePunctual);
  if Node is TEnvironmentLightNode then
    Define(ldTypeEnvironment);
end;

function TLightShader.Code: TShaderSource;

  { Convert Defines list into a string of GLSL code. }
  function DefinesStr: String;
  var
    I: Integer;
  begin
    Result := '';
    for I := 0 to DefinesCount - 1 do
      Result := Result + '#define ' + Format(LightDefines[Defines[I]].Name, [Number]) + NL;
  end;

const
  TemplateLight: array [TLightingModel] of String = (
    {$I lighting_model_phong_add_light.glsl.inc},
    {$I lighting_model_physical_add_light.glsl.inc},
    {$I lighting_model_unlit_add_light.glsl.inc}
  );
var
  LightShader: String;
  LightingStage: TShaderType;
begin
  if FCode = nil then
  begin
    FCode := TShaderSource.Create;

    LightShader := TemplateLight[LightingModel];
    LightShader := StringReplace(LightShader,
      '<Light>', IntToStr(Number), [rfReplaceAll]);

    if Shader.PhongShading then
      LightingStage := stFragment
    else
      LightingStage := stVertex;
    FCode[LightingStage].Add(DefinesStr + LightShader);

    if Node <> nil then
      Shader.EffectsGenerateCode(Node.FdEffects, FCode);
  end;

  Result := FCode;
end;

procedure TLightShader.SetDynamicUniforms(AProgram: TX3DShaderProgram);

  procedure BindEnvironmentTexture(const Field: TSFNode);
  begin
    { Programs are shared by scenes, lights are not. Retaining the first
      light's field in UniformsTextures leaves a dangling pointer when an
      avatar is replaced while another draw still uses this program. }
    if (Field.Value <> nil) and
       (AProgram.Uniform(Field.X3DName, umIgnore).Location <> GLUniformLocationNone) then
      AProgram.SharedUniformsTextures.Add(Field);
  end;
var
  Uniforms: TLightUniforms;
  Color3, AmbientColor3: TVector3;
  Position: TVector4;
  LiPos: TAbstractPositionalLightNode;
  LiSpot1: TSpotLightNode_1;
  LiSpot: TSpotLightNode;
  LightToEyeSpace: PMatrix4;
  Key: TPreparedLightKey;
  ResolvedColor:TVector3;
  ResolvedIntensity:Single;
  EffectiveLight:PLightInstance;
  InstanceLight:TLightInstance;
begin
  { Resolve once per linked program/slot, not per shape. A depth or unlit
    variant may have no builtin light inputs at all. Light effects are still
    applied by the caller; environment samplers keep their separate binding. }
  if Node is TEnvironmentLightNode then
  begin
    BindEnvironmentTexture(TEnvironmentLightNode(Node).FdDiffuseTexture);
    BindEnvironmentTexture(TEnvironmentLightNode(Node).FdSpecularTexture);
  end;
  while Number >= AProgram.FLightUniformsList.Count do
    AProgram.FLightUniformsList.Add(TLightUniforms.Create(AProgram,
      AProgram.FLightUniformsList.Count));
  Uniforms := AProgram.FLightUniformsList[Number];
  if not Uniforms.AnyActive then Exit;

  ResolvedColor:=TSFColor(ResolveInstanceValue(AProgram.InstanceValues,Node.FdColor)).Value;
  ResolvedIntensity:=TSFFloat(ResolveInstanceValue(AProgram.InstanceValues,Node.FdIntensity)).Value;
  EffectiveLight:=Light;
  if(AProgram.InstanceValues<>nil)and(Node is TDirectionalLightNode)then begin
    InstanceLight:=Light^;
    InstanceLight.Direction:=InstanceLight.Transform.MultDirection(
      TSFVec3f(ResolveInstanceValue(AProgram.InstanceValues,TDirectionalLightNode(Node).FdDirection)).Value);
    if InstanceLight.Direction.LengthSqr>0 then InstanceLight.Direction:=InstanceLight.Direction.Normalize;
    EffectiveLight:=@InstanceLight;
  end;
  if Uniforms.PreparedEnabled then
  begin
    FillChar(Key, SizeOf(Key), 0);
    Key.Color := ResolvedColor;
    Key.Intensity := ResolvedIntensity;
    Key.AmbientIntensity := Node.FdAmbientIntensity.Value;
    if Node is TAbstractPunctualLightNode then
    begin
      Key.Kind := 1;
      Key.Position := EffectiveLight^.Position;
      if EffectiveLight^.WorldCoordinates then Key.ToEye := RenderingCamera.Matrix
      else Key.ToEye := Shader.SceneModelView;
      if Node is TAbstractPositionalLightNode then
      begin
        Key.Kind := 2;
        LiPos := TAbstractPositionalLightNode(Node);
        Key.HasRadius := LiPos.HasRadius;
        if Key.HasRadius then Key.Radius := EffectiveLight^.Radius;
        Key.HasAttenuation := LiPos.HasAttenuation;
        if Key.HasAttenuation then Key.Attenuation := LiPos.FdAttenuation.Value;
        if LiPos is TSpotLightNode_1 then
        begin
          Key.Kind := 3; LiSpot1 := TSpotLightNode_1(Node);
          Key.CosCutoff := LiSpot1.SpotCosCutoff;
          Key.Direction := EffectiveLight^.Direction;
          Key.Exponent := LiSpot1.SpotExponent;
        end else
        if LiPos is TSpotLightNode then
        begin
          Key.Kind := 4; LiSpot := TSpotLightNode(Node);
          Key.CosCutoff := LiSpot.SpotCosCutoff;
          Key.Direction := EffectiveLight^.Direction;
          Key.BeamWidth := LiSpot.FdBeamWidth.Value;
          Key.Cutoff := LiSpot.FdCutOffAngle.Value;
        end;
      end;
    end;
    if Uniforms.PreparedValid and CompareMem(@Key, @Uniforms.PreparedKey, SizeOf(Key)) then
    begin
      if Uniforms.PreparedDiagnostics then Inc(TLightUniforms.PreparedHits);
      Exit;
    end;
    Uniforms.PreparedKey := Key;
    Uniforms.PreparedValid := true;
    if Uniforms.PreparedDiagnostics then Inc(TLightUniforms.PreparedMisses);
  end;

  { calculate Color3 = light color * light intensity }
  Color3 := ResolvedColor * ResolvedIntensity;

  { calculate AmbientColor3 = light color * light ambient intensity }
  AmbientColor3 := ResolvedColor * Node.FdAmbientIntensity.Value;

  if Node is TAbstractPunctualLightNode then
  begin
    if EffectiveLight^.WorldCoordinates then
      LightToEyeSpace := @RenderingCamera.Matrix
    else
      LightToEyeSpace := @Shader.SceneModelView;

    { This is incorrect, at least on Linux x86_64 and Darwin x86_64
      (works OK on Darwin i386), with FPC 3.0.2.
      Possibly TGenericMatrix4.Multiply has then equal addresses
      for Result and argument, although I didn't manage to "catch it red-handed"
      (it seems that merely adding a check to TGenericMatrix4.Multiply
      about it, disables this optimization, so everything is OK then). }
    // Position := EffectiveLight^.Position;
    // Position := LightToEyeSpace^ * Position;
    Position := LightToEyeSpace^ * EffectiveLight^.Position;

    { Note that we cut off last component of Node.Position,
      we don't need it. #defines tell the shader whether we deal with directional
      or positional light. }
    Uniforms.SetUniform(luPosition, Uniforms.Position,
      Position.XYZ);

    if Node is TAbstractPositionalLightNode then
    begin
      LiPos := TAbstractPositionalLightNode(Node);

      if LiPos.HasRadius then
      begin
        Uniforms.SetUniform(luRadius, Uniforms.Radius,
          Approximate3DScale(LightToEyeSpace^) * EffectiveLight^.Radius);
      end;

      if LiPos is TSpotLightNode_1 then
      begin
        LiSpot1 := TSpotLightNode_1(Node);
        Uniforms.SetUniform(luSpotCosCutoff, Uniforms.SpotCosCutoff,
          LiSpot1.SpotCosCutoff);
        Uniforms.SetUniform(luSpotDirection, Uniforms.SpotDirection,
          LightToEyeSpace^.MultDirection(EffectiveLight^.Direction));
        Uniforms.SetUniform(luSpotExponent, Uniforms.SpotExponent,
          LiSpot1.SpotExponent);
      end else
      if LiPos is TSpotLightNode then
      begin
        LiSpot := TSpotLightNode(Node);
        Uniforms.SetUniform(luSpotCosCutoff, Uniforms.SpotCosCutoff,
          LiSpot.SpotCosCutoff);
        Uniforms.SetUniform(luSpotDirection, Uniforms.SpotDirection,
          LightToEyeSpace^.MultDirection(EffectiveLight^.Direction));
        Uniforms.SetUniform(luBeamWidth, Uniforms.SpotBeamWidth,
          LiSpot.FdBeamWidth.Value);
        Uniforms.SetUniform(luSpotCutoff, Uniforms.SpotCutoff,
          LiSpot.FdCutOffAngle.Value);
      end;

      if LiPos.HasAttenuation then
        Uniforms.SetUniform(luAttenuation, Uniforms.Attenuation,
          LiPos.FdAttenuation.Value);
    end;
  end;

  if Node.FdAmbientIntensity.Value <> 0 then
    Uniforms.SetUniform(luAmbientColor, Uniforms.AmbientColor, AmbientColor3);

  Uniforms.SetUniform(luColor, Uniforms.Color, Color3);
end;

{ TLightShaders -------------------------------------------------------------- }

function TLightShaders.Find(const Node: TAbstractLightNode; out Shader: TLightShader): boolean;
var
  I: Integer;
begin
  for I := 0 to Count - 1 do
    if Items[I].Node = Node then
    begin
      Shader := Items[I];
      Exit(true);
    end;
  Shader := nil;
  Result := false;
end;

{$endif read_implementation}
