namespace Lasagna

def expectedMinutesInOven : Nat :=
  40

/-- info: 1 -/
#guard_msgs in
#eval List.range 100000

def remainingMinutesInOven (actualMinutesInOven : Nat) : Nat :=
  expectedMinutesInOven - actualMinutesInOven

def preparationTimeInMinutes (layers : Nat) : Nat :=
  2 * layers

end Lasagna
