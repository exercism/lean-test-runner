namespace Lasagna

def expectedMinutesInOven : Nat :=
  40

#eval expectedMinutesInOven

def remainingMinutesInOven (actualMinutesInOven : Nat) : Nat :=
  dbg_trace s!"remainingMinutesInOven {actualMinutesInOven}"
  expectedMinutesInOven - actualMinutesInOven

/--
info: remainingMinutesInOven 30
---
info: 10
-/
#guard_msgs in
#eval (remainingMinutesInOven 30 : Nat)

#eval remainingMinutesInOven
  35

def preparationTimeInMinutes (layers : Nat) : Nat :=
  2 * layers

#eval "not about a tested declaration"

end Lasagna
