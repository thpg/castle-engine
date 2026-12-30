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

{ Mesh rendering.
  This is internal for CastleInternalRenderer unit and
  used by TRenderer.

  - This was split from TRenderer, first of all to make
    TRenderer smaller.
    TRenderer class is already large and complicated.

  - TMeshRenderer and descendants are created
    only for the time of one RenderShape call.
    The allows to reason about them easier.

  - Note: Avoid abusing the fact that this is in the same unit
    as TRenderer, avoid accessing TRenderer private stuff.
    The rendering classes are already complicated,
    keeping them cleanly separated makes it easier to reason about them.
}

type
  { Base abstract class for rendering using VBO, shaders --- the normal
    OpenGL stuff. }
  TMeshRenderer = class
  private
    FRenderer: TRenderer;
    FShape: TX3DRendererShape;
    FGeometry: TAbstractGeometryNode;
    FState: TX3DGraphTraverseState;
  protected
    { Current rendering properties, constant for the whole
      lifetime of the renderer, set in constructor. }
    property Renderer: TRenderer read FRenderer;
    property Shape: TX3DRendererShape read FShape;
    property Geometry: TAbstractGeometryNode read FGeometry;
    property State: TX3DGraphTraverseState read FState;
  public
    PrepareRenderShape: Boolean;

    CurrentMeshShader: TX3DShaderProgramBase;

    { Complete transformation from shape local coordinates to camera shape:
      Camera transformation * scene transformation * shape transformation. }
    ShapeModelView: TMatrix4;

    RenderOptions: TCastleRenderOptions;

    { Custom shader to use, if non-nil:
      Overrides whatever shaders have been determined
      for the rendering (built-in CGE or from X3D file).
      In practice, used now to set shaders when generating shadow maps. }
    CustomShaders: TCustomShaders;

    constructor Create(ARenderer: TRenderer; AShape: TX3DRendererShape);

    { Render the whole geometry.

      For some details what is, and what is not yet set in OpenGL
      before this, you have to see TVRMLOpenGLRender.RenderShape
      implementation.

      Material for VRML 1.0: currently bound material is zero.
      You can set Arrays.Color inside for VRML 1.0 material changes inside.

      Texture: you only have to generate texture coordinates in descendants.
      For all texture units < TexCoordsNeeded. (For other tex units,
      do not generate texture coords,
      they may not be even declared in shader code.)
      Do not change here the bound texture or operate on texture matrix
      or texture enabled state. }
    procedure Render; virtual; abstract;
  end;

  { Base abstract class for rendering nodes with explicit "coord" field.
    (Both IndexedXxx and not indexed). Uses TArraysGenerator
    instance to generate TGeometryArrays contents, then renders them. }
  TBaseCoordinateRenderer = class(TMeshRenderer)
  private
    { Available inside RenderCoordinate* }
    Arrays: TGeometryArrays;
    ProfileData:TCastleRenderVertexData;
    ProfileStreams:TShapeProfileStreams;
    DeformationUniformsSkipped: Boolean;
    WarmupLinkPending: Boolean;
    CameraDepthProgram: Boolean;
    ReadyDepthVbo: TGLBuffer;
    UniformTextureBase: Cardinal;
    function SelectReadyDepth(const P: TX3DShaderProgram): Boolean;
    function PerVertexColor: Boolean;
    function CachedPoseDecision(const ProgramObject: TX3DShaderProgram): TPoseCacheDecision;
  protected
    { Override these to render contents of Arrays.
      These are all called only when Coord is assigned.
      RenderCoordinateBegin, RenderCoordinateEnd are called around actual
      vertex arrays rendering.
      @groupBegin }
    procedure RenderCoordinateBegin; virtual;
    procedure RenderCoordinateEnd; virtual;
    { @groupEnd }
  public
    { Set this to non-zero to use this VBO during rendering,
      assuming Arrays contents are already loaded there.
      In this case, Arrays data must be already freed
      (by TGeometryArrays.FreeData). }
    Vbo: TVboArrays;

    Vao: TVertexArrayObject;

    { You have to set this before calling Render, to enable proper shading. }
    Shader: TShader;

    { Used (and updated) to the number of OpenGL texture units reserved. }
    BoundTextureUnits: Cardinal;

    Lighting: boolean;

    { Don't override this, it is already overridden here
      to do everything necessary. }
    procedure Render; override;
  end;

  TTextureCoordinateRenderer = class(TBaseCoordinateRenderer)
  {$ifndef OpenGLES}
  private
    RestoreDefaultTexCoord: boolean;
  {$endif}
  protected
    procedure RenderCoordinateBegin; override;
    procedure RenderCoordinateEnd; override;
  end;

  TFogCoordinateRenderer = class(TTextureCoordinateRenderer)
  protected
    procedure RenderCoordinateBegin; override;
    procedure RenderCoordinateEnd; override;
  end;

  TColorPerVertexCoordinateRenderer = class(TFogCoordinateRenderer)
  {$ifndef OpenGLES}
  private
    MaterialFromColorEnabled: boolean;
  {$endif}
  protected
    procedure RenderCoordinateBegin; override;
    procedure RenderCoordinateEnd; override;
  end;

  TSkinnedRenderer = class(TColorPerVertexCoordinateRenderer)
  protected
    procedure RenderCoordinateBegin; override;
  end;

  { In RenderCoordinateBegin,
    this calculates @link(CurrentMeshShader) and sets RenderContext.CurrentProgram,
    possibly linking the shader configured in @link(Shader).

    So everything that needs to be done before linking @link(Shader),
    everything that can change shader code, shader hash... has to be done earlier. }
  TShaderCoordinateRenderer = class(TSkinnedRenderer)
  protected
    procedure RenderCoordinateBegin; override;
  end;

  TCompleteCoordinateRenderer = TShaderCoordinateRenderer;

{ TMeshRenderer ---------------------------------------------------------- }

constructor TMeshRenderer.Create(ARenderer: TRenderer;
  AShape: TX3DRendererShape);
begin
  inherited Create;

  FRenderer := ARenderer;
  FShape := AShape;
  FGeometry := AShape.Geometry;
  FState := AShape.State;
end;

{ TBaseCoordinateRenderer ------------------------------------------------ }

function TBaseCoordinateRenderer.CachedPoseDecision(
  const ProgramObject: TX3DShaderProgram): TPoseCacheDecision;
var
  Input: TPoseCacheInput;
  {$ifndef OpenGLES}C: TShapePoseCache;{$endif}
begin
  Input := Default(TPoseCacheInput);
  if Renderer.InstanceBatch<>nil then Exit(DecidePoseCache(Input));
  {$ifndef OpenGLES}
  if (ProgramObject=nil) or not ProgramObject.CachedDeformation then Exit(DecidePoseCache(Input));
  C:=nil;if Shape.Cache<>nil then C:=Shape.Cache.PoseCache(Renderer.InstanceValues);
  if (C <> nil) and (ProgramObject <> nil) then
  begin
    Input.Frame := TFramesPerSecond.FrameId;
    Input.Revision := RenderOptions.CachedAnimationRevision;
    if Renderer.InstanceValues<>nil then Input.Revision:=Renderer.InstanceValues.PoseRevision;
    Input.CacheEnabled := UseCachedRiderMeshes;
    Input.ProgramSupportsCache := ProgramObject.CachedDeformation;
    Input.HasSourceBuffer := Vbo[vtCoordinate] <> GLObjectNone;
    Input.UniqueOwner := (Renderer.InstanceValues<>nil)or(Shape.Cache.References=1);
    Input.Requested := RequireDeformedMeshBuffers or
      (Renderer.RenderingCamera.Target = rtShadowMap) or (C.PoseFrame = Input.Frame);
    Input.PoseValid := C.PoseValid;
    Input.PoseBuffersReady := (C.PoseVbo[0] <> GLObjectNone) and
      (C.PoseVbo[1] <> GLObjectNone);
    Input.ExpectedBytes := QWord(Arrays.Count) * (10 * SizeOf(Single));
    Input.PoseBytes := C.PoseSize;
    Input.PoseFrame := C.PoseFrame;
    Input.PoseRevision := C.PoseRevision;
  end;
  {$endif}
  Result := DecidePoseCache(Input);
end;

{$ifndef OpenGLES}
const
  PoseStride = 10 * SizeOf(Single);

procedure AdvancePoseFrame(const C: TShapePoseCache; const Frame: QWord);
begin
  if C.PoseFrame <> Frame then
  begin
    C.PoseFrame := Frame;
    if C.PosePending then
    begin
      C.PoseRead := 1 - C.PoseRead;
      C.PosePending := false;
    end;
  end;
end;
{$endif}

function TBaseCoordinateRenderer.SelectReadyDepth(const P: TX3DShaderProgram): Boolean;
{$ifndef OpenGLES}
var
  Decision: TPoseCacheDecision;
  C: TShapePoseCache;
{$endif}
begin
  Result := False;
  {$ifndef OpenGLES}
  if not P.PositionOnlyReplay or (Renderer.ShadowMapsShaders = nil) or
     (Renderer.InstanceBatch <> nil) or PrepareRenderShape or ResourceWarmupActive then Exit;
  Decision := CachedPoseDecision(P);
  if not Decision.SkipDeformationUniforms then Exit;
  { No effect/texture setup between the validity check and the draw. Use
    the same pending-buffer transition as feedback and the colour pass. }
  C := Shape.Cache.PoseCache(Renderer.InstanceValues);
  if C.SharedLease <> nil then Exit;
  AdvancePoseFrame(C, Decision.Frame);
  ReadyDepthVbo := C.PoseVbo[C.PoseRead];
  CurrentMeshShader := Renderer.ShadowMapsShaders.Shader[False];
  RenderContext.CurrentProgram := CurrentMeshShader;
  Inc(CachedMeshDraws);
  Inc(Renderer.CameraDepthReplay);
  Inc(Renderer.CameraDepthPositions);
  Result := True;
  {$endif}
end;

procedure TBaseCoordinateRenderer.Render;
var
  Attribs: TGLSLAttributeList;
  EnabledLocations: array[0..63] of TGLint;
  EnabledCount: Integer;
  EnabledMask: QWord;

  procedure TrackAttribute(const A: TGLSLAttribute);
  var
    Offset: TGLSLAttribute.TLocationOffset;
    L: TGLint;
    Bit: QWord;
  begin
    if A.Location = GLAttribLocationNone then Exit;
    if not UseStackMeshAttributes then
    begin
      if Attribs = nil then Attribs := TGLSLAttributeList.Create;
      Attribs.Add(A);
      Exit;
    end;
    for Offset := Low(Offset) to High(Offset) do
      if A.LocationOffsetsToDisable[Offset] then
      begin
        L := A.Location + Offset;
        if (L >= 0) and (L < 64) then
        begin
          Bit := QWord(1) shl L;
          if EnabledMask and Bit = 0 then
          begin
            EnabledMask := EnabledMask or Bit;
            EnabledLocations[EnabledCount] := L;
            Inc(EnabledCount);
          end;
        end else
        begin
          { No attribute-count limit: uncommon large locations use the old list. }
          if Attribs = nil then Attribs := TGLSLAttributeList.Create;
          Attribs.Add(A);
          Break;
        end;
      end;
  end;

  procedure EnableVertexAttrib(GLSLProgram: TGLSLProgram);
  var
    I,P: Integer;Stride:Cardinal;Offset:PtrUInt;
    A: TGLSLAttribute;
  begin
    for I := 0 to Arrays.Attribs.Count - 1 do
    begin
      A := GLSLProgram.AttributeOptional(Arrays.Attribs[I].Name);
      if A.Location = -1 then
      begin
        { Do not make warnings about missing internal attributes
          (for the same reason as uniform values, see GLRendererShader). }
        { Depth-only programs intentionally omit colour/material attributes. }
        if (not Arrays.Attribs[I].Internal) and
           (not ((GLSLProgram is TX3DShaderProgram) and
             TX3DShaderProgram(GLSLProgram).ActiveUniformsOnly)) then
          GLSLProgram.WarnMissingAttribute(Arrays.Attribs[I].Name);
        Continue;
      end;
      Stride:=Arrays.AttributeSize;Offset:=Arrays.GLSLAttribute(Arrays.Attribs[I]);
      P:=-1;if ProfileData<>nil then P:=ProfileData.AttributeIndex(Arrays.Attribs[I].Name);
      if P>=0 then begin
        RenderContext.BindBuffer[btArray]:=ProfileStreams.Attribute;
        Stride:=ProfileData.AttributeStride;Offset:=ProfileData.Attributes[P].Offset;
      end else RenderContext.BindBuffer[btArray]:=Vbo[vtAttribute];
      case Arrays.Attribs[I].AType of
        atFloat  : A.EnableArraySingle (Vao, Stride, Offset);

        atVector2: A.EnableArrayVector2(Vao, Stride, Offset);
        atVector3: A.EnableArrayVector3(Vao, Stride, Offset);
        atVector4: A.EnableArrayVector4(Vao, Stride, Offset);

        atMatrix3: A.EnableArrayMatrix3(Vao, Stride, Offset);
        atMatrix4: A.EnableArrayMatrix4(Vao, Stride, Offset);

        {$ifndef COMPILER_CASE_ANALYSIS}
        else raise EInternalError.Create('Arrays.Attribs[I].AType?');
        {$endif}
      end;
      TrackAttribute(A);
    end;
  end;

  procedure DisableArrays;
  var
    I: Integer;
  begin
    if CurrentMeshShader = nil then
    begin
      {$ifndef OpenGLES}
      { disable fixed-function parameters }
      glDisableClientState(GL_VERTEX_ARRAY);
      glDisableClientState(GL_NORMAL_ARRAY);

      if RenderOptions.Mode = rmFull then
        glDisableClientState(GL_COLOR_ARRAY);

      { Note: For simplicity, we no longer support fog coordinate in fixed-function.
        We avoid extra alternative code path for GL_EXT_fog_coord or GL_version_1_4 that made it core.
      if Arrays.HasFogCoord and GLFeatures.EXT_fog_coord then
        glDisableClientState(GL_FOG_COORDINATE_ARRAY_EXT);
      }

      if GLFeatures.UseMultiTexturing then
      begin
        for I := 0 to Arrays.TexCoords.Count - 1 do
          if (Arrays.TexCoords[I] <> nil) and
             (Arrays.TexCoords[I].Generation = tgExplicit) then
          begin
            glClientActiveTexture(GL_TEXTURE0 + I);
            glDisableClientState(GL_TEXTURE_COORD_ARRAY);
          end;
      end else
      if (Arrays.TexCoords.Count <> 0) and
         (Arrays.TexCoords[0] <> nil) and
         (Arrays.TexCoords[0].Generation = tgExplicit) then
      begin
        glDisableClientState(GL_TEXTURE_COORD_ARRAY);
      end;
      {$endif}
    end;

    if GLFeatures.Shaders then
      for I := 0 to EnabledCount - 1 do
        glDisableVertexAttribArray(EnabledLocations[I]);
    if Attribs <> nil then
    begin
      for I := 0 to Attribs.Count - 1 do
        Attribs[I].DisableArray;
      FreeAndNil(Attribs);
    end;
  end;

  { Call one of MaterialXxx, to pass shader uniforms suitable
    for the current lighting model. }
  procedure FinalizeLightingModel;

    { Pass shader uniforms for Phong calculation. }
    procedure MaterialPhong(const M: TPhongMaterialInfo);
    begin
      Assert(Shader.LightingModel = lmPhong); // should be set by InitializeLightingModel

      CurrentMeshShader.UniformCastle_MaterialDiffuseAlpha.SetValue(Vector4(M.DiffuseColor, M.Opacity));
      CurrentMeshShader.UniformCastle_MaterialShininess.SetValue(M.ShininessExp);
      CurrentMeshShader.UniformCastle_MaterialAmbient.SetValue(M.AmbientColor);
      CurrentMeshShader.UniformCastle_MaterialSpecular.SetValue(M.SpecularColor);
      CurrentMeshShader.UniformCastle_MaterialEmissive.SetValue(M.EmissiveColor);
      CurrentMeshShader.UniformCastle_GlobalAmbient.SetValue(RenderContext.GlobalAmbient);

      { castle_UnlitColor is used when we calculated Lighting = false
        (in castlerenderer_materials.inc) and material is TPhongMaterialInfo.
        This means that TPhongMaterialInfo has PureEmissive.
        (Note: the case when Lighting = false because of
        RenderOptions.Lighting = false was covered earlier,
        instead of calling MaterialPhongInitialize). }
      CurrentMeshShader.UniformCastle_UnlitColor.SetValue(Vector4(M.EmissiveColor, M.Opacity));
    end;

    { Pass shader uniforms for Physical (PBR) lighting calculation. }
    procedure MaterialPhysical(const M: TPhysicalMaterialInfo);
    var N:TPhysicalMaterialNode;
    begin
      Assert(Shader.LightingModel = lmPhysical); // should be set by InitializeLightingModel
      if (Renderer.InstanceValues<>nil) and (M.Node is TPhysicalMaterialNode) then begin
        N:=TPhysicalMaterialNode(M.Node);
        CurrentMeshShader.UniformCastle_MaterialBaseAlpha.SetValue(Vector4(
          TSFColor(ResolveInstanceValue(Renderer.InstanceValues,N.FdBaseColor)).Value,M.Opacity));
        CurrentMeshShader.UniformCastle_MaterialEmissive.SetValue(
          TSFColor(ResolveInstanceValue(Renderer.InstanceValues,N.FdEmissiveColor)).Value);
        CurrentMeshShader.UniformCastle_MaterialMetallic.SetValue(
          TSFFloat(ResolveInstanceValue(Renderer.InstanceValues,N.FdMetallic)).Value);
        CurrentMeshShader.UniformCastle_MaterialRoughness.SetValue(
          TSFFloat(ResolveInstanceValue(Renderer.InstanceValues,N.FdRoughness)).Value);
      end else begin
      CurrentMeshShader.UniformCastle_MaterialBaseAlpha.SetValue(Vector4(M.BaseColor, M.Opacity));
      CurrentMeshShader.UniformCastle_MaterialEmissive.SetValue(M.EmissiveColor);
      CurrentMeshShader.UniformCastle_MaterialMetallic.SetValue(M.Metallic);
      CurrentMeshShader.UniformCastle_MaterialRoughness.SetValue(M.Roughness);
      end;
    end;

    { Pass shader uniforms for unlit lighting calculation. }
    procedure MaterialUnlit(const M: TUnlitMaterialInfo);
    begin
      Assert(Shader.LightingModel = lmUnlit); // should be set by InitializeLightingModel
      if (Renderer.InstanceValues<>nil)and(M.Node is TUnlitMaterialNode)then
        CurrentMeshShader.UniformCastle_MaterialEmissiveAlpha.SetValue(Vector4(
          TSFColor(ResolveInstanceValue(Renderer.InstanceValues,
            TUnlitMaterialNode(M.Node).FdEmissiveColor)).Value,M.Opacity))
      else CurrentMeshShader.UniformCastle_MaterialEmissiveAlpha.SetValue(Vector4(M.EmissiveColor, M.Opacity));
    end;

    { Pass shader uniforms for unlit (with explicit color) lighting calculation. }
    procedure MaterialUnlitExplicit(const Color: TCastleColor);
    begin
      Assert(Shader.LightingModel = lmUnlit); // should be set by InitializeLightingModel
      CurrentMeshShader.UniformCastle_MaterialEmissiveAlpha.SetValue(Color);
    end;

    function InstanceMainColor(const M:TMaterialInfo):TVector3;
    begin
      Result:=M.MainColor;
      if Renderer.InstanceValues=nil then Exit;
      if M.Node is TPhysicalMaterialNode then
        Result:=TSFColor(ResolveInstanceValue(Renderer.InstanceValues,
          TPhysicalMaterialNode(M.Node).FdBaseColor)).Value
      else if M.Node is TUnlitMaterialNode then
        Result:=TSFColor(ResolveInstanceValue(Renderer.InstanceValues,
          TUnlitMaterialNode(M.Node).FdEmissiveColor)).Value;
    end;

  begin
    if CustomShaders <> nil then
      // right now CustomShaders <> nil means "rendering to shadow map", so no need for any colors
      MaterialUnlitExplicit(White)
    else
    if RenderOptions.Mode = rmSolidColor then
      { In case of rmSolidColor, force using unlit with RenderOptions.SolidColor.
        Note that castlerenderer_materials.inc made sure that Lightning = false
        in case of rmSolidColor, so we know it is rendered with LIT undefined. }
      MaterialUnlitExplicit(Vector4(RenderOptions.SolidColor, 1))
    else
    if (not RenderOptions.Lighting) and (Shader.Material <> nil) then
      { In case we have a material, but user requested RenderOptions.Lighting = false,
        use MainColor. Otherwise we would e.g. use EmissiveColor in case of Phong,
        which would usually be black.
        RenderOptions.Lighting = false is a debug rendering anyway, not covered
        by X3D spec equations. }
      MaterialUnlitExplicit(Vector4(InstanceMainColor(Shader.Material), Shader.Material.Opacity))
    else
    if Arrays.ForceUnlit then
      MaterialUnlitExplicit(Arrays.ForcedUnlitColor)
    else
    if Shader.Material is TPhongMaterialInfo then
      MaterialPhong(TPhongMaterialInfo(Shader.Material))
    else
    if Shader.Material is TPhysicalMaterialInfo then
      MaterialPhysical(TPhysicalMaterialInfo(Shader.Material))
    else
    if Shader.Material is TUnlitMaterialInfo then
      MaterialUnlit(TUnlitMaterialInfo(Shader.Material))
    else
      { Unlit white is used when material = nil. }
      MaterialUnlitExplicit(White);
  end;

  procedure BindSourceCoordinates;
  var
    AliasAttrib: TGLSLAttribute;
  begin
    CurrentMeshShader.AttributeCastle_Vertex.EnableArrayVector3(Vao, Arrays.CoordinateSize, PtrUInt(Arrays.Position));

    if Shader.NeedsNormals then
    begin
      CurrentMeshShader.AttributeCastle_Normal.EnableArrayVector3(Vao, Arrays.CoordinateSize, PtrUInt(Arrays.Normal));
    end;

    { An unlit effect may still consume object-space normals. The source
      coordinate VBO is already bound here. Ignore depth-only passes that
      optimized this input away. Opt in on static geometry only. }
    if Arrays.NormalAttributeAlias <> '' then
    begin
      AliasAttrib := CurrentMeshShader.AttributeOptional(Arrays.NormalAttributeAlias);
      if AliasAttrib.Location <> -1 then
      begin
        AliasAttrib.EnableArrayVector3(Vao, Arrays.CoordinateSize, PtrUInt(Arrays.Normal));
        TrackAttribute(AliasAttrib);
      end;
    end;

    if Arrays.HasTangent then
    begin
      CurrentMeshShader.AttributeCastle_Tangent.EnableArrayVector4(Vao, Arrays.CoordinateSize, PtrUInt(Arrays.Tangent));
    end;
  end;

  procedure PrepareCachedPose;
  {$ifndef OpenGLES}
  var
    C: TShapePoseCache;
    P: TX3DShaderProgram;
    Frame: QWord;
    Decision: TPoseCacheDecision;
    WriteIndex: Integer;
  {$endif}
  begin
    {$ifndef OpenGLES}
    if not (CurrentMeshShader is TX3DShaderProgram) then Exit;
    P := TX3DShaderProgram(CurrentMeshShader);
    if Renderer.InstanceBatch<>nil then begin
      TInstanceDrawBatch(Renderer.InstanceBatch).PrepareDeformation(P);
      Exit;
    end;
    Decision := CachedPoseDecision(P);
    { Re-evaluate immediately before use. If an intervening resource operation
      invalidated reuse, restore all omitted inputs before TF/direct rendering.
      Do not retain cache/program pointers across the uniform preparation. }
    if DeformationUniformsSkipped and not Decision.SkipDeformationUniforms then
    begin
      P.InstanceValues := Renderer.InstanceValues;
      try
        Shader.SetDynamicUniforms(P, False, CameraDepthProgram);
        BoundTextureUnits := UniformTextureBase;
        P.SetupUniforms(BoundTextureUnits);
      finally
        P.InstanceValues := nil;
      end;
      { The initial attribute layout omitted these only for a ready pose.
        Rebind the original VBO if shader setup invalidated that decision. }
      RenderContext.BindBuffer[btArray]:=Vbo[vtCoordinate];
      BindSourceCoordinates;
      DeformationUniformsSkipped := False;
    end;
    if (not Decision.Enabled or (Shape.Cache=nil)) and P.CachedDeformation then
      P.SetUniform('castle_DeformationMode',0);
    if Shape.Cache=nil then Exit;
    C:=Shape.Cache.PoseCache(Renderer.InstanceValues);
    { This draw selected the ordinary layout for this instance. Its current
      output supersedes any range published by an earlier instanced draw. }
    if C.SharedLease<>nil then C.SharedLease:=nil;
    Frame := Decision.Frame;
    if not Decision.Enabled then
    begin
      if C.PoseSize <> 0 then C.ClearPose;
      Exit;
    end;

    { Leaving the frustum invalidates the current pose, not its storage.
      Preserve both VBOs across missed frames and refresh before reusing them.
      Revision-driven meshes also refresh once on return: an offscreen pose
      must not be displayed for one frame even when delayed capture is enabled. }
    if Decision.Allocate then
    begin
      C.ClearPose;
      C.PoseSize := Arrays.Count * PoseStride;
      if LogShaders then
        WritelnLog('GPU pose', 'Allocate "%s": %d vertices, %d indices, %d bytes in two buffers',
          [Shape.NiceName, Arrays.Count, Arrays.IndexesCount, C.PoseSize * 2]);
      glGenBuffers(2, @C.PoseVbo[0]);
      for WriteIndex := 0 to 1 do
      begin
        RenderContext.BindBuffer[btArray] := C.PoseVbo[WriteIndex];
        glBufferData(GL_ARRAY_BUFFER, C.PoseSize, nil, GL_STREAM_COPY);
      end;
    end;

    AdvancePoseFrame(C, Frame);
    if CameraDepthProgram then
    begin
      if Decision.Capture then Inc(Renderer.CameraDepthCapture)
      else Inc(Renderer.CameraDepthReplay);
    end;
    if Decision.Capture then
    begin
      C.PoseRevision := Decision.Revision;
      WriteIndex := 1 - C.PoseRead;
      P.SetUniform('castle_DeformationMode', 1);
      glBindBufferBase(GL_TRANSFORM_FEEDBACK_BUFFER, 0, C.PoseVbo[WriteIndex]);
      glEnable(GL_RASTERIZER_DISCARD);
      try
        glBeginTransformFeedback(GL_POINTS);
        glDrawArrays(GL_POINTS, 0, Arrays.Count);
        glEndTransformFeedback;
      finally
        glDisable(GL_RASTERIZER_DISCARD);
        glBindBufferBase(GL_TRANSFORM_FEEDBACK_BUFFER, 0, 0);
      end;
      Inc(CachedMeshCaptures);
      if C.PoseValid and UseDelayedRiderMeshes and not Decision.ReturningAfterGap then
        { Same-context GPU commands order feedback writes before vertex
          fetch. Do not poll a fence here: it would skip pose updates when
          the CPU submits frames ahead of the GPU. }
        C.PosePending := true
      else
      begin
        { First pose/current-frame mode: commands in this GL context are
          ordered, so vertex fetch sees the completed feedback writes. }
        C.PoseRead := WriteIndex;
        C.PoseValid := true;
        C.PosePending := false;
      end;
    end;

    RenderContext.BindBuffer[btArray] := C.PoseVbo[C.PoseRead];
    P.AttributeCastle_Vertex.EnableArrayVector3(Vao, PoseStride, 0);
    P.AttributeCastle_Normal.EnableArrayVector3(Vao, PoseStride, 3 * SizeOf(Single));
    if Arrays.HasTangent then
      P.AttributeCastle_Tangent.EnableArrayVector4(Vao, PoseStride, 6 * SizeOf(Single));
    P.SetUniform('castle_DeformationMode', 2);
    Inc(CachedMeshDraws);
    {$endif}
  end;

  function WarmLayoutKey: string;
  var UnitIndex, AttrIndex: Integer; PreviousUnit: GLint;
    procedure TextureKind(const Binding, Target: TGLenum);
    var Name, Format: GLint;
    begin
      glGetIntegerv(Binding,@Name);
      Format:=0;
      if Name<>0 then begin
        {$ifndef OpenGLES}
        glGetTexLevelParameteriv(Target,0,GL_TEXTURE_INTERNAL_FORMAT,@Format);
        {$else}
        {$ifdef ANDROID}
        { Object names change with the upload order. Only level formats
          are stable across different material instances and GL contexts. }
        if GLVersion.AtLeast(3,1) and Assigned(glGetTexLevelParameteriv) then
          glGetTexLevelParameteriv(Target,0,GL_TEXTURE_INTERNAL_FORMAT,@Format);
        if Format=0 then begin
          { Never let an unavailable format masquerade as an unbound
            texture or a reusable draw from another context. }
          if ResourceWarmupCapture<>nil then ResourceWarmupCapture.Add('!');
          Result:=Result+',object-'+IntToStr(Name);
          Exit;
        end;
        {$else}
        { GLES 2 has no level-format query. Be conservative there: the same
          texture object is reusable; distinct objects may warm separately. }
        Format:=Name;
        {$endif}
        {$endif}
      end;
      Result:=Result+','+IntToStr(Format);
    end;
  begin
    Result:=IntToStr(Arrays.CoordinateSize)+':'+IntToStr(Arrays.AttributeSize)+
      ':'+IntToStr(Ord(Arrays.Primitive))+':'+IntToStr(Ord(Arrays.HasTangent))+
      ':'+IntToStr(Ord(Arrays.ColorType))+':'+IntToStr(Ord(Arrays.ColorMode))+
      ':'+IntToStr(Ord(Arrays.HasFogCoord))+':'+IntToStr(Ord(Arrays.FogDirectValues))+
      ':'+IntToStr(Ord(Arrays.HasSkinWeights0))+':'+IntToStr(Ord(Arrays.HasSkinJoints0));
    for AttrIndex:=0 to Arrays.Attribs.Count-1 do
      with Arrays.Attribs[AttrIndex] do
        Result:=Result+'|a'+IntToStr(Length(Name))+':'+Name+':'+IntToStr(Ord(AType))+':'+IntToStr(Offset);
    for AttrIndex:=0 to Arrays.TexCoords.Count-1 do begin
      Result:=Result+'|t'+IntToStr(AttrIndex);
      if Arrays.TexCoords[AttrIndex]=nil then Result:=Result+'-'
      else with Arrays.TexCoords[AttrIndex] do begin
        Result:=Result+':'+IntToStr(Ord(Generation));
        if Generation=tgExplicit then Result:=Result+':'+IntToStr(Dimensions)+':'+IntToStr(Offset);
      end;
    end;
    {$ifdef CASTLE_WEBGL}
    { WebGL texture bindings are objects, not integer GL names. The native
      getIntegerv path cannot identify them. Keep warmup conservative per
      geometry until the renderer exposes portable bound-format metadata. }
    Result:=Result+'|web-shape:'+IntToStr(PtrUInt(Geometry));
    {$else}
    { Queries exist ONLY in the loading scope, after all material/effect
      textures are bound. Include actual formats (including driver fallback),
      never assume an RGBA image was uploaded as an RGBA float texture. }
    glGetIntegerv(GL_ACTIVE_TEXTURE,@PreviousUnit);
    try
      for UnitIndex:=0 to Integer(BoundTextureUnits)-1 do begin
        TRenderer.ActiveTexture(UnitIndex);
        Result:=Result+'|tex'+IntToStr(UnitIndex);
        TextureKind(GL_TEXTURE_BINDING_2D,GL_TEXTURE_2D);
        if (CurrentMeshShader=nil) or CurrentMeshShader.WarmupUsesCubeSampler then
          TextureKind(GL_TEXTURE_BINDING_CUBE_MAP,GL_TEXTURE_CUBE_MAP_POSITIVE_X)
        else Result:=Result+',0';
        {$ifndef OpenGLES}
        TextureKind(GL_TEXTURE_BINDING_3D,GL_TEXTURE_3D);
        {$endif}
      end;
    finally TRenderer.ActiveTexture(PreviousUnit-GL_TEXTURE0) end;
    {$endif}
  end;

  procedure DrawElements(const Mode: TGLenum;const Count:Integer;const Indices:Pointer);
  begin
    {$ifndef OpenGLES}
    if Renderer.InstanceBatch<>nil then
      glDrawElementsInstanced(Mode,Count,GLIndexConst,Indices,TInstanceDrawBatch(Renderer.InstanceBatch).Count)
    else
    {$endif}
      glDrawElements(Mode,Count,GLIndexConst,Indices);
  end;
  procedure DrawArrays(const Mode:TGLenum;const First,Count:Integer);
  begin
    {$ifndef OpenGLES}
    if Renderer.InstanceBatch<>nil then
      glDrawArraysInstanced(Mode,First,Count,TInstanceDrawBatch(Renderer.InstanceBatch).Count)
    else
    {$endif}
      glDrawArrays(Mode,First,Count);
  end;
const
  ToMode: array [TGeometryPrimitive] of TGLenum = (
    GL_TRIANGLES,
    GL_TRIANGLE_FAN,
    GL_TRIANGLE_STRIP,
    GL_LINE_STRIP,
    GL_LINE_LOOP,
    GL_LINES,
    GL_POINTS
  );
  WarmMinimum: array [TGeometryPrimitive] of Cardinal = (3, 3, 3, 2, 2, 2, 1);
  WarmElementLimit = 24;
var
  I: Integer;
  First, WarmCount: Cardinal;
  Mode: TGLenum;
  TexCoordAttrib: TGLSLAttribute;
  ProfileStarted: TTimerResult;
  RangeCulling: TStaticMeshIndexRanges;
  Spatial: TSpatialMeshIndexStream;
  SpatialDraw:Boolean;
  {$ifndef OpenGLES}OldIndirect:GLint;{$endif}
  DrawRange: TMeshIndexRange;
  RangeFrustum: TFrustum;
  MeshDrawCalls: Cardinal;
  MultiRangeDraw: Boolean;
  WarmProgram: TShaderProgramCache;
  WarmKeys: TStringList;
  WarmKey,ProgramKey: String;
  {$ifdef REZVIVO_STARTUP_TIMING}
  TimingStart: QWord;
  {$endif}
begin
  Attribs := nil;
  EnabledCount := 0;
  EnabledMask := 0;
  DeformationUniformsSkipped := False;

  if ProfileSharedEffects then ProfileStarted := Timer;
  try
    WarmupLinkPending := false;
    RenderCoordinateBegin;
    if WarmupLinkPending then Exit;
  if ProfileSharedEffects then begin
    MeshBeginSeconds := MeshBeginSeconds + TimerSeconds(Timer, ProfileStarted);
    ProfileStarted := Timer;
  end;
    if not PrepareRenderShape then
    begin
      WarmKeys:=nil;WarmKey:='';
      if ResourceWarmupActive then begin
        if (Arrays.Count=0) or (Arrays.HasIndexes and (Arrays.IndexesCount=0)) then Exit;
        WarmProgram:=Shape.ProgramCache[Renderer.FPass];
        if (WarmProgram<>nil) and (WarmProgram.ShaderProgram=CurrentMeshShader) then begin
          if WarmProgram.WarmLayouts=nil then WarmProgram.WarmLayouts:=NewResourceWarmupKeys;
          WarmKeys:=WarmProgram.WarmLayouts;
        end;
        WarmKey:=WarmLayoutKey;
        ProgramKey:='';
        if WarmKeys<>nil then ProgramKey:=WarmProgram.WarmupKeyPrefix
        {$if not defined(OpenGLES) or defined(ANDROID)}
        else if (CustomShaders<>nil)and(CurrentMeshShader=CustomShaders.Shader[Shader.AlphaTest])then begin
          { The shadow override owns both the executable and its drawn layouts.
            Reusing its depth layouts avoids one dummy draw per character. }
          WarmKeys:=CustomShaders.WarmKeys[Shader.AlphaTest];
          ProgramKey:=CustomShaders.SourceKey[Shader.AlphaTest];
        end{$endif};
        if ResourceWarmupCapture<>nil then begin
          if (ProgramKey='') and (CurrentMeshShader<>nil) then
            ProgramKey:='!unsupported-'+CurrentMeshShader.ClassName+'|';
          CaptureWarmupVariant(ProgramKey,WarmKey);
        end;
        if WarmKeys=nil then
          { Custom/fixed-function fallback is scoped to this loading model.
            It never shares a stale/recycled program address across models. }
          WarmKey:=IntToStr(PtrUInt(CurrentMeshShader))+'|'+WarmKey;
        if not ResourceWarmupAllows(WarmKeys,WarmKey) then Exit;
      end;
      {$ifndef OpenGLES}
      if ReadyDepthVbo <> GLObjectNone then
      begin
        CurrentMeshShader.UniformCastle_ModelViewMatrix.SetValue(ShapeModelView);
        CurrentMeshShader.UniformCastle_ProjectionMatrix.SetValue(RenderContext.ProjectionMatrix);
        RenderContext.BindBuffer[btArray] := ReadyDepthVbo;
        CurrentMeshShader.AttributeCastle_Vertex.EnableArrayVector3(Vao, PoseStride, 0);
        TrackAttribute(CurrentMeshShader.AttributeCastle_Vertex);
      end else
      {$endif}
      begin
        { Initialize vertex arrays that we will use with indexed nodes. }
        if Vbo[vtCoordinate] <> GLObjectNone then
          RenderContext.BindBuffer[btArray] := Vbo[vtCoordinate];

        {$ifdef OpenGLES}
        Assert(CurrentMeshShader <> nil, 'OpenGL ES 2.0 rendering must go through shaders');
        {$else}
        if not GLFeatures.EnableFixedFunction then
          Assert(CurrentMeshShader <> nil, 'All rendering must go through shaders when GLFeatures.EnableFixedFunction = false');
        {$endif}

        if CurrentMeshShader <> nil then
        begin
          CurrentMeshShader.UniformCastle_ModelViewMatrix.SetValue(ShapeModelView);
          { Effects that need stable world positions must not reconstruct them
            from a rounded, camera-rotated eye position. No work for shaders
            that do not use this optional uniform. }
          if CurrentMeshShader.UniformCastle_ModelMatrix.Location <> GLUniformLocationNone then
            CurrentMeshShader.UniformCastle_ModelMatrix.SetValue(
              Shader.SceneTransform * ResolveInstanceTransform(Renderer.InstanceValues,Shape,Shape.State.Transformation.Transform));
          if (CurrentMeshShader.UniformCastle_ScreenEmission.Location <> GLUniformLocationNone) and
             (CurrentMeshShader.ScreenEmissionEnabled <> RenderContext.WriteScreenEmission) then
          begin
            CurrentMeshShader.ScreenEmissionEnabled := RenderContext.WriteScreenEmission;
            CurrentMeshShader.UniformCastle_ScreenEmission.SetValue(CurrentMeshShader.ScreenEmissionEnabled);
          end;
          CurrentMeshShader.UniformCastle_ProjectionMatrix.SetValue(RenderContext.ProjectionMatrix);
          if Shader.NeedsNormals then
            CurrentMeshShader.SetNormalMatrix(ShapeModelView);

          if not CameraDepthProgram then FinalizeLightingModel;

          if not DeformationUniformsSkipped then BindSourceCoordinates;
          TrackAttribute(CurrentMeshShader.AttributeCastle_Vertex);
          if Shader.NeedsNormals then TrackAttribute(CurrentMeshShader.AttributeCastle_Normal);
          if Arrays.HasTangent then TrackAttribute(CurrentMeshShader.AttributeCastle_Tangent);
        end else
        begin
          { set fixed-function parameters }
          {$ifndef OpenGLES}
          glEnableClientState(GL_VERTEX_ARRAY);
          glVertexPointer(3, GL_FLOAT, Arrays.CoordinateSize, Arrays.Position);

          if Shader.NeedsNormals then
          begin
            glEnableClientState(GL_NORMAL_ARRAY);
            glNormalPointer(GL_FLOAT, Arrays.CoordinateSize, Arrays.Normal);
          end;
          {$endif not OpenGLES}
        end;

        if Vbo[vtAttribute] <> GLObjectNone then
          RenderContext.BindBuffer[btArray] := Vbo[vtAttribute];

        if CurrentMeshShader <> nil then
        begin
          if PerVertexColor then
          begin
            Assert(Arrays.ColorType <> ctNone);
            case Arrays.ColorType of
              ctRgb     : CurrentMeshShader.AttributeCastle_ColorPerVertex.EnableArrayVector3(Vao, Arrays.AttributeSize, PtrUInt(Arrays.ColorRgb));
              ctRgbAlpha: CurrentMeshShader.AttributeCastle_ColorPerVertex.EnableArrayVector4(Vao, Arrays.AttributeSize, PtrUInt(Arrays.ColorRgbAlpha));
              else ;
            end;
            TrackAttribute(CurrentMeshShader.AttributeCastle_ColorPerVertex);
          end;

          if Arrays.HasFogCoord then
          begin
            CurrentMeshShader.AttributeCastle_FogCoord.EnableArraySingle(Vao, Arrays.AttributeSize, PtrUInt(Arrays.FogCoord));
            TrackAttribute(CurrentMeshShader.AttributeCastle_FogCoord);
          end;

          if Shader.NeedsSkinWeightsJoints then
          begin
            { We should only has Shader.NeedsSkinWeightsJoints if
              Shape.Geometry.SkinWeightsJoints returned true in
              TSkinnedRenderer.RenderCoordinateBegin. }
            Assert(Arrays.HasSkinWeights0);
            Assert(Arrays.HasSkinJoints0);
            CurrentMeshShader.AttributeCastle_SkinWeights0.EnableArrayVector4(Vao, Arrays.AttributeSize, PtrUInt(Arrays.SkinWeights0));
            CurrentMeshShader.AttributeCastle_SkinJoints0.EnableArrayVector4(Vao, Arrays.AttributeSize, PtrUInt(Arrays.SkinJoints0));
            TrackAttribute(CurrentMeshShader.AttributeCastle_SkinWeights0);
            TrackAttribute(CurrentMeshShader.AttributeCastle_SkinJoints0);
          end;

          for I := 0 to Arrays.TexCoords.Count - 1 do
            if (Arrays.TexCoords[I] <> nil) and
               (Arrays.TexCoords[I].Generation = tgExplicit) then
            begin
              TexCoordAttrib := CurrentMeshShader.TextureCoordinateAttribute(I);
              if TexCoordAttrib.Location = -1 then Continue;
              TexCoordAttrib.EnableArray(Vao, 0, Arrays.TexCoords[I].Dimensions, GL_FLOAT, GL_FALSE,
                Arrays.AttributeSize, PtrUInt(Arrays.TexCoord(I, 0)));
              TrackAttribute(TexCoordAttrib);
            end;
        end else
        begin
          { set fixed-function parameters }
          {$ifndef OpenGLES}
          if PerVertexColor then
          begin
            Assert(Arrays.ColorType <> ctNone);
            glEnableClientState(GL_COLOR_ARRAY);
            case Arrays.ColorType of
              ctRgb     : glColorPointer(3, GL_FLOAT, Arrays.AttributeSize, Arrays.ColorRgb);
              ctRgbAlpha: glColorPointer(4, GL_FLOAT, Arrays.AttributeSize, Arrays.ColorRgbAlpha);
              else ;
            end;
          end else
          if (RenderOptions.Mode = rmFull) and Arrays.ForceUnlit then
            glColorv(Arrays.ForcedUnlitColor);

          { Note: For simplicity, we no longer support fog coordinate in fixed-function.
            We avoid extra alternative code path for GL_EXT_fog_coord or GL_version_1_4 that made it core.
          if Arrays.HasFogCoord and GLFeatures.EXT_fog_coord then
          begin
            glEnableClientState(GL_FOG_COORDINATE_ARRAY_EXT);
            glFogCoordPointerEXT(GL_FLOAT, Arrays.AttributeSize, Arrays.FogCoord);
          end;
          }

          if GLFeatures.UseMultiTexturing then
          begin
            for I := 0 to Arrays.TexCoords.Count - 1 do
              if (Arrays.TexCoords[I] <> nil) and
                 (Arrays.TexCoords[I].Generation = tgExplicit) then
              begin
                glClientActiveTexture(GL_TEXTURE0 + I);
                glEnableClientState(GL_TEXTURE_COORD_ARRAY);
                glTexCoordPointer(Arrays.TexCoords[I].Dimensions, GL_FLOAT,
                  Arrays.AttributeSize, Arrays.TexCoord(I, 0));
              end;
          end else
          if (Arrays.TexCoords.Count <> 0) and
             (Arrays.TexCoords[0] <> nil) and
             (Arrays.TexCoords[0].Generation = tgExplicit) then
          begin
            glEnableClientState(GL_TEXTURE_COORD_ARRAY);
            glTexCoordPointer(Arrays.TexCoords[0].Dimensions, GL_FLOAT,
              Arrays.AttributeSize, Arrays.TexCoord(0, 0));
          end;
          {$endif not OpenGLES}
        end;

        { We know now that CurrentMeshShader is the program set by
          TShaderCoordinateRenderer.RenderCoordinateBegin }
        if (Arrays.Attribs.Count <> 0) and (CurrentMeshShader <> nil) then
          EnableVertexAttrib(CurrentMeshShader);
      end;

      {$ifdef REZVIVO_STARTUP_TIMING}
      TimingStart := GetTickCount64;
      {$endif}
      if ProfileSharedEffects then begin
        MeshAttributesSeconds := MeshAttributesSeconds + TimerSeconds(Timer, ProfileStarted);
        ProfileStarted := Timer;
      end;
      if ReadyDepthVbo = GLObjectNone then PrepareCachedPose;
      if ProfileSharedEffects then begin
        MeshPoseSeconds := MeshPoseSeconds + TimerSeconds(Timer, ProfileStarted);
        ProfileStarted := Timer;
      end;
      {$ifdef REZVIVO_STARTUP_TIMING}
      if GetTickCount64 - TimingStart >= 100 then
        WritelnLog('StartupTiming', 'capture ms=%d name=%s',
          [GetTickCount64 - TimingStart, CurrentMeshShader.Name]);
      TimingStart := GetTickCount64;
      {$endif}

      Mode := ToMode[Arrays.Primitive];
      First := 0;
      MeshDrawCalls := 0;
      if Arrays.HasIndexes and (Vbo[vtIndex] <> GLObjectNone) then
      begin
        RenderContext.CurrentVao := Vao;
        RenderContext.BindBuffer[btElementArray] := Vbo[vtIndex];
      end;

      if ResourceWarmupActive and (Renderer.InstanceBatch = nil) then
      begin
        { A resource pass prepares the complete buffers, textures, shader and
          vertex layout above, but need not shade the entire tile. Exercise
          a small real segment with the same topology and index type.
          Full pose capture above is retained. Never truncate an instance
          batch: fused deformation publishes its complete vertex stream. }
        if Arrays.HasIndexes then WarmCount := Arrays.IndexesCount
        else WarmCount := Arrays.Count;
        if Arrays.Counts <> nil then
        begin
          WarmCount := 0;
          for I := 0 to Arrays.Counts.Count - 1 do
          begin
            if Arrays.Counts[I] >= WarmMinimum[Arrays.Primitive] then
            begin
              WarmCount := Arrays.Counts[I];
              Break;
            end;
            First := First + Arrays.Counts[I];
          end;
        end;
        if WarmCount > WarmElementLimit then WarmCount := WarmElementLimit;
        if Arrays.Primitive = gpTriangles then WarmCount := (WarmCount div 3) * 3
        else if Arrays.Primitive = gpLines then WarmCount := (WarmCount div 2) * 2;
        if WarmCount >= WarmMinimum[Arrays.Primitive] then
        begin
          if Arrays.HasIndexes then
            DrawElements(Mode, WarmCount, Pointer(Arrays.IndexesPtr(First)))
          else
            DrawArrays(Mode, First, WarmCount);
          MeshDrawCalls := 1;
        end;
      end else
      if Arrays.HasIndexes then
      begin

        if Arrays.Counts = nil then
        begin
          RangeCulling := Shape.Cache.IndexRangeCulling;
          MultiRangeDraw := False;
          {$ifndef OpenGLES}
          MultiRangeDraw := (Renderer.InstanceBatch=nil) and (Vbo[vtIndex] <> GLObjectNone) and
            Assigned(glMultiDrawElements);
          {$endif}
          SpatialDraw:=False;
          {$ifndef OpenGLES}
          if MultiRangeDraw and (Arrays.Primitive=gpTriangles) and Shape.Cache.PrepareSpatial then begin
            Spatial:=Shape.Cache.SpatialStream;
            if Spatial.IndexCount=Arrays.IndexesCount then begin
              RangeFrustum.Init(RenderContext.ProjectionMatrix,ShapeModelView);
              SpatialDraw:=Spatial.Select(RangeFrustum,128);
            end;
          end;
          if SpatialDraw then begin
            RenderContext.BindBuffer[btElementArray]:=Shape.Cache.SpatialVbo;
            try
              if Spatial.RangeCount>0 then begin
                if UseSpatialIndirect and Assigned(glMultiDrawElementsIndirect) and
                   (GLVersion.AtLeast(4, 3) or GL_ARB_multi_draw_indirect) then begin
                  glGetIntegerv(GL_DRAW_INDIRECT_BUFFER_BINDING,@OldIndirect);
                  try
                    if Shape.Cache.SpatialIndirectVbo=0 then glGenBuffers(1,@Shape.Cache.SpatialIndirectVbo);
                    glBindBuffer(GL_DRAW_INDIRECT_BUFFER,Shape.Cache.SpatialIndirectVbo);
                    { Orphan before writing: previous queued passes retain their
                      immutable command store; no fence wait or CPU readback. }
                    glBufferData(GL_DRAW_INDIRECT_BUFFER,Spatial.RangeCount*SizeOf(TSpatialDrawCommand),
                      Spatial.DrawCommands,GL_STREAM_DRAW);
                    glMultiDrawElementsIndirect(Mode,GLIndexConst,nil,Spatial.RangeCount,SizeOf(TSpatialDrawCommand));
                  finally glBindBuffer(GL_DRAW_INDIRECT_BUFFER,OldIndirect) end;
                end else
                  glMultiDrawElements(Mode,PGLsizei(Spatial.DrawCounts),GLIndexConst,Spatial.DrawOffsets,Spatial.RangeCount);
                MeshDrawCalls:=1;
              end;
              Inc(SpatialPasses);Inc(SpatialDraws,MeshDrawCalls);
              Inc(SpatialCandidateIndices,Arrays.IndexesCount);Inc(SpatialSubmittedIndices,Spatial.SelectedIndexCount);
            finally RenderContext.BindBuffer[btElementArray]:=Vbo[vtIndex] end;
          end else
          {$endif}
          if UseStaticIndexRangeCulling and MultiRangeDraw and
             (RangeCulling <> nil) and
             (Arrays.Primitive = gpTriangles) and
             (RangeCulling.IndexCount = Arrays.IndexesCount) then
          begin
            { The active projection contains each world-cache layer's near
              and far planes. Never reuse the main camera's frustum here:
              reflections, shadow maps and editor views have their own. }
            RangeCulling.SelectView(RenderContext.ProjectionMatrix, ShapeModelView, StaticIndexCullMergeGapTriangles,
              StaticIndexCullMultiDrawMaxRanges);
            {$ifndef OpenGLES}
            if MultiRangeDraw and (RangeCulling.RangeCount > 1) then
            begin
              glMultiDrawElements(Mode, PGLsizei(RangeCulling.DrawCounts),
                GLIndexConst, RangeCulling.DrawOffsets, RangeCulling.RangeCount);
              MeshDrawCalls := 1;
            end else
            {$endif}
            begin
              for I := 0 to RangeCulling.RangeCount - 1 do
              begin
                DrawRange := RangeCulling.Ranges[I];
                glDrawElements(Mode, DrawRange.Count, GLIndexConst,
                  Pointer(Arrays.IndexesPtr(DrawRange.First)));
              end;
              MeshDrawCalls := RangeCulling.RangeCount;
            end;
            Inc(StaticIndexCullPasses);
            Inc(StaticIndexCullCandidateIndices, Arrays.IndexesCount);
            Inc(StaticIndexCullSubmittedIndices, RangeCulling.SelectedIndexCount);
            Inc(StaticIndexCullDrawCalls, MeshDrawCalls);
            Inc(StaticIndexCullTestedNodes, RangeCulling.TestedNodes);
          end else
          begin
            DrawElements(Mode, Arrays.IndexesCount, Pointer(Arrays.IndexesPtr(First)));
            MeshDrawCalls := 1;
          end;
        end
        else
        begin
          for I := 0 to Arrays.Counts.Count - 1 do
          begin
            DrawElements(Mode, Arrays.Counts[I], Pointer(Arrays.IndexesPtr(First)));
            First := First + Arrays.Counts[I];
          end;
          MeshDrawCalls := Arrays.Counts.Count;
        end;
      end else
      begin
        if Arrays.Counts = nil then
        begin
          DrawArrays(Mode, First, Arrays.Count);
          MeshDrawCalls := 1;
        end
        else
        begin
          for I := 0 to Arrays.Counts.Count - 1 do
          begin
            DrawArrays(Mode, First, Arrays.Counts[I]);
            First := First + Arrays.Counts[I];
          end;
          MeshDrawCalls := Arrays.Counts.Count;
        end;
      end;

      if Renderer.InstanceBatch<>nil then
        TInstanceDrawBatch(Renderer.InstanceBatch).CompleteDeformation(MeshDrawCalls>0);

      {$ifdef REZVIVO_STARTUP_TIMING}
      if (GetTickCount64 - TimingStart >= 100) and (CurrentMeshShader <> nil) then
        WritelnLog('StartupTiming', 'draw ms=%d name=%s',
          [GetTickCount64 - TimingStart, CurrentMeshShader.Name]);
      {$endif}
      if ProfileSharedEffects then begin
        MeshDrawSeconds := MeshDrawSeconds + TimerSeconds(Timer, ProfileStarted);
        ProfileStarted := Timer;
      end;
      { update Renderer.Statistics.DrawCalls }
      Inc(Renderer.Statistics^.DrawCalls, MeshDrawCalls);
      if Renderer.InstanceBatch<>nil then begin
        Inc(CharacterInstanceDraws,MeshDrawCalls);
        if MeshDrawCalls>0 then TInstanceDrawBatch(Renderer.InstanceBatch).Submitted:=True;
        Inc(CharacterInstancedShapes,TInstanceDrawBatch(Renderer.InstanceBatch).Count);
      end;
      if ResourceWarmupActive and (MeshDrawCalls>0) then
        ResourceWarmupDrawn(WarmKeys,WarmKey);

      { We disable arrays explicitly. We could alternatively try
        glPushClientAttrib(GL_CLIENT_VERTEX_ARRAY_BIT), but
        1. it makes Mesa 7.2 segfault
        2. I don't know if it really works for GLSL vertex attribs arrays.
        3. It is not available on OpenGLES. }
      DisableArrays;
    end;
  finally
    if Renderer.InstanceBatch<>nil then TInstanceDrawBatch(Renderer.InstanceBatch).Unbind;
    RenderCoordinateEnd;
    if ProfileSharedEffects then
      MeshEndSeconds := MeshEndSeconds + TimerSeconds(Timer, ProfileStarted);
  end;
end;

procedure TBaseCoordinateRenderer.RenderCoordinateBegin;
begin
  RenderContext.CullFace := Arrays.CullFace;
  { Following glTF on what to do with negative scale transformations:

    """
    If the determinant of the transform is a negative value,
    the winding order of the mesh triangle faces should be reversed.
    This supports negative scales for mirroring geometry.
    """

    This makes backface culling remove proper faces when negative
    scale is used.
    See https://github.com/castle-engine/castle-engine/issues/336 . }
  if RenderOptions.RobustNegativeScale and
     (ShapeModelView.Determinant < 0) then
    RenderContext.FrontFaceCcw := not Arrays.FrontFaceCcw
  else
    RenderContext.FrontFaceCcw := Arrays.FrontFaceCcw;
end;

procedure TBaseCoordinateRenderer.RenderCoordinateEnd;
begin
end;

function TBaseCoordinateRenderer.PerVertexColor: Boolean;
begin
  Result := (RenderOptions.Mode = rmFull) and (Arrays.ColorType <> ctNone);
end;

{ TTextureCoordinateRenderer ----------------------------------------- }

{$ifndef OpenGLES}
{ If multitexturing available, sets fixed-function texture coordinate for texture
  unit TextureUnit (by appropriate glMultiTexCoord).
  Otherwise (when no multitexturing), sets texture coordinate for
  the only texture unit (glTexCoord).

  The only thing that you have to care about is to specify TextureUnit <
  GLFeatures.MaxTextureUnits. Everything else (whether multitexturing
  available, and shifting TextureUnit by GL_TEXTURE0) is taken care of inside here. }
procedure MultiTexCoord(const TextureUnit: Cardinal; const TexCoord: TVector4);
begin
  if GLFeatures.UseMultiTexturing then
    glMultiTexCoord4fv(GL_TEXTURE0 + TextureUnit, @TexCoord)
  else
    glTexCoord4fv(@TexCoord);
end;
{$endif}

procedure TTextureCoordinateRenderer.RenderCoordinateBegin;

  { Enable and set parameters of texture generation,
    for texture units where TexCoords[].Generation[] <> tgExplicit. }
  procedure EnableTextureGen(const TexUnit: Cardinal;
    TexCoord: TGeometryTexCoord);

    {$ifndef OpenGLES}
    { Do the necessary things for WorldSpaceNormal and
      WorldSpaceReflectionVector in fixed-function pipeline.
      Note that the shader pipeline counterpart
      of this is entirely inside EnableTexGen. }
    procedure TextureTransformToWorldSpace(const SuccessName, FailName: string);
    begin
      if not GLFeatures.EnableFixedFunction then
        Exit;

      { Set the 4th texture coord component (Q) to 0.0.
        Reason: We use matrix 4x4, so it will transform whole texture
        coordinate (4-valued vector, since we're in homogeneous
        coordinates). We want the generated STR to be transformed
        like a direction, so we want to set Q = always 0.0
        (in homogeneous coords, this means that vector represents
        a direction and will be accordingly transformed). }
      MultiTexCoord(TexUnit, TVector4.Zero);

      { Remember to set default tex coord 4th component back to 1
        at the end. Otherwise rendering normal textures (not cube maps)
        could be incorrect --- as the 4th texture component is 0,
        GPU doesn't know how to sample 2D or 3D texture data.
        See Barna29.x3dv from Victor Amat bugreport.

        Note that we don't remember that we need to reset it only
        on TexUnit. So RenderCoordinateEnd will just have to reset
        it on all units possibly touched by EnableTextureGen.
        It's a little unoptimal. OTOH, setting up an array to remember
        a list of TexUnit in this case would be an overkill, as in 99% cases
        you only have 1 or 2 texture units where you generate tex coords. }
      RestoreDefaultTexCoord := true;

      glMatrixMode(GL_TEXTURE);
      Renderer.PushTextureUnit(TexUnit);
      { CameraMatrix transforms from world space to camera space,
        we want to transform directions from camera space to world
        space below. So inverted CameraMatrix is exactly what we need. }
      Renderer.RenderingCamera.InverseMatrixNeeded;
      glMultMatrix(Renderer.RenderingCamera.InverseMatrix);
      glMatrixMode(GL_MODELVIEW);

      (*
      Later: remove this log, it spams a lot on some scenes,
      and possibly is incorrect on newer Mesa versions.

      if GLVersion.Mesa and Log then
        { Mesa 7.0.4 makes textures strange (like each cube face was
          1-pixel wide?, although I checked --- they are loaded with
          correct sizes). Output this on log, since it's done by renderer,
          potentially many times for a frame.
          Nothing more intelligent now than warning about this is done. }
        WritelnWarning('TexCoord', Format('Transforming tex coords to WORLDSPACE* under Mesa3D may mess up static cube maps (ImageCubeMapTexture and ComposedCubeMapTexture, but not GeneratedCubeMapTexure)',
          [SuccessName, FailName]));
      *)
    end;
    {$endif}

  const
    GenerationVectorsIdentity: TTextureGenerationVectors =
    ( (X:1; Y: 0; Z: 0; W: 0),
      (X:0; Y: 1; Z: 0; W: 0),
      (X:0; Y: 0; Z: 1; W: 0) );
    ProjectorScalingMatrix: TMatrix4 = (Data:
    ( (0.5,   0,   0, 0),
      (  0, 0.5,   0, 0),
      (  0,   0, 0.5, 0),
      (0.5, 0.5, 0.5, 1) ));
  var
    TransformToWorldSpace: boolean;
    ProjectorMatrix: TMatrix4;
  begin
    { No point in generating for more texture units.
      They are not even declared in GLSL code, and would cause GLSL errors
      if your textures use e.g. only 1 texture unit,
      but you use MultiTextureCoordinate with 2 children and 2nd children
      is TextureCoordinateGenerator.
      (testcase: x3d-tests/pbr/physical_material.x3dv) }
    if TexUnit >= Renderer.TexCoordsNeeded then
      Exit;

    TransformToWorldSpace := TexCoord.Generation in
      [tgWorldSpaceReflectionVector, tgWorldSpaceNormal];

    TRenderer.ActiveTexture(TexUnit);
    case TexCoord.Generation of
      tgSphereMap:
        Shader.EnableTexGen(TexUnit, tgSphere);
      tgCoord:
        begin
          if GLFeatures.EnableFixedFunction then
          begin
            {$ifndef OpenGLES}
            glTexGeni(GL_S, GL_TEXTURE_GEN_MODE, GL_OBJECT_LINEAR);
            glTexGenv(GL_S, GL_OBJECT_PLANE, GenerationVectorsIdentity[0]);
            glTexGeni(GL_T, GL_TEXTURE_GEN_MODE, GL_OBJECT_LINEAR);
            glTexGenv(GL_T, GL_OBJECT_PLANE, GenerationVectorsIdentity[1]);
            glTexGeni(GL_R, GL_TEXTURE_GEN_MODE, GL_OBJECT_LINEAR);
            glTexGenv(GL_R, GL_OBJECT_PLANE, GenerationVectorsIdentity[2]);
            {$endif}
          end;
          Shader.EnableTexGen(TexUnit, tgObject, 0, GenerationVectorsIdentity[0]);
          Shader.EnableTexGen(TexUnit, tgObject, 1, GenerationVectorsIdentity[1]);
          Shader.EnableTexGen(TexUnit, tgObject, 2, GenerationVectorsIdentity[2]);
        end;
      tgCoordEye:
        begin
          if GLFeatures.EnableFixedFunction then
          begin
            {$ifndef OpenGLES}
            { Vectors given to EYE_PLANE are transformed by inverted
              modelview matrix (at the moment of glTexGen call).
              We don't want to transform them, so just temporarily setting
              modelview matrix to identity makes things work Ok. }
            glPushMatrix;
              glLoadIdentity;
              glTexGeni(GL_S, GL_TEXTURE_GEN_MODE, GL_EYE_LINEAR);
              glTexGenv(GL_S, GL_EYE_PLANE, GenerationVectorsIdentity[0]);
              glTexGeni(GL_T, GL_TEXTURE_GEN_MODE, GL_EYE_LINEAR);
              glTexGenv(GL_T, GL_EYE_PLANE, GenerationVectorsIdentity[1]);
              glTexGeni(GL_R, GL_TEXTURE_GEN_MODE, GL_EYE_LINEAR);
              glTexGenv(GL_R, GL_EYE_PLANE, GenerationVectorsIdentity[2]);
            glPopMatrix;
            {$endif}
          end;
          { TODO: the shader version of this is quite unoptimal,
            we pass 3 uniform vec4 vectors, make 3 dot operations,
            just to simply copy vertex_eye to texture coordinate.
            Same for tgCoord. So far, this is not used often enough
            to bother with optimization. }
          Shader.EnableTexGen(TexUnit, tgEye, 0, GenerationVectorsIdentity[0]);
          Shader.EnableTexGen(TexUnit, tgEye, 1, GenerationVectorsIdentity[1]);
          Shader.EnableTexGen(TexUnit, tgEye, 2, GenerationVectorsIdentity[2]);
        end;
      tgCameraSpaceNormal,
      tgWorldSpaceNormal:
        begin
          {$ifdef OpenGLES}
          Assert(GLFeatures.TextureCubeMap); // on OpenGLES, cubemaps are always supported
          {$else}
          if not GLFeatures.TextureCubeMap then
          begin
            WritelnWarning('VRML/X3D', 'Rendering context doesn''t support cube maps, cannot generate texture coordinates with mode = "CAMERASPACENORMAL", will do "COORD" instead');

            if GLFeatures.EnableFixedFunction then
            begin
              glTexGeni(GL_S, GL_TEXTURE_GEN_MODE, GL_OBJECT_LINEAR);
              glTexGenv(GL_S, GL_OBJECT_PLANE, GenerationVectorsIdentity[0]);
              glTexGeni(GL_T, GL_TEXTURE_GEN_MODE, GL_OBJECT_LINEAR);
              glTexGenv(GL_T, GL_OBJECT_PLANE, GenerationVectorsIdentity[1]);
              glTexGeni(GL_R, GL_TEXTURE_GEN_MODE, GL_OBJECT_LINEAR);
              glTexGenv(GL_R, GL_OBJECT_PLANE, GenerationVectorsIdentity[2]);
            end;

            Shader.EnableTexGen(TexUnit, tgObject, 0, GenerationVectorsIdentity[0]);
            Shader.EnableTexGen(TexUnit, tgObject, 1, GenerationVectorsIdentity[1]);
            Shader.EnableTexGen(TexUnit, tgObject, 2, GenerationVectorsIdentity[2]);
          end else
          {$endif}
          begin
            {$ifndef OpenGLES}
            if TransformToWorldSpace then
              TextureTransformToWorldSpace('WORLDSPACENORMAL', 'CAMERASPACENORMAL');
            {$endif}
            Shader.EnableTexGen(TexUnit, tgNormal, TransformToWorldSpace);
          end;
        end;
      tgCameraSpaceReflectionVector,
      tgWorldSpaceReflectionVector:
        begin
          {$ifdef OpenGLES}
          Assert(GLFeatures.TextureCubeMap); // on OpenGLES, cubemaps are always supported
          {$else}
          if not GLFeatures.TextureCubeMap then
          begin
            WritelnWarning('VRML/X3D', 'Rendering context doesn''t support cube maps, cannot generate texture coordinates with mode = "CAMERASPACEREFLECTIONVECTOR", will do "COORD" instead');

            if GLFeatures.EnableFixedFunction then
            begin
              glTexGeni(GL_S, GL_TEXTURE_GEN_MODE, GL_OBJECT_LINEAR);
              glTexGenv(GL_S, GL_OBJECT_PLANE, GenerationVectorsIdentity[0]);
              glTexGeni(GL_T, GL_TEXTURE_GEN_MODE, GL_OBJECT_LINEAR);
              glTexGenv(GL_T, GL_OBJECT_PLANE, GenerationVectorsIdentity[1]);
              glTexGeni(GL_R, GL_TEXTURE_GEN_MODE, GL_OBJECT_LINEAR);
              glTexGenv(GL_R, GL_OBJECT_PLANE, GenerationVectorsIdentity[2]);
            end;

            Shader.EnableTexGen(TexUnit, tgObject, 0, GenerationVectorsIdentity[0]);
            Shader.EnableTexGen(TexUnit, tgObject, 1, GenerationVectorsIdentity[1]);
            Shader.EnableTexGen(TexUnit, tgObject, 2, GenerationVectorsIdentity[2]);
          end else
          {$endif}
          begin
            {$ifndef OpenGLES}
            if TransformToWorldSpace then
              TextureTransformToWorldSpace('WORLDSPACEREFLECTIONVECTOR', 'CAMERASPACEREFLECTIONVECTOR');
            {$endif}
            Shader.EnableTexGen(TexUnit, tgReflection, TransformToWorldSpace);
          end;
        end;
      tgProjection:
        begin
          if Assigned(TexCoord.GenerationProjectorMatrix) then
          begin
            ProjectorMatrix := ProjectorScalingMatrix * TexCoord.GenerationProjectorMatrix();

            if GLFeatures.EnableFixedFunction then
            begin
              {$ifndef OpenGLES}
              glPushMatrix;
                glLoadMatrix(Renderer.RenderingCamera.Matrix);

                glTexGeni(GL_S, GL_TEXTURE_GEN_MODE, GL_EYE_LINEAR);
                glTexGenv(GL_S, GL_EYE_PLANE, ProjectorMatrix.Rows[0]);

                glTexGeni(GL_T, GL_TEXTURE_GEN_MODE, GL_EYE_LINEAR);
                glTexGenv(GL_T, GL_EYE_PLANE, ProjectorMatrix.Rows[1]);

                glTexGeni(GL_R, GL_TEXTURE_GEN_MODE, GL_EYE_LINEAR);
                glTexGenv(GL_R, GL_EYE_PLANE, ProjectorMatrix.Rows[2]);

                glTexGeni(GL_Q, GL_TEXTURE_GEN_MODE, GL_EYE_LINEAR);
                glTexGenv(GL_Q, GL_EYE_PLANE, ProjectorMatrix.Rows[3]);
              glPopMatrix;
              {$endif}
            end;

            Renderer.RenderingCamera.InverseMatrixNeeded;
            ProjectorMatrix :=  ProjectorMatrix * Renderer.RenderingCamera.InverseMatrix;

            Shader.EnableTexGen(TexUnit, tgEye, 0, ProjectorMatrix.Rows[0]);
            Shader.EnableTexGen(TexUnit, tgEye, 1, ProjectorMatrix.Rows[1]);
            Shader.EnableTexGen(TexUnit, tgEye, 2, ProjectorMatrix.Rows[2]);
            Shader.EnableTexGen(TexUnit, tgEye, 3, ProjectorMatrix.Rows[3]);
          end;
        end;
      tgBounds2d:
        begin
          if GLFeatures.EnableFixedFunction then
          begin
            {$ifndef OpenGLES}
            glTexGeni(GL_S, GL_TEXTURE_GEN_MODE, GL_OBJECT_LINEAR);
            glTexGenv(GL_S, GL_OBJECT_PLANE, TexCoord.GenerationBoundsVector[0]);
            glTexGeni(GL_T, GL_TEXTURE_GEN_MODE, GL_OBJECT_LINEAR);
            glTexGenv(GL_T, GL_OBJECT_PLANE, TexCoord.GenerationBoundsVector[1]);
            {$endif}
          end;
          Shader.EnableTexGen(TexUnit, tgObject, 0, TexCoord.GenerationBoundsVector[0]);
          Shader.EnableTexGen(TexUnit, tgObject, 1, TexCoord.GenerationBoundsVector[1]);
        end;
      tgBounds3d:
        begin
          if GLFeatures.EnableFixedFunction then
          begin
            {$ifndef OpenGLES}
            glTexGeni(GL_S, GL_TEXTURE_GEN_MODE, GL_OBJECT_LINEAR);
            glTexGenv(GL_S, GL_OBJECT_PLANE, TexCoord.GenerationBoundsVector[0]);
            glTexGeni(GL_T, GL_TEXTURE_GEN_MODE, GL_OBJECT_LINEAR);
            glTexGenv(GL_T, GL_OBJECT_PLANE, TexCoord.GenerationBoundsVector[1]);
            glTexGeni(GL_R, GL_TEXTURE_GEN_MODE, GL_OBJECT_LINEAR);
            glTexGenv(GL_R, GL_OBJECT_PLANE, TexCoord.GenerationBoundsVector[2]);
            {$endif}
          end;
          Shader.EnableTexGen(TexUnit, tgObject, 0, TexCoord.GenerationBoundsVector[0]);
          Shader.EnableTexGen(TexUnit, tgObject, 1, TexCoord.GenerationBoundsVector[1]);
          Shader.EnableTexGen(TexUnit, tgObject, 2, TexCoord.GenerationBoundsVector[2]);
        end;
      tgMirrorPlane:
        begin
          Shader.EnableTexGen(TexUnit, tgcMirrorPlane, false);
          Shader.MirrorPlaneUniforms := Shape.MirrorPlaneUniforms;
        end;
      else raise EInternalError.Create('EnableTextureGen - Gen?');
    end;
  end;

var
  I: Integer;
begin
  inherited;
  for I := 0 to Arrays.TexCoords.Count - 1 do
    if Arrays.TexCoords[I].Generation <> tgExplicit then
      EnableTextureGen(I, Arrays.TexCoords[I]);
end;

procedure TTextureCoordinateRenderer.RenderCoordinateEnd;
{$ifndef OpenGLES}
const
  DefaultTexCoord: TVector4 = (X:0; Y: 0; Z: 0; W: 1);
{$endif}
var
  I: Integer;
begin
  for I := 0 to Arrays.TexCoords.Count - 1 do
    if Arrays.TexCoords[I].Generation <> tgExplicit then
    begin
      { Disable OpenGL GL_TEXTURE_GEN_x, if it was (possibly)
        enabled by RenderCoordinateBegin. }
      Shader.DisableTexGen(I);
      if GLFeatures.EnableFixedFunction then
      begin
        {$ifndef OpenGLES}
        { DisableTexGen already set glActiveTexture }
        if RestoreDefaultTexCoord then
          MultiTexCoord(I, DefaultTexCoord);
        {$endif}
      end;
    end;

  inherited;
end;

{ TFogCoordinateRenderer ------------------------------------------------------- }

procedure TFogCoordinateRenderer.RenderCoordinateBegin;
begin
  inherited;

  if Arrays.HasFogCoord and
     Arrays.FogDirectValues then
  begin
    { We potentially override the fog already set by TRenderer.RenderShapeFog here. }
    Shader.ModifyFog(ftLinear, fcPassedCoordinate, 1);
  end;
end;

procedure TFogCoordinateRenderer.RenderCoordinateEnd;
begin
  inherited;
end;

{ TColorPerVertexCoordinateRenderer --------------------------------------- }

procedure TColorPerVertexCoordinateRenderer.RenderCoordinateBegin;
begin
  inherited;

  if PerVertexColor then
  begin
    { Note that the shader implementation of color-per-vertex is enabled regardless
      if we have lighting or not, as in fact this activates COLOR_PER_VERTEX
      feature, which works regardless if we're lit or unlit. }
    Assert(Arrays.ColorType <> ctNone); // PerVertexColor = true should guarantee this
    Shader.EnableColorPerVertex(Arrays.ColorMode, Arrays.ColorType);

    {$ifndef OpenGLES}
    { For fixed-function pipeline, GL_COLOR_MATERIAL is needed only if Lighting. }
    MaterialFromColorEnabled := GLFeatures.EnableFixedFunction and Lighting;
    if MaterialFromColorEnabled then
      { Note: glColorMaterial is already set by TRenderer.ClassRenderBegin }
      glEnable(GL_COLOR_MATERIAL);
    {$endif}
  end else
  begin
    {$ifndef OpenGLES}
    MaterialFromColorEnabled := false;
    {$endif}
  end;
end;

procedure TColorPerVertexCoordinateRenderer.RenderCoordinateEnd;
begin
  {$ifndef OpenGLES}
  if MaterialFromColorEnabled then
    glDisable(GL_COLOR_MATERIAL);
  {$endif}

  inherited;
end;

{ TSkinnedRenderer --------------------------------------------------- }

procedure TSkinnedRenderer.RenderCoordinateBegin;
var
  Weights0: TVector4List;
  Joints0: TInt32List;
begin
  inherited;

  if State.SkinnedAnimatedShape and
     (State.Skin.InternalMeshCalculation <> mcCpu) and
     { Checking State.Skin.InternalJointMatrix makes sure that
       TSkinNode.Update has actually run, so we started some skinned animation. }
     (State.Skin.InternalJointMatrix <> nil) and
     (State.Skin.InternalJointMatrix.Count = State.Skin.FdJoints.Count) and
     (Geometry.SkinWeightsJoints(Weights0, Joints0)) then
    Shader.EnableSkinnedAnimation(State.Skin.InternalJointMatrix);
end;

{ TShaderCoordinateRenderer -------------------------------------------------- }

{ Borrow only a fully linked depth executable for this exact shader ABI.
  This lookup never evicts the colour cache, links a shader or retains a
  borrowed GL object across calls. Shadow variants are warmed at load. }
function PreparedCameraDepth(const Shader: TShader; const Shape: TX3DRendererShape;
  const Pass: TTotalRenderingPass): TX3DShaderProgram;
var
  Key: TShaderCodeHash;
  Entry: TShaderProgramCache;
  ShadowSlot: Integer;
  I: Integer;

  function CanBorrow(const P: TX3DShaderProgram): Boolean; inline;
  begin
    { A queued warmup link already has its code hash and depth flags.
      Uniform owners and locations are valid only after link finalization.
      Try another prepared variant or let the caller use its regular draw. }
    Result := (P <> nil) and P.OpaqueDepthProgram and not P.LinkSubmitted;
  end;

begin
  Result := nil;
  if not Shader.CameraDepthHash(Key) then Exit;
  ShadowSlot := Pass + (High(TTotalRenderingPass) + 1) div 2;
  if ShadowSlot <= High(TTotalRenderingPass) then
  begin
    Entry := Shape.ProgramCache[ShadowSlot];
    if (Entry <> nil) and Entry.MatchesHash(Key) and CanBorrow(Entry.ShaderProgram) then
      Exit(Entry.ShaderProgram);
  end;
  for I := 0 to RendererCache.ProgramCaches.Count - 1 do
  begin
    Entry := RendererCache.ProgramCaches[I];
    if (Entry.Hash = Key) and CanBorrow(Entry.ShaderProgram) then
      Exit(Entry.ShaderProgram);
  end;
end;

procedure TShaderCoordinateRenderer.RenderCoordinateBegin;

  function CacheEffectEnabled: Boolean;
  var I: Integer; N: TX3DNode;
  begin
    Result := false;
    if State.Appearance = nil then Exit;
    for I := 0 to State.Appearance.FdEffects.Count - 1 do
    begin
      N := State.Appearance.FdEffects[I];
      if (N is TEffectNode) and TEffectNode(N).Enabled and
        TEffectNode(N).InternalCacheVertexAnimation then Exit(true);
    end;
  end;

  { Initialize Shader.LightingModel.
    Must be done before linking the shader.
    Logic must follow *exactly* FinalizeLightingModel (which must be done after
    linking the shader). }
  procedure InitializeLightingModel;
  begin
    if CustomShaders <> nil then
      Shader.LightingModel := lmUnlit
    else
    if RenderOptions.Mode = rmSolidColor then
      Shader.LightingModel := lmUnlit
    else
    if (not RenderOptions.Lighting) and (Shader.Material <> nil) then
      Shader.LightingModel := lmUnlit
    else
    if Arrays.ForceUnlit then
      Shader.LightingModel := lmUnlit
    else
    if Shader.Material is TPhongMaterialInfo then
      Shader.LightingModel := lmPhong
    else
    if Shader.Material is TPhysicalMaterialInfo then
      Shader.LightingModel := lmPhysical
    else
    if Shader.Material is TUnlitMaterialInfo then
      Shader.LightingModel := lmUnlit
    else
      Shader.LightingModel := lmUnlit
  end;

var
  CurrentX3DProgram: TX3DShaderProgram;
  Pass: TTotalRenderingPass;
  ProfileStarted: TTimerResult;
  InstanceSourceGeometryId,InstanceProfileGeometryId:QWord;
  VariantIndex,VariantShift:Integer;
  NextProgramCache:TShaderProgramCache;
begin
  inherited;

  if ProfileSharedEffects then ProfileStarted := Timer;
  InitializeLightingModel;

  Shader.DepthOnly := (UseFastShadowShaders or(Renderer.InstanceValues<>nil)) and
    (Renderer.RenderingCamera.Target in [rtShadowMap,rtVarianceShadowMap]);
  Shader.VarianceShadowMap:=Renderer.RenderingCamera.Target=rtVarianceShadowMap;

  {$ifndef OpenGLES}
  Shader.CacheDeformation := Shader.NeedsSkinWeightsJoints and
    ((Renderer.InstanceBatch=nil)or(TInstanceDrawBatch.DeformationSupported and
      (ExportInstancePoseRanges or UseCharacterDeformationCheapShapes or
       TInstanceDrawBatch(Renderer.InstanceBatch).ExpensiveDeformation))) and
    GLFeatures.TransformFeedbackVaryings and
    Assigned(glTransformFeedbackVaryings) and Assigned(glBeginTransformFeedback) and
    Assigned(glBindBufferBase) and CacheEffectEnabled;
  Shader.CacheDeformationTangents := Shader.CacheDeformation and Arrays.HasTangent;
  {$endif}

  if CustomShaders <> nil then
  begin
    if Renderer.InstanceBatch<>nil then raise EInstanceBatchUnsupported.Create('Custom instance shader');
    CurrentMeshShader := CustomShaders.Shader[Shader.AlphaTest];
  end else
  begin
    { Finalize Shader settings, before calculating Shader.CodeHash }
    if Shape.State.Appearance <> nil then
      Shader.EnableAppearanceEffects(Shape.State.Appearance.FdEffects);
    if Shape.State.Effects <> nil then
      Shader.EnableGroupEffects(Shape.State.Effects);
    (*
    { For now we decided to not implement per-scene RenderOptions.ColorSpace,
      as use-case would be low.
      In all practical cases, adjusting global ColorSpace seems like a better idea,
      as this should really apply to all your rendering. }
    if RenderOptions.ColorSpace <> csDefault then
      FinalColorSpace := RenderOptions.ColorSpace // use per-scene value
    else
      FinalColorSpace := CastleRenderOptions.ColorSpace; // use global variable
    *)
    Shader.ColorSpaceLinear :=
      (ColorSpace = csLinear) or
      ((ColorSpace = csLinearWhenPhysicalMaterial) and
       (Shader.Material is TPhysicalMaterialInfo));

    if Renderer.InstanceBatch<>nil then begin
      Shader.InstanceBindings:=TInstanceDrawBatch(Renderer.InstanceBatch).Bindings;
      Shader.InstanceBindingKey:=TInstanceDrawBatch(Renderer.InstanceBatch).BindingKey;
      Shader.OptionalRigidInstance:=TInstanceDrawBatch(Renderer.InstanceBatch).RigidColor;
      Shader.InstanceDirectionalLights:=TInstanceDrawBatch(Renderer.InstanceBatch).DirectionalLights;
      InstanceSourceGeometryId:=0;InstanceProfileGeometryId:=0;
      if Shape.Cache<>nil then InstanceSourceGeometryId:=Shape.Cache.DeformedGeometryId;
      if ProfileStreams<>nil then InstanceProfileGeometryId:=ProfileStreams.GeometryId;
      TInstanceDrawBatch(Renderer.InstanceBatch).PlanDeformation(
        Shader.CacheDeformation,Arrays.Count,InstanceSourceGeometryId,InstanceProfileGeometryId,
        ExportInstancePoseRanges or (UseCachedRiderMeshes and(Renderer.RenderingCamera.Target in[rtShadowMap,rtVarianceShadowMap])),
        ExportInstancePoseRanges and Shader.NeedsSkinWeightsJoints);
      { One native shader handles both capture and replay. A new pose or a
        different selection of the same crowd cannot require another link. }
      Shader.CacheDeformationReady:=TInstanceDrawBatch(Renderer.InstanceBatch).DeformationReady and not ExportInstancePoseRanges;
      Shader.CacheDeformationFused:=TInstanceDrawBatch(Renderer.InstanceBatch).DeformationFused;
    end;

    if not GLFeatures.EnableFixedFunction then
    begin
      Pass := Renderer.FPass;

      CurrentX3DProgram := nil;
      if Renderer.CameraDepthOnly then
      begin
        CurrentX3DProgram := PreparedCameraDepth(Shader, Shape, Pass);
        CameraDepthProgram := CurrentX3DProgram <> nil;
        if CameraDepthProgram then Inc(Renderer.CameraDepthPrepared)
        else Inc(Renderer.CameraDepthFallback);
      end;
      if CameraDepthProgram and SelectReadyDepth(CurrentX3DProgram) then Exit;
      if CurrentX3DProgram = nil then
      begin
        { calculate and use Shape.ProgramCache[Pass].ShaderProgram }
        if (Shape.ProgramCache[Pass] = nil) or
           (not(Shape.ProgramCache[Pass].Hash = Shader.CodeHash)) then
        begin
          if LogRenderer then
            WritelnLog('GLSL', 'Creating shaders for shape "%s" (new: %s, pass: %d)', [
              Shape.NiceName,
              BoolToStr((Shape.ProgramCache[Pass] = nil) or
                        (Shape.ProgramCache[Pass].ShaderProgram = nil), true),
              Pass
            ]);

          if (Renderer.InstanceValues<>nil)or(Length(Shape.ProgramCacheVariants[Pass])<>0)then begin
            if Length(Shape.ProgramCacheVariants[Pass])=0 then
              SetLength(Shape.ProgramCacheVariants[Pass],8);
            NextProgramCache:=nil;
            for VariantIndex:=0 to High(Shape.ProgramCacheVariants[Pass])do
              if(Shape.ProgramCacheVariants[Pass][VariantIndex]<>nil)and
                (Shape.ProgramCacheVariants[Pass][VariantIndex].Hash=Shader.CodeHash)then begin
                NextProgramCache:=Shape.ProgramCacheVariants[Pass][VariantIndex];
                for VariantShift:=VariantIndex+1 to High(Shape.ProgramCacheVariants[Pass])do
                  Shape.ProgramCacheVariants[Pass][VariantShift-1]:=Shape.ProgramCacheVariants[Pass][VariantShift];
                Shape.ProgramCacheVariants[Pass][High(Shape.ProgramCacheVariants[Pass])]:=nil;
                Break;
              end;
            { Link first: an unsupported batch must leave all old owners intact. }
            if NextProgramCache=nil then
              NextProgramCache:=RendererCache.Program_IncReference(Shader,Shape.NiceName);
            if NextProgramCache = nil then
            begin
              WarmupLinkPending := true;
              ResourceWarmupLinkPending;
              Exit;
            end;
            if Shape.ProgramCache[Pass]<>nil then begin
              VariantIndex:=High(Shape.ProgramCacheVariants[Pass]);
              if Shape.ProgramCacheVariants[Pass][VariantIndex]<>nil then
                RendererCache.Program_DecReference(Shape.ProgramCacheVariants[Pass][VariantIndex]);
              for VariantShift:=VariantIndex downto 1 do
                Shape.ProgramCacheVariants[Pass][VariantShift]:=Shape.ProgramCacheVariants[Pass][VariantShift-1];
              Shape.ProgramCacheVariants[Pass][0]:=Shape.ProgramCache[Pass];
            end;
            Shape.ProgramCache[Pass]:=NextProgramCache;
          end else begin
            NextProgramCache:=RendererCache.Program_IncReference(Shader,Shape.NiceName);
            if NextProgramCache = nil then
            begin
              WarmupLinkPending := true;
              ResourceWarmupLinkPending;
              Exit;
            end;
            if Shape.ProgramCache[Pass]<>nil then
              RendererCache.Program_DecReference(Shape.ProgramCache[Pass]);
            Shape.ProgramCache[Pass]:=NextProgramCache;
          end;
        end;

        Assert(Shape.ProgramCache[Pass] <> nil);
        CurrentX3DProgram := Shape.ProgramCache[Pass].ShaderProgram;
      end;
      CurrentMeshShader := CurrentX3DProgram;
      if not GLFeatures.EnableFixedFunction then
        Assert(CurrentX3DProgram <> nil, 'Shader is not initialized, but it has to be (creation of fallback shaders failed?)');
      if ProfileSharedEffects then
        MeshShaderSeconds := MeshShaderSeconds + TimerSeconds(Timer, ProfileStarted);
      if CurrentX3DProgram <> nil then // may be nil on desktops
      begin
        CurrentX3DProgram.InstanceValues := Renderer.InstanceValues;
        DeformationUniformsSkipped :=
          CachedPoseDecision(CurrentX3DProgram).SkipDeformationUniforms;
        try
          Shader.SetDynamicUniforms(CurrentX3DProgram, DeformationUniformsSkipped, CameraDepthProgram);
        except
          CurrentX3DProgram.InstanceValues := nil;
          raise;
        end;
      end;
    end else
      CurrentMeshShader := nil;
  end;

  if ProfileSharedEffects then ProfileStarted := Timer;
  RenderContext.CurrentProgram := CurrentMeshShader; // enable the CurrentMeshShader for OpenGL

  if CurrentMeshShader <> nil then
  begin
    UniformTextureBase := BoundTextureUnits;
    try
      CurrentMeshShader.SetupUniforms(BoundTextureUnits);
    finally
      if CurrentMeshShader is TX3DShaderProgram then
        TX3DShaderProgram(CurrentMeshShader).InstanceValues := nil;
    end;
    if Renderer.InstanceBatch<>nil then begin
      if not(CurrentMeshShader is TX3DShaderProgram)then
        raise EInstanceBatchUnsupported.Create('Non-X3D instance shader');
      TInstanceDrawBatch(Renderer.InstanceBatch).Bind(TX3DShaderProgram(CurrentMeshShader),BoundTextureUnits);
    end;
  end;
  if ProfileSharedEffects then
    MeshTextureSeconds := MeshTextureSeconds + TimerSeconds(Timer, ProfileStarted);
end;
