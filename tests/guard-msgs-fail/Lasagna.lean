namespace Lasagna

def expectedMinutesInOven : Nat :=
  40

/-- info: 41 -/
#guard_msgs in
#eval expectedMinutesInOven

def remainingMinutesInOven (actualMinutesInOven : Nat) : Nat :=
  expectedMinutesInOven - actualMinutesInOven

def preparationTimeInMinutes (layers : Nat) : Nat :=
  2 * layers

end Lasagna
