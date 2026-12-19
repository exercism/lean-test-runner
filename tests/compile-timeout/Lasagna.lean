namespace Lasagna

def expectedMinutesInOven : Nat :=
  40

partial def countDown (n : Nat) : Nat :=
  if n == 0 then 0 else countDown (n + 1)

#eval countDown 1

def remainingMinutesInOven (actualMinutesInOven : Nat) : Nat :=
  expectedMinutesInOven - actualMinutesInOven

def preparationTimeInMinutes (layers : Nat) : Nat :=
  2 * layers

end Lasagna
