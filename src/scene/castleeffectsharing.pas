unit CastleEffectSharing;

{$I castleconf.inc}

interface

uses X3DNodes;

{ Call after the immutable code, libraries and custom declarations are complete,
  and again if that code is deliberately replaced. Values are NOT part of the
  key: the renderer uploads the current effect's fields before every draw.
  Input-only events cannot participate in this retained-value contract. }
procedure ShareEffectProgram(const Effect: TEffectNode;
  const CacheValueRevisions: Boolean = False);

implementation

uses SysUtils, MD5;

procedure ShareEffectProgram(const Effect: TEffectNode;
  const CacheValueRevisions: Boolean);
var
  I: Integer;
  Code: String;
  Part: TEffectPartNode;
  procedure Add(const S: String);
  begin
    Code := Code + IntToStr(Length(S)) + ':' + S;
  end;
begin
  if Effect = nil then Exit;
  Effect.InternalSharedCodeKey := '';
  Effect.InternalSharedRevisionCache := False;
  Code := 'rezvivo-effect-v1';
  Add(IntToStr(Ord(Effect.Language)));
  Add(IntToStr(Ord(Effect.InternalCacheVertexAnimation)));
  for I := 0 to Effect.FdParts.Count - 1 do
  begin
    if not (Effect.FdParts[I] is TEffectPartNode) then Exit;
    Part := TEffectPartNode(Effect.FdParts[I]);
    Add(IntToStr(Ord(Part.ShaderType)));
    Add(Part.Contents);
  end;
  for I := 0 to Effect.FdShaderLibraries.Count - 1 do
    Add(Effect.FdShaderLibraries.Items[I]);
  if Effect.InterfaceDeclarations <> nil then
    for I := 0 to Effect.InterfaceDeclarations.Count - 1 do
    begin
      if Effect.InterfaceDeclarations[I].Field = nil then Exit;
      Add(Effect.InterfaceDeclarations[I].Field.ClassName);
      Add(Effect.InterfaceDeclarations[I].Field.X3DName);
    end;
  Effect.InternalSharedCodeKey := MD5Print(MD5String(Code));
  Effect.InternalSharedRevisionCache := CacheValueRevisions;
end;

end.
