namespace Lasagna

def expectedMinutesInOven : Nat :=
  40

#eval (List.range 200).map (· * expectedMinutesInOven)

def remainingMinutesInOven (actualMinutesInOven : Nat) : Nat :=
  dbg_trace s!"remainingMinutesInOven {actualMinutesInOven}"
  expectedMinutesInOven - actualMinutesInOven

def preparationTimeInMinutes (layers : Nat) : Nat :=
  sorry

end Lasagna
