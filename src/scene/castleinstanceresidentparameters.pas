{ Persistent per-spatial-instance parameter storage. Publications remain
  immutable; the arena owns only GPU scratch and CPU comparison snapshots.
  A second publication of one actor in the SAME pass gets a different slot.
  Between passes image barriers order reuse after earlier texture reads. }
unit CastleInstanceResidentParameters;
{$I castleconf.inc}
interface
uses Classes,SysUtils,Generics.Collections,CastleVectors,CastleRenderInstance,
  CastleInstanceParameters,CastleInstanceParameterCompute;
type
  TInstanceResidentSlot=class
    Base,Count:Integer;
    Reserved,ReservedRevision,Pending:QWord;
    Revision,Resource:QWord;
    Valid:Boolean;
    Layout:TInstanceParameterLayout;
    Template:ICastleInstanceParameters;
    Producer:ICastleInstanceGpuProducer;
    CpuValues:TInstanceParameterVectors;
    Patches:array of TInstanceParameterPatch;
  end;
  TInstanceResidentActor=class
    Identity:IInterface;
    LastUsed:QWord;
    Slots:{$ifdef FPC}specialize{$endif} TObjectList<TInstanceResidentSlot>;
    constructor Create;
    destructor Destroy;override;
  end;
  TInstanceResidentParameters=class
  private
    FActors:{$ifdef FPC}specialize{$endif} TObjectList<TInstanceResidentActor>;
    FKeys:{$ifdef FPC}specialize{$endif} TDictionary<Pointer,TInstanceResidentActor>;
    FPackets:{$ifdef FPC}specialize{$endif} TDictionary<Pointer,TInstanceResidentSlot>;
    FFree:array of record Base,Count:Integer end;
    FSerial:QWord;
    FRows:Integer;
    function Allocate(Count:Integer):Integer;
  public
    constructor Create;
    destructor Destroy;override;
    procedure BeginPass;
    procedure Invalidate;
    procedure Clear;
    procedure Commit;
    function Reserve(const P:ICastleInstanceParameters;const Instance:ICastleRenderInstance):Boolean;
    function Prepare(const P:ICastleInstanceParameters;const Instance:ICastleRenderInstance;
      const Sparse:ICastleInstanceSparseParameters;Compute:TInstanceParameterCompute;
      out Base:Integer;out NeedGpu:Boolean):Boolean;
    property Rows:Integer read FRows;
  end;
var InstanceResidentFullRows,InstanceResidentDirtyRows,InstanceResidentReuses:QWord;
implementation
uses Math;
type TVectors=array[0..MaxInt div SizeOf(TVector4)-1]of TVector4;
  PVectors=^TVectors;
  TPatches=array[0..MaxInt div SizeOf(TInstanceParameterPatch)-1]of TInstanceParameterPatch;
  PPatches=^TPatches;
constructor TInstanceResidentActor.Create;
begin inherited;Slots:={$ifdef FPC}specialize{$endif} TObjectList<TInstanceResidentSlot>.Create(True) end;
destructor TInstanceResidentActor.Destroy;
begin Slots.Free;inherited end;
constructor TInstanceResidentParameters.Create;
begin
  inherited;
  FActors:={$ifdef FPC}specialize{$endif} TObjectList<TInstanceResidentActor>.Create(True);
  FKeys:={$ifdef FPC}specialize{$endif} TDictionary<Pointer,TInstanceResidentActor>.Create;
  FPackets:={$ifdef FPC}specialize{$endif} TDictionary<Pointer,TInstanceResidentSlot>.Create;
end;
destructor TInstanceResidentParameters.Destroy;
begin FPackets.Free;FKeys.Free;FActors.Free;inherited end;
procedure TInstanceResidentParameters.Clear;
begin FPackets.Clear;FKeys.Clear;FActors.Clear;FFree:=nil;FRows:=0 end;
procedure TInstanceResidentParameters.Invalidate;
var A:TInstanceResidentActor;S:TInstanceResidentSlot;
begin for A in FActors do for S in A.Slots do begin S.Valid:=False;S.Pending:=0 end end;
procedure TInstanceResidentParameters.BeginPass;
var I,N:Integer;A:TInstanceResidentActor;S:TInstanceResidentSlot;
begin
  Inc(FSerial);FPackets.Clear;
  for I:=FActors.Count-1 downto 0 do begin
    A:=FActors[I];
    if A.LastUsed+120<FSerial then begin
      for S in A.Slots do begin
        N:=Length(FFree);SetLength(FFree,N+1);FFree[N].Base:=S.Base;FFree[N].Count:=S.Count;
      end;
      FKeys.Remove(Pointer(A.Identity));FActors.Delete(I);
    end;
  end;
end;
function TInstanceResidentParameters.Allocate(Count:Integer):Integer;
var I:Integer;
begin
  for I:=0 to High(FFree)do if FFree[I].Count>=Count then begin
    Result:=FFree[I].Base;Inc(FFree[I].Base,Count);Dec(FFree[I].Count,Count);Exit;
  end;
  if(Count<=0)or(Count>16777216-FRows)then
    raise EInstanceBatchUnsupported.Create('Resident parameter arena limit');
  Result:=FRows;Inc(FRows,Count);
end;
function TInstanceResidentParameters.Reserve(const P:ICastleInstanceParameters;
  const Instance:ICastleRenderInstance):Boolean;
var R:ICastleInstanceResidentIdentity;Identity:IInterface;A:TInstanceResidentActor;
  S,Candidate:TInstanceResidentSlot;L:TInstanceParameterLayout;
begin
  Result:=False;
  if(P=nil)or(Instance=nil)or not Supports(Instance,ICastleInstanceResidentIdentity,R)then Exit;
  if FPackets.ContainsKey(Pointer(P))then Exit(True);
  Identity:=R.ResidentIdentity;L:=P.ParameterLayout;
  if(Identity=nil)or(L=nil)or(L.Stride<=0)or(P.ParameterRevision=0)then Exit;
  if not FKeys.TryGetValue(Pointer(Identity),A)then begin
    A:=TInstanceResidentActor.Create;A.Identity:=Identity;
    FActors.Add(A);FKeys.Add(Pointer(Identity),A);
  end;
  A.LastUsed:=FSerial;Candidate:=nil;
  for S in A.Slots do if S.Count=L.Stride then begin
    if S.Reserved=FSerial then begin
      if S.ReservedRevision=P.ParameterRevision then begin Candidate:=S;Break end;
      Continue;
    end;
    if S.Valid and(S.Revision=P.ParameterRevision)and(S.Layout=L)then begin Candidate:=S;Break end;
    if(S.Reserved<>FSerial)and(Candidate=nil)then Candidate:=S;
  end;
  if Candidate=nil then begin
    Candidate:=TInstanceResidentSlot.Create;Candidate.Count:=L.Stride;
    Candidate.Base:=Allocate(L.Stride);A.Slots.Add(Candidate);
  end;
  Candidate.Reserved:=FSerial;Candidate.ReservedRevision:=P.ParameterRevision;
  FPackets.Add(Pointer(P),Candidate);Result:=True;
end;
function TInstanceResidentParameters.Prepare(const P:ICastleInstanceParameters;
  const Instance:ICastleRenderInstance;const Sparse:ICastleInstanceSparseParameters;
  Compute:TInstanceParameterCompute;out Base:Integer;out NeedGpu:Boolean):Boolean;
var S:TInstanceResidentSlot;R:ICastleInstanceResidentIdentity;G:ICastleInstanceGpuParameters;
  Producer:ICastleInstanceGpuProducer;Template:ICastleInstanceParameters;
  Full:Boolean;I,N,Start:Integer;Values:PVector4;Patches:PInstanceParameterPatch;
begin
  Result:=FPackets.TryGetValue(Pointer(P),S);NeedGpu:=True;if not Result then Exit;
  Base:=S.Base;
  if S.Valid and(S.Revision=P.ParameterRevision)then begin
    Inc(InstanceResidentReuses);NeedGpu:=False;Exit;
  end;
  Supports(Instance,ICastleInstanceResidentIdentity,R);
  Producer:=nil;
  if Supports(P,ICastleInstanceGpuParameters,G)then Producer:=G.GpuProducer;
  Template:=nil;if Sparse<>nil then Template:=Sparse.ParameterTemplate;
  Full:=not S.Valid or(S.Layout<>P.ParameterLayout)or(S.Resource<>R.ResourceRevision)or
    (S.Template<>Template)or(S.Producer<>Producer);
  S.Valid:=False;S.Pending:=FSerial;
  if Template<>nil then begin
    Patches:=nil;if Length(S.Patches)>0 then Patches:=@S.Patches[0];
    Compute.Initialize(P,Sparse,Base,Full,Patches,Length(S.Patches));
    Patches:=Sparse.ParameterPatches(N);SetLength(S.Patches,N);
    for I:=0 to N-1 do begin S.Patches[I]:=PPatches(Patches)^[I];S.Patches[I].Values:=nil end;
    if Full then Inc(InstanceResidentFullRows,S.Count);
    for I:=0 to N-1 do Inc(InstanceResidentDirtyRows,S.Patches[I].Count);
    S.CpuValues:=nil;
  end else begin
    Values:=P.ParameterValues;
    if Values=nil then raise EInstanceBatchUnsupported.Create('Missing resident CPU parameters');
    if Length(S.CpuValues)<>S.Count then begin Full:=True;SetLength(S.CpuValues,S.Count) end;
    if Full then begin
      Compute.CopyCpu(Values,S.Count,Base);Inc(InstanceResidentFullRows,S.Count);
      Move(Values^,S.CpuValues[0],S.Count*SizeOf(TVector4));
    end else begin
      I:=0;
      while I<S.Count do begin
        if CompareMem(@S.CpuValues[I],@PVectors(Values)^[I],SizeOf(TVector4))then begin Inc(I);Continue end;
        Start:=I;Inc(I);
        while(I<S.Count)and not CompareMem(@S.CpuValues[I],@PVectors(Values)^[I],SizeOf(TVector4))do Inc(I);
        Compute.CopyCpu(@PVectors(Values)^[Start],I-Start,Base+Start);
        Move(PVectors(Values)^[Start],S.CpuValues[Start],(I-Start)*SizeOf(TVector4));
        Inc(InstanceResidentDirtyRows,I-Start);
      end;
    end;
    S.Patches:=nil;
  end;
  S.Template:=Template;S.Producer:=Producer;S.Layout:=P.ParameterLayout;
  S.Resource:=R.ResourceRevision;S.Revision:=P.ParameterRevision;
end;
procedure TInstanceResidentParameters.Commit;
var A:TInstanceResidentActor;S:TInstanceResidentSlot;
begin
  for A in FActors do for S in A.Slots do
    if S.Pending=FSerial then begin S.Valid:=True;S.Pending:=0 end;
end;
end.
