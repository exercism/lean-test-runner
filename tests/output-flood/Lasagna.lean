namespace Lasagna

def expectedMinutesInOven : Nat :=
  40

#eval String.join ((List.range 300000).map toString)

def remainingMinutesInOven (actualMinutesInOven : Nat) : Nat :=
  (List.range 1000000).foldl (fun acc i => dbg_trace s!"step {i}"; acc) (expectedMinutesInOven - actualMinutesInOven)

def preparationTimeInMinutes (layers : Nat) : Nat :=
  2 * layers

end Lasagna
