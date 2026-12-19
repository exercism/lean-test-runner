namespace Lasagna

def expectedMinutesInOven : Nat :=
  sorry --remove this line and implement the function

def remainingMinutesInOven (actualMinutesInOven : Nat) : Nat :=
  expectedMinutesInOven - actualMinutesInOven

def preparationTimeInMinutes (layers : Nat) : Nat :=
  2 * layers

end Lasagna
