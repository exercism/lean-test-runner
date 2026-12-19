namespace Bakery

structure Loaf where
  flour : Nat

/-- Task 1, finished. -/
def flourFor (loaves : Nat) : Nat :=
  loaves * 500

/-- Task 2, still a stub. -/
def bakingMinutes (loaves : Nat) : Nat :=
  sorry --remove this line and implement the function

/-- Task 3, still a stub: no test names this instance. -/
instance : ToString Loaf where
  toString loaf := sorry --remove this line and implement the method

/-- Task 4, finished before tasks 2 and 3. -/
def order (loaves : Nat) : String :=
  s!"{loaves} loaves need {flourFor loaves} g of flour"

/-- Task 5: the proof is written, but it rests on an unfinished lemma. -/
theorem flourFor_step (loaves : Nat) : flourFor loaves ≤ flourFor (loaves + 1) :=
  sorry --remove this line and write the proof

theorem flourFor_two_steps (loaves : Nat) : flourFor loaves ≤ flourFor (loaves + 2) :=
  Nat.le_trans (flourFor_step loaves) (flourFor_step (loaves + 1))

end Bakery
