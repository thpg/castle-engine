unit CastleInternalResourceWarmup;
{$I castleconf.inc}

{ A bounded, offscreen resource warmup. A program owner retains the keys of
  combinations actually drawn during its lifetime. Instance uniforms, mesh
  contents and animation outputs are deliberately not warmup identities.
  Only the GL thread may enter this scope. Ordinary rendering does not use
  the registry or allocate keys. }
interface
uses Classes, SysUtils;
type
  TResourceWarmupStats = record
    Considered, Draws, Reused, Deferred: Cardinal;
    SceneShapeCount, Prepared, Rendered, Invalidated: Cardinal;
    PendingLinks: Cardinal;
    BudgetExpired: Boolean;
  end;
var
  ResourceWarmupActive: Boolean = False;
  ResourceWarmupSliced: Boolean = False;
  ResourceWarmupUniqueResources: Boolean = False;
  ResourceWarmupParallelLinks: Boolean = False;
  { Optional GL-thread observer owned by the active loading catalogue.
    Records considered draws, including draws reused by the normal warmup. }
  ResourceWarmupCapture: TStrings = nil;
procedure BeginResourceWarmup(const Target: string; Budget: Cardinal;
  Fallback: TStringList; ShapeStart: Cardinal = 0; ShapeCount: Cardinal = 0;
  TimeBudgetMS: Cardinal = 0; UniqueResources: Boolean = False; ParallelLinks: Boolean = False);
function EndResourceWarmup: TResourceWarmupStats;
function ResourceWarmupSelectShape(Index, Total: Cardinal): Boolean;
procedure ResourceWarmupShapeRange(Total: Integer; out First, PastLast: Integer);
procedure ResourceWarmupInvalidated;
procedure ResourceWarmupLinkPending;
function ResourceWarmupPrepareAllowed: Boolean;
function ResourceWarmupRenderAllowed: Boolean;
function ResourceWarmupAllows(Known: TStringList; const Variant: string): Boolean;
procedure ResourceWarmupDrawn(Known: TStringList; const Variant: string);
function NewResourceWarmupKeys: TStringList;
procedure CaptureWarmupVariant(const ProgramKey,Variant:String);
implementation
uses CastleTimeUtils;
var
  CurrentTarget: string;
  CurrentBudget: Cardinal;
  CurrentFallback: TStringList;
  CurrentStats: TResourceWarmupStats;
  CurrentShapeStart, CurrentShapeCount, CurrentTimeBudget: Cardinal;
  CurrentStarted: Boolean;
  CurrentStartTime: TTimerResult;

procedure CaptureWarmupVariant(const ProgramKey,Variant:String);
begin
  if ProgramKey='' then ResourceWarmupCapture.Add('!')
  else ResourceWarmupCapture.Add(ProgramKey+CurrentTarget+'|'+Variant);
end;

function NewResourceWarmupKeys: TStringList;
begin
  Result:=TStringList.Create;
  Result.CaseSensitive:=True;
  Result.Sorted:=True;
  Result.Duplicates:=dupIgnore;
end;

procedure BeginResourceWarmup(const Target: string; Budget: Cardinal;
  Fallback: TStringList; ShapeStart, ShapeCount, TimeBudgetMS: Cardinal;
  UniqueResources, ParallelLinks: Boolean);
begin
  if ResourceWarmupActive then raise EInvalidOp.Create('Nested resource warmup');
  if (Budget=0) or (Fallback=nil) then raise EArgumentException.Create('Invalid resource warmup scope');
  CurrentTarget:=Target;CurrentBudget:=Budget;CurrentFallback:=Fallback;
  CurrentStats:=Default(TResourceWarmupStats);
  CurrentShapeStart:=ShapeStart;CurrentShapeCount:=ShapeCount;
  CurrentTimeBudget:=TimeBudgetMS;CurrentStarted:=False;
  ResourceWarmupSliced:=ShapeCount<>0;
  ResourceWarmupUniqueResources:=UniqueResources;
  ResourceWarmupParallelLinks:=ParallelLinks;
  ResourceWarmupActive:=True;
end;

function EndResourceWarmup: TResourceWarmupStats;
begin
  Result:=CurrentStats;
  ResourceWarmupActive:=False;
  ResourceWarmupSliced:=False;
  ResourceWarmupUniqueResources:=False;
  ResourceWarmupParallelLinks:=False;
  CurrentFallback:=nil;CurrentTarget:='';
end;

function ResourceWarmupSelectShape(Index, Total: Cardinal): Boolean;
begin
  { The ordinal is assigned before caster/transparency/visibility tests.
    Repeated opaque/transparent visits must not double the scene length. }
  if Total>CurrentStats.SceneShapeCount then CurrentStats.SceneShapeCount:=Total;
  Result:=not ResourceWarmupSliced or
    ((Index>=CurrentShapeStart) and (Index-CurrentShapeStart<CurrentShapeCount));
end;

procedure ResourceWarmupShapeRange(Total: Integer; out First, PastLast: Integer);
begin
  if Cardinal(Total)>CurrentStats.SceneShapeCount then CurrentStats.SceneShapeCount:=Total;
  First:=0;PastLast:=Total;
  if ResourceWarmupSliced then begin
    if CurrentShapeStart>=Cardinal(Total) then First:=Total else First:=CurrentShapeStart;
    if CurrentShapeCount<Cardinal(Total-First) then PastLast:=First+Integer(CurrentShapeCount);
  end;
end;

procedure ResourceWarmupInvalidated;
begin
  { Do not certify an interrupted ordinal slice. The owner will reconcile
    its scene generation and retry from the new resource roster. }
  if ResourceWarmupActive then
  begin Inc(CurrentStats.Deferred);Inc(CurrentStats.Invalidated) end;
end;

procedure ResourceWarmupLinkPending;
begin
  Assert(ResourceWarmupActive and ResourceWarmupParallelLinks);
  Inc(CurrentStats.Deferred);
  Inc(CurrentStats.PendingLinks);
end;

function AdmitWork(var Admitted: Cardinal): Boolean;
begin
  Result:=True;
  if not ResourceWarmupActive then Exit;
  if CurrentTimeBudget<>0 then begin
    { Start at actual resource work, not the scene walk. A cold atomic upload
      may overrun. Always allow the first preparation and render to make
      progress; a one-shape slice is the indivisible fallback, including all
      of its passes. The caller shrinks an over-budget slice down to one. }
    if not CurrentStarted then begin
      CurrentStarted:=True;CurrentStartTime:=Timer;
    end;
    if (CurrentShapeCount<>1) and (Admitted<>0) and
       (TimerSeconds(Timer,CurrentStartTime)*1000>=CurrentTimeBudget) then begin
      CurrentStats.BudgetExpired:=True;Inc(CurrentStats.Deferred);Exit(False);
    end;
  end;
  Inc(Admitted);
end;

function ResourceWarmupPrepareAllowed: Boolean;
begin
  Result:=AdmitWork(CurrentStats.Prepared);
end;

function ResourceWarmupRenderAllowed: Boolean;
begin
  Result:=AdmitWork(CurrentStats.Rendered);
end;

function ResourceWarmupAllows(Known: TStringList; const Variant: string): Boolean;
begin
  Result:=True;
  if not ResourceWarmupActive then Exit;
  Inc(CurrentStats.Considered);
  if Known=nil then Known:=CurrentFallback;
  if Known.IndexOf(CurrentTarget+'|'+Variant)>=0 then begin
    Inc(CurrentStats.Reused);Exit(False);
  end;
  if CurrentStats.Draws>=CurrentBudget then begin
    Inc(CurrentStats.Deferred);Exit(False);
  end;
end;

procedure ResourceWarmupDrawn(Known: TStringList; const Variant: string);
begin
  if not ResourceWarmupActive then Exit;
  if Known=nil then Known:=CurrentFallback;
  Known.Add(CurrentTarget+'|'+Variant);
  Inc(CurrentStats.Draws);
end;
end.
