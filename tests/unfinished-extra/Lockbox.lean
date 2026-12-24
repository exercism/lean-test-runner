import Extra

namespace Lockbox

/-- Task 1, finished. -/
theorem ada_has_key : HasKey .ada :=
  keyRing

/-- Task 2, still a stub. -/
theorem ada_opened : Opened .ada :=
  sorry --remove this line and implement the proof

/-- Task 3, still a stub: the answer, and the claim about it. -/
noncomputable def opener : Clerk :=
  sorry --remove this line and define the constant

theorem opener_opened : Opened opener :=
  sorry --remove this line and implement the proof

end Lockbox
