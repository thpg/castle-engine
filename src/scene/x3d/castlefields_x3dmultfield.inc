{%MainUnit x3dfields.pas}
{
  Copyright 2002-2018 Michalis Kamburelis.

  This file is part of "Castle Game Engine".

  "Castle Game Engine" is free software; see the file COPYING.md,
  included in this distribution, for details about the copyright.

  "Castle Game Engine" is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.

  ----------------------------------------------------------------------------
}

{$ifdef read_interface}

  { X3D field with a list of values. }
  TX3DMultField = class(TX3DField)
  strict private
    FInternalAnimationValues: Boolean;
    FInternalAnimationCount: TListSize;
  strict protected
    { Get or set the number of items, see @link(Count).
      @groupBegin }
    function GetCount: TListSize; virtual; abstract;
    procedure SetCount(const Value: TListSize); virtual; abstract;
    { @groupEnd }
  public
    { Notify a CPU animation update of values in an already allocated layout.
      The producer must establish that the original arrays have the same
      layout. Ordinary Changed notifications still run, including VBO
      uploads. The transient scope is not copied with field values, and a
      nested change of Count immediately stops being value-only. }
    procedure InternalChangedAnimationValues;
    function InternalFixedLayoutAnimationValues: Boolean;

    { Number of items in this field.

      Remember that increasing this generally sets new items to undefined
      values (see SetCount documentation of particular descendant for docs).
      So you usually want to initialize them afterwards to something correct. }
    property Count: TListSize read GetCount write SetCount;
  end;

{$endif read_interface}

{$ifdef read_implementation}

procedure TX3DMultField.InternalChangedAnimationValues;
var
  SavedActive: Boolean;
  SavedCount: TListSize;
begin
  SavedActive := FInternalAnimationValues;
  SavedCount := FInternalAnimationCount;
  FInternalAnimationCount := Count;
  FInternalAnimationValues := true;
  try
    Changed;
  finally
    FInternalAnimationValues := SavedActive;
    FInternalAnimationCount := SavedCount;
  end;
end;

function TX3DMultField.InternalFixedLayoutAnimationValues: Boolean;
begin
  Result := FInternalAnimationValues and (Count = FInternalAnimationCount);
end;

{$endif read_implementation}
