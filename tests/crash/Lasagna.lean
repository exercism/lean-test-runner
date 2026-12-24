namespace Lasagna

def expectedMinutesInOven : Nat :=
  40

partial def remainingMinutesInOven (actualMinutesInOven : Nat) : Nat :=
  remainingMinutesInOven (actualMinutesInOven + 1) + 1

def preparationTimeInMinutes (layers : Nat) : Nat :=
  layers * 2

end Lasagna
