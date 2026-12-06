unit CastleInternalSharedGeometry;

{$I castleconf.inc}

{ Immutable source streams, shared across independent scenes. Animation
  outputs, VAOs and uniforms deliberately do not live in this cache. The
  renderer owns references; no entry survives its last shape/context. }
interface

uses SysUtils, {$ifdef OpenGLES} CastleGLES, {$else} CastleGL, {$endif}
  CastleGLUtils, CastleInternalGLUtils, CastleRenderContext;

type
  TSharedGeometryStats = record
    Acquires, Hits, Uploads, UploadedBytes: QWord;
    LiveStreams, LiveBytes, ReferencedBytes: QWord;
  end;
  TSharedGeometryStream = class
  private
    FNext: TSharedGeometryStream;
    FHash: QWord;
    FKind, FReferences: Cardinal;
    FBytes: TBytes;
    FBuffer: TGLBuffer;
  public
    property Buffer: TGLBuffer read FBuffer;
  end;

function AcquireSharedGeometry(const Kind: Cardinal; const Target: TBufferTarget;
  const Size: Cardinal; const Data: Pointer): TSharedGeometryStream;
procedure ReleaseSharedGeometry(var Stream: TSharedGeometryStream);
function SharedGeometryStatistics: TSharedGeometryStats;

implementation

var
  Buckets: array[0..1023] of TSharedGeometryStream;
  Stats: TSharedGeometryStats;

{$push}{$Q-}{$R-}
function StreamHash(const Data: Pointer; Size: Cardinal; Kind: Cardinal): QWord;
var P: PByte; W: QWord;
begin
  Result := QWord($CBF29CE484222325) xor Kind;
  P := Data;
  while Size >= 8 do begin
    Move(P^, W, 8);
    Result := (Result xor W) * QWord($100000001B3);
    Inc(P, 8); Dec(Size, 8);
  end;
  while Size > 0 do begin
    Result := (Result xor P^) * QWord($100000001B3);
    Inc(P); Dec(Size);
  end;
  Result := Result xor (Result shr 32);
end;
{$pop}

function AcquireSharedGeometry(const Kind: Cardinal; const Target: TBufferTarget;
  const Size: Cardinal; const Data: Pointer): TSharedGeometryStream;
var H: QWord; B: Cardinal;
begin
  if (Size = 0) or (Data = nil) then
    raise EArgumentException.Create('Shared geometry requires nonempty data');
  H := StreamHash(Data, Size, Kind); B := H and High(Buckets);
  Inc(Stats.Acquires);
  Result := Buckets[B];
  while Result <> nil do begin
    { Full comparison is mandatory: a hash collision must never change a mesh. }
    if (Result.FHash = H) and (Result.FKind = Kind) and
      (Length(Result.FBytes) = Size) and
      CompareMem(@Result.FBytes[0], Data, Size) then begin
      Inc(Result.FReferences); Inc(Stats.Hits);
      Inc(Stats.ReferencedBytes, Size);
      Exit;
    end;
    Result := Result.FNext;
  end;
  Result := TSharedGeometryStream.Create;
  try
    Result.FHash := H; Result.FKind := Kind; Result.FReferences := 1;
    SetLength(Result.FBytes, Size);
    Move(Data^, Result.FBytes[0], Size);
    Result.FBuffer := glCreateBuffer();
    RenderContext.BindBuffer[Target] := Result.FBuffer;
    glBufferData(BufferTargetGL[Target], Size, Data, GL_STATIC_DRAW);
    Result.FNext := Buckets[B]; Buckets[B] := Result;
  except
    FreeBuffer(Result.FBuffer); Result.Free;
    raise;
  end;
  Inc(Stats.Uploads); Inc(Stats.UploadedBytes, Size);
  Inc(Stats.LiveStreams); Inc(Stats.LiveBytes, Size);
  Inc(Stats.ReferencedBytes, Size);
end;

procedure ReleaseSharedGeometry(var Stream: TSharedGeometryStream);
var B: Cardinal; P: TSharedGeometryStream;
begin
  if Stream = nil then Exit;
  Assert(Stream.FReferences > 0);
  Dec(Stream.FReferences); Dec(Stats.ReferencedBytes, Length(Stream.FBytes));
  if Stream.FReferences = 0 then begin
    B := Stream.FHash and High(Buckets);
    if Buckets[B] = Stream then Buckets[B] := Stream.FNext
    else begin
      P := Buckets[B];
      while (P <> nil) and (P.FNext <> Stream) do P := P.FNext;
      Assert(P <> nil);
      if P <> nil then P.FNext := Stream.FNext;
    end;
    Dec(Stats.LiveStreams); Dec(Stats.LiveBytes, Length(Stream.FBytes));
    FreeBuffer(Stream.FBuffer); Stream.Free;
  end;
  Stream := nil;
end;

function SharedGeometryStatistics: TSharedGeometryStats;
begin
  Result := Stats;
end;

end.
